# ADR-13: Player data, minors and data minimisation

- **Status:** Accepted
- **Date:** 2026-12-29
- **Related:** ADR-14 (multi-tenancy), ADR-12 (LLM provider), ADR-01 (authentication), Spec 005 (tournament import), Spec 006 (match sheet), Spec 009 and Spec 011 (public reads)

## 1. Context

The first tournament to run on GoalFlow is a youth tournament: its players are children. The earlier product requirements assumed adult players only, with a mandatory identity document and date of birth and a rule that rejects players under 18. That rule was written into `CLAUDE.md` but never into code: a player (`Jugador`) holds only a code and a name (Spec 005 R-03), and no date of birth exists to check.

Facts that shape the decision:

1. A player is a person whose data the league manages. A player does not use GoalFlow: no login, no account and no contact data are needed to run a tournament.
2. GoalFlow has other actors, with other rules: the league Admin (an adult with a Supabase account, ADR-01), the team Captain (an adult, a future magic-link flow) and the fan (a future account for prediction games, who declares being an adult).
3. Player names are public by design: top scorers, cards and match details are public pages (Spec 009, Spec 011).
4. Colombian data-protection law restricts the processing of children's personal data and requires, among other conditions, the authorisation of their legal representatives. Whether a league holds that authorisation, and whether it covers publication on the internet, is a fact about the league, not something the code can check.
5. Deletion is revoked on tournament tables (Spec 005 R-10, Spec 006 R-06). A name can be changed by a new import (Spec 005 R-18), not removed.

## 2. Decision

### 2.1 Actors

- **Player:** may be a minor. Has no account and never authenticates. Is identified by an opaque league code (Spec 005 C-12) and a display name.
- **Admin and Captain:** adults who manage data on behalf of the league. Their access rules are those of ADR-01 and of the future Captain Spec.
- **Fan:** an adult with an account, only when prediction games exist. The adult requirement applies to fans, not to players.

### 2.2 Data stored per player

- **Stored:** the league code, the display name and, when Spec 012 adds it, the shirt number per tournament registration.
- **Not stored:** identity document, date of birth, age, contact data (phone, e-mail, address), photographs and free text about the player.
- Adding any of these requires a new ADR that states its purpose, its legal basis and how it is removed.

### 2.3 Display name

- The display name is whatever the league enters (1 to 80 characters, Spec 005 R-12). The league decides its form, for example a first name and an initial instead of a full name, according to the authorisation it holds.
- To withdraw a name from public pages, the league re-imports the player with another display name (an alias). The code, and therefore the history of goals and cards, stays.

### 2.4 Leagues with minors

- Loading a tournament with minors is an operational decision of the owner, taken only after the league confirms in writing that the authorisation of the legal representatives covers publishing the display name and shirt number in public tables and match pages. That confirmation is kept outside the repository.
- Without that confirmation, the league's public link is not shared. The Admin can still operate.

### 2.5 Logs and third parties

- Player names never appear in logs (unchanged: Spec 007, Spec 009 R-35, Spec 011 R-26).
- **IA stays off for a league with minors.** Turning `IA:Habilitada` on in an environment that holds such a league requires a decision, recorded in an ADR, that covers sending those names to the LLM provider (ADR-12).

## 3. Consequences

- GoalFlow can run youth and adult tournaments with the same model. No code change is needed for minors, because no age data exists.
- Data minimisation removes the encryption work that an identity document would need, and any risk of leaking one.
- Without a date of birth, GoalFlow cannot check age-category eligibility; the league does that outside the system.
- Removing a name means renaming it, not deleting it. A complete erasure of a player needs a future, dedicated procedure.
- `CLAUDE.md` replaces its rule "Jugadores: solo mayores de 18…" with this ADR.

## 4. Rejected alternatives

- **Storing the date of birth to validate categories:** it is a personal datum of a child with no need in the pilot; categories are checked by the league.
- **Keeping the adult-only rule and excluding youth tournaments:** it blocks the first real use of the product for a rule the code never enforced.
- **Photographs with a per-player consent flag:** a photograph of a child's face is more sensitive than a name, and storing it needs storage, consent tracking and withdrawal. It is deferred until there is a real need.

## 5. Clarifications

- **C-01** *Does GoalFlow verify the authorisation of the legal representatives?* No. It is a precondition the owner checks with the league before loading the tournament (§2.4). Decided by the owner on 2026-12-29.
- **C-02** *Do minors get accounts?* No. Only adults authenticate (§2.1).
- **C-03** *What does the Captain flow collect?* Only the data of §2.2. The Captain Spec cannot add a field without a new ADR.
