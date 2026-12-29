# Guía de configuración — Respaldo automático de Supabase (plan Free)

El plan Free de Supabase no incluye backups automáticos ni point-in-time recovery, y pausa el proyecto tras 7 días sin actividad real contra la base de datos. Este mecanismo resuelve ambas cosas sin necesidad de subir a Supabase Pro: un workflow de GitHub Actions corre `pg_dump` cada día y sube el respaldo a Cloudflare R2. Ver la decisión completa en `docs/adr/ADR-011-supabase-backup-strategy.md`.

## 1. Crear un bucket dedicado en Cloudflare R2

1. Entra al dashboard de Cloudflare → **R2** → **Create bucket**.
2. Nómbralo, por ejemplo, `gymapp-backups` (mantenlo separado del bucket de storage de la app — `gymapp-storage` — para no mezclar respaldos con archivos de usuarios).
3. Región: automática (R2 no pide región específica).

## 2. Crear un token de API de R2 con permisos solo a ese bucket

4. En el dashboard de R2 → **Manage R2 API Tokens** → **Create API Token**.
5. Permisos: **Object Read & Write**, restringido únicamente al bucket `gymapp-backups` (no le des acceso a `gymapp-storage` — principio de mínimo privilegio).
6. Copia el **Access Key ID** y el **Secret Access Key** — el secreto solo se muestra una vez.
7. Anota también tu **Account ID** de Cloudflare (visible en la barra lateral del dashboard).

## 3. Obtener el connection string de Supabase para `pg_dump`

8. En el dashboard de Supabase → tu proyecto → **Connect** (botón en la parte superior).
9. Copia el connection string de la pestaña **"Session pooler"** (⚠️ no uses "Direct connection": esa solo resuelve por IPv6 salvo que pagues el add-on de IPv4, y los runners de GitHub Actions no tienen salida IPv6 — el job fallará al conectar).
10. Reemplaza `[YOUR-PASSWORD]` en el string por tu contraseña real de la base de datos.

## 4. Configurar los secrets en GitHub

11. Ve a **Settings → Secrets and variables → Actions** en el repo y crea:

    | Secret                   | Valor                                                         |
    | ------------------------ | ------------------------------------------------------------- |
    | `SUPABASE_DB_URL`        | El connection string del "Session pooler" del paso 9-10       |
    | `R2_ACCESS_KEY_ID`       | El Access Key ID del paso 6                                   |
    | `R2_SECRET_ACCESS_KEY`   | El Secret Access Key del paso 6                               |
    | `CLOUDFLARE_ACCOUNT_ID`  | El Account ID del paso 7                                      |
    | `R2_BACKUPS_BUCKET_NAME` | `gymapp-backups` (o el nombre que le hayas dado en el paso 2) |

    Si el repo tiene un ambiente `production` configurado (Settings → Environments), crea estos secrets ahí — el workflow ya está declarado con `environment: production`.

## 5. Probar el workflow manualmente

12. Ve a la pestaña **Actions** del repo → **Supabase DB Backup** → **Run workflow** (el trigger `workflow_dispatch` está habilitado justo para esto, no hace falta esperar al cron diario).
13. Revisa los logs: el paso "Generar el dump" debe mostrar un tamaño en bytes razonable (no unos pocos KB) y el paso "Subir a Cloudflare R2" debe terminar sin error.
14. Confirma en el dashboard de R2 que el archivo `gymapp-backup-<fecha>.dump` apareció en el bucket.

## 6. Cómo restaurar un respaldo

15. Baja el dump que necesites desde R2:
    ```bash
    aws s3 cp s3://gymapp-backups/gymapp-backup-2026-09-01_0300.dump . \
      --endpoint-url https://<CLOUDFLARE_ACCOUNT_ID>.r2.cloudflarestorage.com
    ```
16. Restaura con el script incluido en el repo:
    ```bash
    ./scripts/restore-supabase-backup.sh gymapp-backup-2026-09-01_0300.dump "<connection-string-destino>"
    ```
    El script usa `pg_restore --clean --if-exists`, así que sobreescribe los objetos existentes en la base de datos destino — úsalo contra una base vacía o de la que ya sabes que quieres reemplazar el contenido, nunca a ciegas contra producción.

## 7. Probar que un respaldo es restaurable (sin tocar producción)

17. Ve a **Actions → Supabase Restore Test → Run workflow**. Este workflow separado (`.github/workflows/supabase-restore-test.yml`) descarga el respaldo más reciente de R2 (o el que le indiques en el campo `dump_filename`), lo restaura en un Postgres desechable creado dentro del propio runner, y verifica con consultas reales que las tablas y los datos llegaron — todo se destruye al terminar el job, no usa la base de datos de producción en ningún momento.
18. Revisa el resumen del run (pestaña **Summary**) para ver cuántas tablas, gyms y miembros se restauraron. Si el job falla, el respaldo probado tiene un problema real.
19. Es normal ver una advertencia sobre la extensión `pg_cron` durante la restauración — ese Postgres desechable no la soporta (necesita configuración de servidor que un contenedor de prueba no tiene), pero no afecta la verificación de las tablas ni de los datos.

## Notas

- **Retención:** el workflow borra automáticamente del bucket los respaldos con más de 30 días, pero conserva siempre los 30 más recientes sin importar su antigüedad — ajustable cambiando `RETENTION_DAYS` y `KEEP_LAST` al inicio de `.github/workflows/supabase-backup.yml`.
- **Efecto secundario útil:** al conectarse a diario, este mismo job cuenta como actividad real contra la base de datos y evita que Supabase pause el proyecto Free por inactividad.
- **Costo:** $0 adicional — corre dentro de los minutos gratis de GitHub Actions (un job de pocos minutos, una vez al día) y R2 no cobra egress; el almacenamiento de los dumps (unos pocos MB/GB para un solo gym) cae dentro de la capa gratuita de R2.
- **Esto no es point-in-time recovery.** El peor caso de pérdida de datos es de hasta 24 horas (lo que pasó entre el último dump y el incidente). Si eso deja de ser aceptable, es momento de evaluar subir a Supabase Pro.
- **Nombre del archivo:** incluye fecha y hora en El Salvador (`gymapp-backup-YYYY-MM-DD_HHMM.dump`), no solo la fecha — así, si en el futuro se agrega un botón de "respaldar ahora" en el panel web, un respaldo manual el mismo día no sobreescribe el automático de la madrugada. La purga por `RETENTION_DAYS` solo reconoce este formato con hora; un archivo viejo sin hora en el nombre (de antes de este cambio) no se borra automáticamente y hay que limpiarlo a mano si hace falta.

## Ideas futuras (no implementado)

Hoy todo este proceso vive fuera de GymApp — GitHub Actions y el dashboard de Cloudflare R2 son la única forma de ver o disparar un respaldo. Si en algún momento se quiere traer esto al panel web admin, quedan dos piezas separadas, evaluadas pero no construidas:

- **Listar respaldos en el panel** — complejidad baja. Un endpoint en `apps/api` que llame `ListObjectsV2` de la API S3-compatible de R2 (posiblemente reusando el cliente de R2 que ya existe para el storage general de la app) más una página sencilla en `apps/web`. Medio día de trabajo aproximadamente; lo único que agrega fricción es que hay que duplicar las credenciales de R2 hacia Railway — hoy solo existen como secrets de GitHub Actions.
- **Botón "Respaldar ahora"** — complejidad moderada (uno o dos días). Dos formas de hacerlo:
  1. El botón dispara remotamente el workflow `Supabase DB Backup` vía la API de GitHub (`workflow_dispatch`, necesita un token con permiso `actions:write`) y el panel consulta el estado hasta que termine — reusa la lógica ya probada, sin duplicar código.
  2. Correr `pg_dump` directo desde el proceso de la API en Railway — evita depender de GitHub, pero obliga a instalar el cliente de Postgres ahí y manejarlo como job en background (el proyecto ya usa BullMQ, así que encajaría con ese patrón).

**Salvedad importante antes de implementar cualquiera de las dos:** este respaldo es de **toda la base de datos compartida de todos los gyms** (GymApp es multi-tenant sobre una sola base de datos), no de uno solo — es una herramienta de operador de la plataforma, no algo que un `GYM_OWNER` normal debería poder ver ni disparar. Si se construye, debe quedar restringido a `SUPER_ADMIN` únicamente; exponerlo a un rol de gym individual filtraría la existencia de otros gyms en la misma base de datos.
