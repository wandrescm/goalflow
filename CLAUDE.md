# GoalFlow — reglas para Claude Code

SaaS multi-tenant para gestión de torneos de fútbol de barrio. Este archivo solo contiene reglas técnicas: el repositorio es público, así que aquí no va estrategia de negocio ni secretos.

## Cómo trabajamos (SDD estricto)

Cada tarea llega como un **handoff** con: contexto y stack, criterios de aceptación, restricciones, tests que debe pasar, archivos que no debes tocar y definición de terminado. El flujo es Spec → Test-First → implementación → auditoría externa.

- Si al handoff le falta algo o la Spec tiene lagunas, **pregunta antes de escribir código**.
- **Utilidad operativa:** cada prueba, documento o paso que agregues debe servir para implementar, asegurar, desplegar u operar GoalFlow; no agregues nada solo por su valor didáctico.
- Escribe o ajusta primero los tests que pide la Spec; luego la implementación mínima que los hace pasar.
- **Nunca modifiques ni borres un test para que pase.** Si un test parece incorrecto, detente y explica por qué.
- No agregues funciones fuera de la Spec ni refactorices código ajeno a la tarea.
- Si la tarea exige una decisión de arquitectura sin ADR que la respalde, **detente y devuélvela** para decidirla en el chat de arquitectura.
- No cambies versiones de .NET, SDK ni paquetes sin que el handoff lo pida.
- Antes de decir "terminado", corre `dotnet build` y `dotnet test` y reporta el resultado y los archivos cambiados.
- **Spec primero:** las Specs viven en `docs/specs/` (plantilla en `docs/specs/TEMPLATE.md`) y los ADR en `docs/adr/`. Cualquier cambio de comportamiento actualiza primero la Spec o el ADR correspondiente, en el mismo PR que el código.
- Cada PR incluye en su descripción la tabla de validación (requisito → test → resultado) con resultados reales.
- Commits pequeños con Conventional Commits (feat:, fix:, test:, chore:, docs:). El mensaje de commit y el título de los PR van en inglés.
- Las Specs y los ADR se escriben en inglés.

## Stack

- C# y **.NET 10 (LTS)**, ASP.NET Core Web API, EF Core con Npgsql, xUnit.
- Frontend (`web/`, Spec 011): Vue.js con Composition API, TypeScript, Vite, Pinia y vue-router; pruebas con Vitest.
- Base de datos: PostgreSQL en Supabase. Autenticación: Supabase Auth (JWT).
- Hosting: Render (backend) y Cloudflare Workers con Static Assets (frontend). CI/CD con GitHub Actions.

## Arquitectura: monolito modular, Clean/Hexagonal

Estructura (ADR-03, en `docs/adr/`):

- `GoalFlow.Domain`: entidades, reglas y eventos. **No depende de nada** (ni EF Core ni ASP.NET).
- `GoalFlow.Application`: casos de uso y puertos (interfaces). Depende solo de Domain.
- `GoalFlow.Infrastructure`: adaptadores (EF Core, caché, proveedores externos). Implementa los puertos.
- `GoalFlow.Api`: controladores finos y raíz de composición (DI). Sin lógica de negocio.
- `GoalFlow.Tests`: unitarias, de integración y **pruebas de arquitectura** (`GoalFlow.Tests/Architecture`) que verifican estas dependencias.
- Los módulos (Tenancy, Ligas, Torneos, Estadisticas, Pollas, IA) son namespaces `GoalFlow.<Capa>.<Modulo>` dentro de cada capa, no proyectos. Un módulo depende de otro solo por su sub-namespace `.Contracts`; Tenancy es el núcleo compartido y puede usarse completo.
- Tenancy contiene solo `TenantId`, `ITenantContext` y la excepción de tenant ausente; no crece. El catálogo de ligas y la membresía de Admins viven en `Ligas` (ADR-14).
- Namespaces compartidos que no son módulos: `Hosting`, `Persistencia` y `Mensajeria` (ADR-03 §7). Solo contienen mecánica transversal, nunca reglas de negocio, y no sirven de atajo para acoplar módulos.
- Los módulos se comunican por eventos con identificadores y versión, no con datos del partido. Los trabajos en background reciben el `TenantId` en el mensaje.
- **Post-guardado (ADR-02):** outbox transaccional en `goalflow.entregas_eventos`, una fila por consumidor, escrita en la transacción del productor. El `Channel` solo despierta al ciclo (`TryWrite` después del commit, nunca `WriteAsync` desde una petición). La reclamación, la finalización y el fallo usan `ExecuteUpdateAsync` condicionado, el reloj de la base (`DateTime.UtcNow` dentro de LINQ) y el token del lease; nunca `SKIP LOCKED` ni SQL crudo. Entrega al menos una vez: todo consumidor maneja la reentrega.
- Las reglas de arquitectura no se debilitan ni se borran para que pase un test. Una dependencia nueva entre módulos exige actualizar `TablaDeModulos.cs` y el ADR-03 §7 en el mismo commit.

## Reglas de dominio no negociables

- **Multi-tenant en dos capas (ADR-14):** toda entidad core lleva `TenantId`, tiene el filtro global con nombre `Tenant` de EF Core **y** una política RLS en PostgreSQL, ambas en la misma migración. El filtro referencia un miembro del `DbContext`; nunca captura una variable local.
- **El tenant vive en una transacción:** toda lectura o escritura sobre tablas con tenant corre dentro de una transacción que fija `app.tenant_id` con `set_config(…, true)`. Prohibido fijarlo a nivel de sesión. Sin tenant, `ITenantContext` lanza una excepción y la base devuelve cero filas.
- **Transacción explícita siempre:** toda unidad de trabajo sobre tablas con tenant o sobre `admins_liga` abre su transacción por el puerto de Application. Solo dos excepciones, ambas lecturas de `ligas` sin transacción ni contexto (ADR-14 §2.3): el resolutor de slug y la fuente de tenants del ciclo post-guardado, que lee solo los identificadores (ADR-02). Una tercera exige enmendar el ADR-14. Un `SaveChanges` sin transacción activa lanza una excepción: EF Core no abre transacción para una sola sentencia y el interceptor no correría.
- **Prohibido `IgnoreQueryFilters`.** No hay endpoints de SuperAdmin.
- **SQL crudo solo en la lista permitida (ADR-14 C-10):** migraciones (políticas y `revoke`), el `set_config` del interceptor de transacciones y las pruebas de aislamiento contra la base desechable de pruebas. Cualquier otro SQL crudo se devuelve al chat de arquitectura. Los workflows de operación (keep-alive y respaldo, en `.github/`) no son código de la aplicación: su SQL es de solo lectura y lo rige el ADR-05.
- **Tablas globales:** `ligas` y `admins_liga` son de solo lectura para `goalflow_app`; nadie las modifica desde la API.
- **Pruebas de aislamiento:** contra PostgreSQL 17 real, conectadas como `goalflow_app`. Un superusuario o el dueño de la tabla se saltan RLS, así que una prueba conectada así no demuestra nada.
- **Datos de prueba inventados** (`liga-a`, `liga-b`); nunca nombres reales de ligas, equipos o personas.
- **Derivar, no acumular:** posiciones, goleadores, valla y puntos de pollas se calculan desde los partidos guardados y se recalculan de forma **idempotente**; guardar dos veces o corregir un partido no duplica nada.
- **Fechas:** guardar siempre en UTC; mostrar en `America/Bogota`. El cierre de pronósticos lo decide el reloj del servidor.
- **Resultados:** solo el Admin de la liga los guarda.
- **Jugadores (ADR-13):** pueden ser menores de edad y no tienen cuenta. De cada jugador solo se guardan su código, su nombre visible y, cuando exista, el dorsal por inscripción. Nunca se guardan documento, fecha de nacimiento, edad, contacto ni fotos sin un ADR que lo autorice. Los nombres nunca van a los logs, y la IA no se enciende para una liga con menores sin una decisión registrada en un ADR.
- **Magic link del Capitán:** token aleatorio criptográfico de al menos 256 bits, se guarda solo su hash, con caducidad y un solo uso; una edición posterior responde 403.
- **Dinero:** la plataforma no cobra ni paga nada; los premios en dinero están detrás de una bandera apagada.
- **Base de datos:** la API se conecta como `goalflow_app` por el pooler de Supabase en modo sesión, nunca como `postgres`. Las tablas viven en el schema `goalflow`, las crea `postgres` y `goalflow_app` nunca es dueño de una tabla. La Data API de Supabase está desactivada (ADR-05).
- **Migraciones:** EF Core; las políticas RLS y los `revoke` van dentro de la migración. CI genera el script idempotente como artefacto; el propietario lo aplica como `postgres`. CI nunca se conecta a la base de producción para migrar.

## Autenticación y autorización (ADR-01)

- Supabase autentica; GoalFlow autoriza. La API valida el token ella misma: **solo ES256**, con llaves del JWKS por `kid`. Nunca confíes en el `alg` del token; HS256 y `none` se rechazan.
- Claims obligatorios: `iss` y `aud` (`authenticated`) desde configuración, `exp` con `ClockSkew` de 30 s, `sub` UUID, `role` = `authenticated` e `is_anonymous` distinto de `true`. Si falla cualquiera, 401.
- El rol de GoalFlow sale de `admins_liga.rol`, nunca del claim `role`. La membresía se consulta en cada petición de Admin, sin caché.
- Orden en rutas de Admin: slug (404) → token (401) → membresía (403).
- Nunca registres tokens, claims ni el encabezado `Authorization`. En pruebas, las llaves se generan en memoria: ninguna llave privada se commitea.

## Estándar de código

- `Nullable` activado y advertencias tratadas como errores; centraliza estas opciones en `Directory.Build.props`.
- Inyección de dependencias por constructor; `async/await` con `CancellationToken` en operaciones de E/S.
- Excepciones específicas, validación de entradas en el borde y registro con `ILogger` en formato estructurado.
- Nunca registres tokens, documentos de identidad ni secretos.

## Seguridad y secretos

- **No subas secretos ni cadenas de conexión al repositorio** (es público). Usa variables de entorno y `dotnet user-secrets` en local.
- CORS restringido a los orígenes del frontend, con `Retry-After` expuesto.
- **Límite de frecuencia (Spec 010):** toda ruta salvo `/health` queda bajo un único limitador global encadenado, por cliente y luego global por clase (`publica` o `admin`), sin políticas por endpoint. Una ruta nueva queda cubierta por su clase; no excluyas ninguna ruta además de `/health` sin una Spec. El rechazo es `429` con `Retry-After` y no deja logs con la IP.
- **IP del cliente:** sale solo de `CF-Connecting-IP`, y solo la lee `ParticionDeFrecuencia`. Ningún otro código nombra ese encabezado ni lee `ConnectionInfo.RemoteIpAddress`, y la IP nunca participa en autenticación, autorización ni aislamiento entre ligas (Spec 010 R-22, T-21). El middleware de encabezados reenviados solo procesa `X-Forwarded-Proto` (R-23).
- La excepción temporal de `GET /{slug}/equipos` (Spec 002 §10) quedó cerrada el 2026-11-19.
- Los endpoints públicos de estadísticas (Spec 009 R-26) solo se mapean si `Estadisticas:EndpointsPublicosHabilitados` es `true`; por defecto es `false` en todos los ambientes y apagados responden `404`. Nunca lo enciendas en un handoff ni en un archivo de configuración versionado: encenderlo en producción es decisión del propietario, después de verificar la Spec 010.

## Estadísticas (Spec 009)

- Posiciones, goleadores y valla se calculan en cada consulta desde la **planilla vigente** de cada partido, sin caché y sin sumar versiones. Cada respuesta lee de una sola foto de la base: transacción `REPEATABLE READ`.
- El reglamento de cada torneo es dato versionado (`reglamentos_torneo`, sin `UPDATE` ni `DELETE`). Nunca asumas un valor deportivo: si falta una sección, la respuesta es `409 configuracion_pendiente`. `Confirmado` es una declaración del Admin y no cambia ningún cálculo.
- El cálculo (`GoalFlow.Application.Estadisticas.Calculo`) es puro: sin E/S, sin reloj, sin cultura; todo orden usa comparación ordinal.
- Los resultados esperados del Apéndice A de la Spec 009 están congelados: si la implementación no coincide, detente; nunca ajustes la regla ni el valor esperado.

## Funciones de IA (ADR-12, Spec 007)

- El proveedor de LLM va detrás de `IGeneradorDeTexto`; adaptador `HttpClient` propio, sin paquetes nuevos y sin Polly. `IA:Habilitada` es `false` por defecto: con la IA apagada no se registra el consumidor `ia.resumen-partido`, no corre el backfill y no se llama al proveedor. Nunca la enciendas en un handoff.
- Se resume solo la versión vigente; se genera como máximo un resumen por (partido, huella de la entrada) y como máximo 3 llamadas pagadas por (partido, huella), contadas en la base de datos. Las plantillas deterministas no llaman al modelo ni tocan el presupuesto.
- Presupuesto por liga y por mes en `presupuestos_ia`: se cuentan los tokens con el endpoint gratuito y se reserva **antes** de llamar, con un `ExecuteUpdateAsync` condicionado (compare-and-swap), nunca verificar y luego insertar. Se concilia después con el uso reportado. Una llamada incierta (sin respuesta) conserva su reserva; un exceso de costo se registra completo, nunca se recorta.
- Montos en micro-dólares enteros, redondeados hacia arriba. El mes es el mes UTC del `TimeProvider` inyectado; la conciliación actualiza el mes de la llamada.
- **Verificador determinista (Spec 008):** un texto del modelo se verifica contra su entrada canónica **antes** de guardarse; si se rechaza no se guarda, la llamada se concilia con el resultado `verificacion_rechazada:{versión}:{reglas}` y se reintenta con la misma solicitud dentro del tope de 3 llamadas. La publicación nunca se guarda: se deriva al leer con `SelectorDePublicacion` (huella vigente, no `Borrador` y aprobado por el verificador actual). Todo cambio de reglas sube `VersionDelVerificador` y corre de nuevo el corpus. El verificador es puro: sin E/S, sin `Regex`, sin reloj ni cultura. Nunca debilites una regla ni cambies un veredicto del corpus para que pase una prueba.
- La entrada al modelo es el JSON canónico de la Spec 007 R-08: sin identificadores, códigos, `sub` del Admin ni texto libre. Los nombres de equipos y jugadores son datos no confiables (riesgo de inyección de prompts) y viajan solo dentro del bloque de datos del mensaje de usuario, nunca en el texto de sistema.
- Nunca registres en logs la entrada, el texto de sistema, el texto generado, nombres, la clave de API, cuerpos de solicitud o respuesta, valores de encabezados ni mensajes de excepción.
- En CI no hay llamadas reales al proveedor: se usa un generador falso y un `HttpMessageHandler` de prueba. La prueba de humo con la clave real solo corre si existe su variable de entorno; sin ella se informa como omitida, nunca como aprobada.
- Toda búsqueda vectorial se filtra por `TenantId`.

## Definición de terminado

Los tests del handoff pasan sin haberse modificado, se cumplen los criterios de aceptación, no hay advertencias nuevas, no hay secretos en el diff y, si cambió una decisión de arquitectura, existe o se actualizó su ADR en `docs/adr/`.

## Esfuerzo y modelo

Por defecto, esfuerzo medio. Sube el esfuerzo o el modelo solo para bugs difíciles; las decisiones de diseño se discuten en el chat de arquitectura, no aquí.
