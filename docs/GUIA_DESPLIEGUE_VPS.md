# Guía de despliegue de GymApp en el VPS de Hostinger

> **Estado: LISTO, PENDIENTE DE EJECUTAR EL CORTE. Decisión (dic 2026): el VPS será el único hosting; Railway y Vercel se abandonan.** Todo lo necesario está en el repo (carpeta `deploy/`, un workflow manual y esta guía),
> pero **nada se ejecutó en el VPS** y GymApp **sigue publicado en Railway (API) + Vercel (web)**. Nada de lo de aquí
> arranca solo: el workflow nuevo es solo manual y los scripts los corrés vos en el VPS.
>
> Se calcó del despliegue de Nexus Finance (`C:\Sistemas\Nexus Finance\deploy\`), que ya corre en el mismo VPS.

---

## 1. Qué se va a montar

```
                         Internet (HTTPS, certbot)
                                   │
                    ┌──────────────┴──────────────┐
                    │  nginx (VPS 72.61.4.66)     │   ← el ÚNICO que escucha en 80/443
                    └──────┬───────────────┬──────┘
   gymapp.ianovatechsystems.com     gymapp-api.ianovatechsystems.com
                           │               │
                127.0.0.1:3050      127.0.0.1:4050
                PM2 gymapp-web      PM2 gymapp-api
                (Next.js 15)        (NestJS 11)
                           │               │
                           └──── API_URL=http://127.0.0.1:4050 (la web llama a la API por loopback)
                                           │
                                  Supabase (PostgreSQL + Storage)  ← NO se mueve; sigue igual
```

| Cosa           | Valor                                                                                                                 |
| -------------- | --------------------------------------------------------------------------------------------------------------------- |
| Carpeta en VPS | `/home/deploy/gymapp` (usuario `deploy`, nunca root)                                                                  |
| Web            | PM2 `gymapp-web` · puerto **3050** · `https://gymapp.ianovatechsystems.com`                                           |
| API            | PM2 `gymapp-api` · puerto **4050** · `https://gymapp-api.ianovatechsystems.com`                                       |
| Base de datos  | Supabase (proyecto `iynirtcehmufkeaeniuy`, cuenta `familiasiguenzalopez@gmail.com`) — **sin cambios**                 |
| DNS            | **Sin comodín:** hay que crear 2 registros A (`gymapp` y `gymapp-api` → `72.61.4.66`) en el DNS de Hostinger (paso 1) |
| Redis          | **No hace falta**: el código de la API no lo usa hoy                                                                  |
| Respaldos      | Siguen igual (GitHub Actions → R2); la base no vive en el VPS                                                         |

**Puertos:** el VPS es compartido. Ya están ocupados (según los repos de cada sistema) 3000 (DTEs), 3002 y 4002 (Nexus),
3008, 4003, 8003 y 3310 (AuditMind), 3040 (Agropoly). GymApp usa **3050 y 4050**. `deploy/preflight.sh` lo confirma en el
propio VPS antes de instalar nada (puede haber sistemas que no están en esta máquina).

## 2. Qué quedó preparado en el repo

| Archivo                                 | Para qué                                                                                                          |
| --------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `deploy/preflight.sh`                   | Revisión **de solo lectura** del VPS: Node, pm2, nginx, certbot, RAM/disco, puertos libres, DNS                   |
| `deploy/setup-vps.sh`                   | Instalación inicial **idempotente**: pnpm, llave de solo lectura para GitHub, clon del repo, plantillas `.env`    |
| `deploy/deploy.sh`                      | El despliegue: código → deps → compila API → compila web en `.next-new` → migra la base → recarga PM2 → comprueba |
| `deploy/ecosystem.config.cjs`           | PM2: `gymapp-api` (4050) y `gymapp-web` (3050), una sola instancia cada una                                       |
| `deploy/nginx-gymapp-web.conf`          | nginx de la web                                                                                                   |
| `deploy/nginx-gymapp-api.conf`          | nginx de la API (cabeceras de IP real, timeouts para IA, subidas de hasta 25 MB)                                  |
| `deploy/env/api.env.production.example` | Plantilla de variables de la API (sin valores reales)                                                             |
| `deploy/env/web.env.production.example` | Plantilla de variables de la web (sin valores reales)                                                             |
| `deploy/ssh-deploy.sh`                  | Despliegue desde tu PC por SSH, sin GitHub Actions (plan B) y `--estado`                                          |
| `.github/workflows/deploy-vps.yml`      | Despliegue desde GitHub Actions — **solo manual** (`workflow_dispatch`) hasta que decidas el corte                |

### Dos cambios de código (necesarios para el VPS, inofensivos en Railway/Vercel)

1. **`apps/api/src/main.ts` — `trust proxy`.** Detrás de nginx la IP real del cliente llega en `X-Forwarded-For`. Sin esto
   `req.ip` sería siempre `127.0.0.1`: el rate limit (20 req/s y 200 req/min) sería **un solo contador para todos los
   usuarios** y la huella de sesión perdería la IP. Se confía en 1 proxy (ajustable con `TRUST_PROXY_HOPS`). Railway también
   es un proxy, así que el cambio le sirve igual.
2. **`apps/web/next.config.ts` — `distDir: process.env.NEXT_DIST_DIR || '.next'`.** Permite compilar en `.next-new` sin tocar el
   `.next` que está sirviendo (el sitio no se cae durante los minutos de compilación). Sin la variable (Vercel, desarrollo) todo
   funciona como antes.

> Estos dos cambios y toda la carpeta `deploy/` **están sin commitear/subir**. El VPS despliega desde GitHub, así que hay que
> subirlos antes del primer despliegue (paso 2).

---

## 3. Antes de empezar (juntar datos)

- [ ] **Variables de la API**: Railway → servicio `gymapp-api` → Variables → _Raw editor_ (copiarlas todas; se pegan en el VPS).
      Las que **no pueden cambiar**: `ENCRYPTION_KEY` (cifra los secretos 2FA: si cambia, nadie con 2FA puede entrar),
      `JWT_SECRET`/`JWT_REFRESH_SECRET` (si cambian, se cierran todas las sesiones) y `QR_SECRET` (sin él la API usa uno de desarrollo).
- [ ] **Variables de la web**: Vercel → proyecto → Settings → Environment Variables (`AUTH_SECRET` sobre todo).
- [ ] La **contraseña de la base** vigente (la que se cambió en septiembre) — nunca pegarla en un chat.
- [ ] Acceso `root` al VPS (terminal de Hostinger o `ssh -i ~/.ssh/id_ed25519_vps root@72.61.4.66`).

## 4. Pasos (en este orden)

### Paso 1 — Revisar el VPS (solo lectura)

```powershell
scp deploy/preflight.sh root@72.61.4.66:/tmp/
ssh root@72.61.4.66 "bash /tmp/preflight.sh"
```

Tiene que terminar en «LISTO». Si algún puerto sale ocupado, cambiar 3050/4050 en `deploy/ecosystem.config.cjs`,
`deploy/deploy.sh` (`API_PORT`/`WEB_PORT`), los dos `nginx-*.conf` y `API_URL` de `web.env.production.example`.

**Registros DNS (único ✗ del preflight del 2026-12-29).** `ianovatechsystems.com` no tiene comodín: cada subdominio tiene su
propio registro. En hPanel → Dominios → `ianovatechsystems.com` → DNS / Nameservers → _Administrar registros DNS_, crear **dos
registros A**: `gymapp` → `72.61.4.66` y `gymapp-api` → `72.61.4.66` (TTL por defecto). Comprobar con
`nslookup gymapp.ianovatechsystems.com` y `nslookup gymapp-api.ianovatechsystems.com`; certbot (paso 5) no funciona hasta que resuelvan.

**Resultado del preflight del 2026-12-29 (VPS `72.61.4.66`):** Ubuntu 24.04, 31 GB de RAM (10.9 GB libres), 208 GB de disco,
zona horaria UTC, Node 22.22, PM2 6.0, nginx 1.24, certbot, usuario `deploy`, puertos 3050/4050 libres y `nginx -t` correcto.
`pnpm` del VPS es un shim de corepack (no se instala con `npm -g`): `setup-vps.sh` fija 10.33.2 para el usuario `deploy`.

### Paso 2 — Subir los cambios a GitHub

Commitear y subir `deploy/`, `.github/workflows/deploy-vps.yml`, `docs/GUIA_DESPLIEGUE_VPS.md`, `apps/api/src/main.ts` y
`apps/web/next.config.ts`. **Ojo:** Railway y Vercel despliegan cada push a `main` con su propia integración de GitHub (`cd.yml` es solo manual), así que ese push **sí** reactualiza
la versión actual (con los dos cambios de código, que son compatibles). El VPS no se entera de nada.

### Paso 3 — Preparar el VPS (`setup-vps.sh`, dos pasadas)

```powershell
scp deploy/setup-vps.sh root@72.61.4.66:/tmp/
ssh root@72.61.4.66 "bash /tmp/setup-vps.sh"
```

1ª pasada: instala pnpm 10, genera una llave SSH para el usuario `deploy` y **se detiene mostrando la llave pública**.
Pegarla en <https://github.com/jsiguenzatorres/GymApp/settings/keys> → _Add deploy key_ (**sin** «Allow write access»).
Es una llave de **solo lectura** de ese único repo: no se usan tokens personales ni se guardan en el remote.
2ª pasada (mismo comando): clona el repo en `/home/deploy/gymapp` y deja las plantillas `.env` con permisos 600.

### Paso 4 — Llenar las variables de entorno

```bash
nano /home/deploy/gymapp/apps/api/.env              # API  (valores de Railway)
nano /home/deploy/gymapp/apps/web/.env.production   # web  (valores de Vercel + las URLs del VPS)
```

Reemplazar cada `CAMBIAR`. `deploy.sh` **se niega a arrancar** si queda alguno, o si falta `QR_SECRET`, `ENCRYPTION_KEY`,
`NEXT_PUBLIC_API_URL`, etc. (así no se compila la web apuntando a `localhost`). Verificar en `DATABASE_URL`/`DIRECT_URL` que el
ref sea `iynirtcehmufkeaeniuy` y la región `aws-1-us-west-2` (ver CLAUDE.md §20).

### Paso 5 — nginx y HTTPS

```bash
cp /home/deploy/gymapp/deploy/nginx-gymapp-web.conf /etc/nginx/sites-available/gymapp.ianovatechsystems.com
cp /home/deploy/gymapp/deploy/nginx-gymapp-api.conf /etc/nginx/sites-available/gymapp-api.ianovatechsystems.com
ln -s /etc/nginx/sites-available/gymapp.ianovatechsystems.com     /etc/nginx/sites-enabled/
ln -s /etc/nginx/sites-available/gymapp-api.ianovatechsystems.com /etc/nginx/sites-enabled/
nginx -t && systemctl reload nginx
certbot --nginx -d gymapp.ianovatechsystems.com -d gymapp-api.ianovatechsystems.com
```

Hasta que la app esté corriendo, nginx devolverá 502 en esos dos hosts; no afecta a ningún otro sitio.

### Paso 6 — Primer despliegue (⚠ leer la advertencia de crons)

```bash
su - deploy -c 'cd /home/deploy/gymapp && ./deploy/deploy.sh'
```

Tarda ~5-10 min la primera vez. Al final comprueba `…/api/v1/health` y `/login` y escribe «Despliegue completado».
Verificar a mano: `https://gymapp-api.ianovatechsystems.com/api/v1/health` y entrar a `https://gymapp.ianovatechsystems.com`.

> **⚠ Crons duplicados.** Apenas arranca, la API del VPS corre sus tareas programadas contra la **misma base** que la de Railway.
> Hay tareas **cada hora en punto** (dunning, citas/CRM, recordatorios de comida, horarios), diarias a las 08:00 y 09:00
> (hora El Salvador: retención, dunning diario, suscripciones de producto), la de renovaciones a las 03:00 y el risk score cada 6 h.
> Estas dos últimas (y la del día 1 de cada mes) **no fijan zona horaria: usan la del servidor**. Railway corre en UTC; el VPS
> tiene que estar también en UTC o esas tareas cambian de hora (`timedatectl`; `preflight.sh` lo avisa).
> Si las dos APIs viven a la vez en un «:00», las dos mandan los mismos avisos o cobros. Por eso:
> **hacer el primer despliegue y las pruebas pasados los :05 de una hora y apagar la API de Railway antes del siguiente :00**
> (Railway → `gymapp-api` → Settings → _Pause_/Remove deployment), o bien apagar Railway **antes** de arrancar el VPS
> aceptando unos minutos sin servicio. No dejar las dos corriendo toda la noche.

### Paso 7 — PM2 al arrancar el VPS

Si Nexus/otros ya hicieron `pm2 startup` para el usuario `deploy`, no hay nada que hacer (`deploy.sh` ya corre `pm2 save`).
Para comprobarlo: `systemctl status pm2-deploy`. Si no existe: `pm2 startup systemd -u deploy --hp /home/deploy` y ejecutar el
comando que imprime.

### Paso 8 — Despliegue automático desde GitHub (opcional, cuando se decida el corte)

En GitHub → repo GymApp → Settings → Secrets and variables → Actions, crear `VPS_HOST` (`72.61.4.66`), `VPS_USER` (`deploy`) y
`VPS_SSH_KEY` (llave **privada** de una llave nueva que autorice a `deploy`; no reutilizar la del repo de Nexus):

```powershell
ssh-keygen -t ed25519 -C "gymapp-github-actions" -f $env:TEMP\gymapp-actions -N '""'
# la .pub → /home/deploy/.ssh/authorized_keys en el VPS ; la privada → secret VPS_SSH_KEY ; luego borrar ambas de la PC
```

Probar con _Actions → Deploy — VPS Hostinger → Run workflow_. Para que despliegue solo en cada push, ver el encabezado del
workflow (y **desconectar el repo en Railway y Vercel**, o se desplegaría en los dos lados).

---

## 5. El corte desde Railway/Vercel (Railway y Vercel se abandonan; este es el orden para no cortar el servicio)

Orden recomendado, con la lista de lo que hoy apunta a Railway/Vercel y hay que cambiar:

1. **Primero probar en paralelo** (pasos 1-6) sin cambiar nada más: la web del VPS ya habla con la misma base. Probar login, un
   check-in, una cita, subir una foto (Storage), una consulta a ZEUS/ARIA (Gemini).
2. **Webhooks externos** → cambiar la URL a `https://gymapp-api.ianovatechsystems.com/api/v1/...`:
   - MercadoPago (`API_URL` ya lo arma solo en cada pago nuevo) y Stripe (Dashboard → Webhooks)
   - WhatsApp Business / Meta (webhook de verificación) y bot de Telegram (`setWebhook`)
3. **App móvil.** `EXPO_PUBLIC_API_URL` se «hornea» al compilar con EAS. Las apps ya instaladas **seguirán llamando a Railway**
   hasta que los usuarios actualicen: **no borrar Railway hasta que casi nadie use la versión vieja** (o dejarlo como respaldo con
   la API pausada y reactivarla si hiciera falta).
   _Recomendación:_ para la app móvil usar un **dominio propio de GymApp** (p. ej. `api.tudominio.com`), no un subdominio de
   `ianovatechsystems.com`; así, si algún día la API se mueve de servidor, basta cambiar el DNS y las apps ya instaladas siguen
   funcionando. Cambiar de dominio: sección 7.
4. **Apagar** la API en Railway antes de un «:00» (ver advertencia de crons) y la web en Vercel (con un solo dominio nuevo, Vercel
   deja de recibir tráfico; además el plan Hobby de Vercel no permite uso comercial).
5. **Cuando el VPS ya esté sirviendo bien:** en `deploy-vps.yml` cambiar el disparador a `push` en `main` y **borrar `cd.yml`**, `railway.toml`, `railway.web.toml` y `.vercelignore` y **desconectar el repo en Railway y Vercel**, que son los que despliegan en cada push con su propia integración de GitHub (desconectarlos antes deja la producción actual sin actualizaciones, y activar el `push` antes de que existan los secretos del VPS haría fallar cada push).
6. Cancelar las suscripciones de Railway y Vercel solo después del punto 3 (app móvil) y de confirmar que ya no llega tráfico a ellos. Pasar CLAUDE.md §3 y el workflow de CI/CD a «solo VPS».

## 6. Operación diaria

```bash
su - deploy -c 'pm2 status'                       # estado
su - deploy -c 'pm2 logs gymapp-api --lines 100'  # logs de la API  (gymapp-web para la web)
su - deploy -c 'pm2 restart gymapp-api'           # reiniciar solo la API
su - deploy -c 'cd /home/deploy/gymapp && ./deploy/deploy.sh'   # desplegar lo que haya en main
./deploy/ssh-deploy.sh --estado                   # desde tu PC: commit del VPS, PM2 y salud
```

- **Volver atrás:** `git reset --hard <commit bueno>` en `/home/deploy/gymapp` + `./deploy/deploy.sh` (las migraciones de Prisma
  no se deshacen: si un despliegue trajo una migración, el retroceso de código debe ser compatible con ella). El `dist` anterior
  de la API queda en `apps/api/dist.prev`.
- **Logs de PM2:** si no está instalado, `pm2 install pm2-logrotate` (una vez) para que no llenen el disco.
- **RAM:** el VPS es compartido; la compilación de Next usa hasta ~6 GB de heap. No desplegar GymApp a la vez que Nexus/AuditMind
  (`deploy.sh` ya impide dos despliegues de GymApp simultáneos, pero no cruza proyectos).
- **No usar modo `cluster` ni más de una instancia de `gymapp-api`:** correría cada cron dos veces.

## 7. Cambiar de dominio (cuando se compre el de GymApp)

1. DNS: registros A de `app.` y `api.` (o los nombres elegidos) → `72.61.4.66`.
2. Reemplazar `gymapp.ianovatechsystems.com` y `gymapp-api.ianovatechsystems.com` en: los dos `nginx-*.conf`, `CORS_ORIGINS`/`APP_URL`/
   `API_URL` de `apps/api/.env`, `NEXT_PUBLIC_API_URL`/`NEXTAUTH_URL` de `apps/web/.env.production`, `deploy/ssh-deploy.sh` y `preflight.sh`.
3. `certbot --nginx -d <nuevo-web> -d <nuevo-api>`, `nginx -t && systemctl reload nginx`, y **redesplegar** (la URL pública de la API está
   horneada en la web).
4. Webhooks y app móvil: sección 5.

## 8. Tareas pendientes y modelo recomendado

| Tarea                                                                       | Modelo                                                                           |
| --------------------------------------------------------------------------- | -------------------------------------------------------------------------------- |
| Pasos 1-6 de esta guía (seguir lo escrito, llenar variables, primer deploy) | **Sonnet** (patrón ya definido); **Haiku** para revisar `preflight`/`pm2 status` |
| Falla rara en el primer despliegue (compilación, Prisma, nginx, memoria)    | **Opus** — el diagnóstico correcto al primer intento es lo caro                  |
| Corte (webhooks, app móvil, apagar Railway/Vercel, crons duplicados)        | **Sonnet**, con revisión humana: toca cobros y notificaciones reales             |
| Actualizar CLAUDE.md y mover el workflow a `push`                           | **Haiku**                                                                        |
