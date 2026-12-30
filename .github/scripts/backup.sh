#!/usr/bin/env bash
# Daily backup of schema goalflow (ADR-05 §2.9, R-08 to R-10, R-19 to R-24).
#
# 1. Read-only check of goalflow_backup by grants (R-23).
# 2. One REPEATABLE READ transaction exports its snapshot; the row counts are read in it
#    and pg_dump --snapshot dumps the same state (C-12).
# 3. The plain dump is restored into an ephemeral PostgreSQL and the counts are compared (R-22).
# 4. The dump is encrypted with age and only the encrypted file is left for upload (R-08, R-09).
#
# Logs carry no row data, no counts and no connection string (R-24).
#
# Environment:
#   BACKUP_DATABASE_URL    goalflow_backup through the session pooler (secret)
#   BACKUP_AGE_RECIPIENT   age public key (repository variable)
#   RESTORE_DATABASE_URL   empty throwaway database for the restore check
#   BACKUP_OUT             directory for the encrypted file
#   PG_BIN                 directory of the PostgreSQL client binaries (optional)
#   PG_MIN_MAJOR           minimum client major version (default 17, ADR-05 C-01)
set -euo pipefail

fail() { echo "::error::$1"; exit 1; }

[ -n "${BACKUP_DATABASE_URL:-}" ] || fail "Secret BACKUP_DATABASE_URL is not configured."
[ -n "${BACKUP_AGE_RECIPIENT:-}" ] || fail "Variable BACKUP_AGE_RECIPIENT is not configured."
[ -n "${RESTORE_DATABASE_URL:-}" ] || fail "RESTORE_DATABASE_URL is not set."
[ -n "${BACKUP_OUT:-}" ] || fail "BACKUP_OUT is not set."
case "$BACKUP_AGE_RECIPIENT" in
  age1*) ;;
  *) fail "BACKUP_AGE_RECIPIENT must be an age public key (age1...)." ;;
esac
if ! printf '%s' "$BACKUP_DATABASE_URL" | grep -Eq '[?&]sslmode=(require|verify-ca|verify-full)(&|$)'; then
  fail "BACKUP_DATABASE_URL must contain sslmode=require, verify-ca or verify-full."
fi

PSQL="${PG_BIN:+$PG_BIN/}psql"
PG_DUMP="${PG_BIN:+$PG_BIN/}pg_dump"
PG_RESTORE="${PG_BIN:+$PG_BIN/}pg_restore"
MIN_MAJOR="${PG_MIN_MAJOR:-17}"
for tool in "$PSQL" "$PG_DUMP" "$PG_RESTORE"; do
  major="$("$tool" --version | sed -E 's/.* ([0-9]+)(\.[0-9]+)*.*/\1/')"
  [ "$major" -ge "$MIN_MAJOR" ] 2>/dev/null || fail "$(basename "$tool") must be version $MIN_MAJOR or newer."
done
command -v age > /dev/null || fail "age is not installed."

WORK="$(mktemp -d)"
COPROC_PID=""
cleanup() {
  if [ -n "$COPROC_PID" ]; then kill "$COPROC_PID" 2> /dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT
mkdir -p "$BACKUP_OUT"

# --- 1. Read-only by grants (R-21, R-23) ---------------------------------------------
# BEGIN READ WRITE overrides default_transaction_read_only, so only the grants can stop
# these statements. The transaction is rolled back in every case.
expect_42501() {
  local label="$1" sql="$2" err
  set +e
  err="$(printf '%s\n' "$sql" | "$PSQL" "$BACKUP_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=verbose 2>&1 > /dev/null)"
  local code=$?
  set -e
  [ "$code" -ne 0 ] || fail "R-23: $label succeeded as goalflow_backup (it was rolled back)."
  printf '%s' "$err" | grep -q '42501' || fail "R-23: $label failed, but not with SQLSTATE 42501."
}
expect_42501 "INSERT" "BEGIN READ WRITE; INSERT INTO goalflow.ligas DEFAULT VALUES; ROLLBACK;"
expect_42501 "CREATE TABLE" "BEGIN READ WRITE; CREATE TABLE goalflow.r23_canario (x int); ROLLBACK;"
echo "R-23: goalflow_backup cannot write (permission denied)."

# --- 2. Snapshot, counts and dump (C-12) -----------------------------------------------
COUNT_SQL="SELECT format('SELECT %L, count(*) FROM goalflow.%I;', table_name, table_name)
  FROM information_schema.tables
  WHERE table_schema = 'goalflow' AND table_type = 'BASE TABLE'
  ORDER BY table_name \\gexec"

coproc SNAPSHOT { "$PSQL" "$BACKUP_DATABASE_URL" -X -q -At -F '|' -v ON_ERROR_STOP=1 2>&1; }
COPROC_PID=$SNAPSHOT_PID
exec {TO_PSQL}>&"${SNAPSHOT[1]}" {FROM_PSQL}<&"${SNAPSHOT[0]}"

read_line() {
  local line
  IFS= read -r -t 120 line <&"$FROM_PSQL" || fail "The snapshot session stopped answering."
  printf '%s' "$line"
}

printf '%s\n' "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" "SELECT 'snapshot:' || pg_export_snapshot();" >&"$TO_PSQL"
line="$(read_line)"
case "$line" in
  snapshot:*) SNAPSHOT_ID="${line#snapshot:}" ;;
  *) fail "Could not export a snapshot (ADR-05 C-12)." ;;
esac

printf '%s\n' "$COUNT_SQL" "SELECT '__end__';" >&"$TO_PSQL"
: > "$WORK/counts-production.txt"
while :; do
  line="$(read_line)"
  [ "$line" = "__end__" ] && break
  case "$line" in
    *'|'*) printf '%s\n' "$line" >> "$WORK/counts-production.txt" ;;
    *) fail "Unexpected output while counting rows in production." ;;
  esac
done
[ -s "$WORK/counts-production.txt" ] || fail "Schema goalflow has no tables to back up."

"$PG_DUMP" "$BACKUP_DATABASE_URL" --snapshot="$SNAPSHOT_ID" --schema=goalflow \
  --format=custom --no-owner --no-privileges --file="$WORK/goalflow.dump" \
  || fail "pg_dump failed (R-20: every row must be readable)."

printf '%s\n' "COMMIT;" "\\q" >&"$TO_PSQL"
exec {TO_PSQL}>&-
wait "$COPROC_PID" || fail "The snapshot session ended with an error."
COPROC_PID=""

# --- 3. Restore check (R-22) -----------------------------------------------------------
"$PG_RESTORE" --exit-on-error --no-owner --no-privileges --dbname="$RESTORE_DATABASE_URL" \
  "$WORK/goalflow.dump" > /dev/null 2> "$WORK/restore.err" \
  || fail "R-22: the dump did not restore cleanly."
printf '%s\n' "$COUNT_SQL" | "$PSQL" "$RESTORE_DATABASE_URL" -X -q -At -F '|' -v ON_ERROR_STOP=1 \
  > "$WORK/counts-restore.txt" || fail "R-22: could not count rows in the restore."

sort -o "$WORK/counts-production.txt" "$WORK/counts-production.txt"
sort -o "$WORK/counts-restore.txt" "$WORK/counts-restore.txt"
if ! cmp -s "$WORK/counts-production.txt" "$WORK/counts-restore.txt"; then
  differing="$( { cut -d'|' -f1 "$WORK/counts-production.txt"; cut -d'|' -f1 "$WORK/counts-restore.txt"; } | sort -u | while read -r t; do
      a="$(awk -F'|' -v t="$t" '$1 == t' "$WORK/counts-production.txt")"
      b="$(awk -F'|' -v t="$t" '$1 == t' "$WORK/counts-restore.txt")"
      [ "$a" = "$b" ] || printf '%s ' "$t"
    done)"
  fail "R-22: row counts differ between production and the restore in: $differing"
fi
tables="$(wc -l < "$WORK/counts-production.txt" | tr -d ' ')"
echo "R-22: restore matches production in $tables tables."

# --- 4. Encrypt (R-08, R-09) -----------------------------------------------------------
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
encrypted="$BACKUP_OUT/goalflow-$stamp.dump.age"
age -r "$BACKUP_AGE_RECIPIENT" -o "$encrypted" "$WORK/goalflow.dump"
head -c 21 "$encrypted" | grep -q '^age-encryption.org/v1' || fail "The encrypted file has no age header."
rm -f "$WORK/goalflow.dump"
echo "Encrypted backup ready: $(basename "$encrypted")"
