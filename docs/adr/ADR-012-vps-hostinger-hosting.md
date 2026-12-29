# ADR-012: Hosting de la API y la web en el VPS de Hostinger (preparado, pendiente de corte)

**Estado:** Aceptado (dic 2026): el VPS será el **único** hosting de API y web; Railway y Vercel se abandonan. Infraestructura lista en el repo, **pendiente de ejecutar el corte** (hasta entonces Railway + Vercel siguen sirviendo producción)
**Fecha:** Diciembre 2026
**Módulos afectados:** Infraestructura (hosting de `apps/api` y `apps/web`)
**Reemplaza parcialmente:** la viñeta «VPS genérico (ej. Hostinger) descartado para esta fase» de `CLAUDE.md` §3 (Infraestructura por fase)

## Contexto

Hoy GymApp corre en dos plataformas administradas: la API en Railway (`railway.toml`) y la web en Vercel
(`gym-app-web-six.vercel.app`). Se detectaron dos problemas:

- El plan **Hobby de Vercel no permite uso comercial** (ToS), y subir a Pro/Railway Pro suma costo recurrente por dos proveedores.
- Ya existe un **VPS de Hostinger** (32 GB de RAM, `72.61.4.66`) operado con éxito por el mismo equipo para Nexus Finance,
  AuditMind, Agropoly y DTEs: usuario `deploy`, PM2, nginx, certbot, firewall y DNS en Hostinger (un registro A por subdominio; no hay comodín).
  La objeción original de CLAUDE.md (que el equipo asumiría backups, parches, SSL y uptime) ya está en buena parte absorbida:
  esa operación existe y está probada para los otros sistemas.

## Decisión

Preparar el despliegue de **API y web en ese VPS**, siguiendo el patrón de Nexus Finance (`deploy/deploy.sh` + PM2 + nginx +
GitHub Actions por SSH), pero **sin ejecutar ni publicar nada** hasta decidir el corte (`docs/GUIA_DESPLIEGUE_VPS.md`):

- `gymapp-api` (NestJS) en `127.0.0.1:4050` y `gymapp-web` (Next.js) en `127.0.0.1:3050`, tras nginx con HTTPS, en dos subdominios.
- Una sola instancia de la API (corre crons con `@nestjs/schedule`; en cluster se duplicarían).
- **Supabase se mantiene como proveedor de PostgreSQL y Storage, sin cambios.** La decisión de «nunca auto-hospedar Postgres»
  de CLAUDE.md sigue vigente: lo que se mueve es solo el cómputo (Node), que no guarda estado. Los respaldos (ADR-011) no cambian.
- El workflow `deploy-vps.yml` queda **solo manual** y `cd.yml` (Railway/Vercel) también es solo manual: quien despliega en cada push es la integración de GitHub de Railway y Vercel, que sigue conectada hasta el corte.

## Alternativas consideradas

1. **Quedarse en Railway + Vercel y pagar Vercel Pro:** válido y de menor carga operativa; descartado por ahora por costo
   recurrente adicional y porque el VPS ya está pagado y subutilizado. Descartado por decisión del dueño: Railway y Vercel se abandonan; solo se mantienen vivos hasta completar el corte y mientras haya apps móviles viejas en uso.
2. **Todo en Railway (web incluida):** lo que decía CLAUDE.md; elimina Vercel pero mantiene el costo de Railway por servicio.
3. **Docker/Compose en el VPS:** más aislamiento, pero rompe la convención del resto de sistemas del VPS (PM2) y añade una capa
   que el equipo no usa hoy en producción.

## Consecuencias

**Positivo:** un solo proveedor de cómputo ya pagado; sin restricción comercial de Vercel; despliegue idéntico al de Nexus
(el equipo ya lo sabe operar); la web llama a la API por loopback (menos latencia y sin salida a Internet).

**Negativo / a vigilar:**

- **VPS compartido:** un despliegue de GymApp compite por RAM y CPU con los otros sistemas (la compilación de Next usa hasta ~6 GB).
  Un fallo del VPS tumba todos los sistemas a la vez (hoy Railway/Vercel aíslan a GymApp).
- **Crons duplicados durante el traslado:** si la API de Railway y la del VPS corren a la vez contra la misma base, las tareas
  programadas se ejecutan dos veces (avisos, dunning). El corte debe apagar Railway antes del siguiente `:00` (ver la guía).
- **App móvil:** las versiones instaladas conservan la URL de Railway; Railway no puede borrarse hasta que casi nadie las use.
  Recomendado un dominio propio de GymApp para la API móvil.
- **Zona horaria:** los crons sin `timeZone` usan la del servidor; el VPS debe estar en UTC como Railway.
- **Más carga operativa** (parches, SSL, uptime) recae en el equipo; mitigada por la experiencia ya existente con el VPS.

## Cambios de código asociados

- `apps/api/src/main.ts`: `trust proxy` (IP real del cliente detrás de nginx; también correcto detrás de Railway).
- `apps/web/next.config.ts`: `distDir` configurable (`NEXT_DIST_DIR`) para compilar sin tocar el `.next` en servicio.
