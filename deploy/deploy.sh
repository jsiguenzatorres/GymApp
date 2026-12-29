#!/usr/bin/env bash
set -euo pipefail

# ════════════════════════════════════════════════════════════════════════════
# GymApp — despliegue en el VPS de Hostinger (compartido con Nexus, AuditMind, Agropoly…)
#
#   Web (Next.js)  → PM2 `gymapp-web`  → 127.0.0.1:3050 → nginx → https://gymapp.ianovatechsystems.com
#   API (NestJS)   → PM2 `gymapp-api`  → 127.0.0.1:4050 → nginx → https://gymapp-api.ianovatechsystems.com
#
# Siempre como el usuario `deploy`, nunca como root (si no, .next y node_modules quedan de root y el
# siguiente despliegue falla con EACCES):
#   su - deploy -c 'cd /home/deploy/gymapp && ./deploy/deploy.sh'
#
# Orden pensado para que un fallo NO deje el sitio caído:
#   1. código  2. dependencias  3. compilar API  4. compilar web (en .next-new)
#   5. migrar la base  6. intercambiar .next + recargar PM2  7. comprobar que responden
# Si la compilación falla (3 o 4) todavía no se tocó ni la base ni lo que está sirviendo.
# ════════════════════════════════════════════════════════════════════════════

REPO_DIR="${GYMAPP_DIR:-/home/deploy/gymapp}"
API_PORT=4050
WEB_PORT=3050
API_ENV="$REPO_DIR/apps/api/.env"
WEB_ENV="$REPO_DIR/apps/web/.env.production"

if [ "$(id -u)" = "0" ]; then
  echo "ERROR: no corras este script como root. Usá: su - deploy -c 'cd $REPO_DIR && ./deploy/deploy.sh'" >&2
  exit 1
fi

# pnpm es un shim de corepack: dentro del repo usa la versión de package.json (10.33.2) sin preguntar.
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0

cd "$REPO_DIR"

# Un solo despliegue a la vez: dos `next build` sobre el mismo directorio se pisan.
exec 9>"/tmp/gymapp-deploy.lock"
if ! flock -n 9; then
  echo "ERROR: ya hay otro despliegue de GymApp en curso." >&2
  exit 1
fi

# ── 0. Guardias: archivos de entorno completos ───────────────────────────────
# Falla ANTES de compilar o migrar nada. Evita, p. ej., compilar la web sin NEXT_PUBLIC_API_URL
# (quedaría apuntando a localhost para siempre) o arrancar la API con el QR_SECRET de desarrollo.
check_env() {
  local file="$1"; shift
  if [ ! -f "$file" ]; then
    echo "ERROR: falta $file (plantilla en deploy/env/). Ver docs/GUIA_DESPLIEGUE_VPS.md." >&2
    exit 1
  fi
  local missing=""
  for key in "$@"; do
    local val
    val="$(grep -E "^${key}=" "$file" | tail -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//' || true)"
    if [ -z "$val" ] || [[ "$val" == *CAMBIAR* ]]; then missing="$missing $key"; fi
  done
  if [ -n "$missing" ]; then
    echo "ERROR: en $file faltan o siguen en «CAMBIAR»:$missing" >&2
    exit 1
  fi
}
check_env "$API_ENV" DATABASE_URL DIRECT_URL JWT_SECRET JWT_REFRESH_SECRET ENCRYPTION_KEY QR_SECRET CORS_ORIGINS SUPABASE_SERVICE_ROLE_KEY GEMINI_API_KEY1
check_env "$WEB_ENV" API_URL NEXT_PUBLIC_API_URL AUTH_SECRET NEXTAUTH_URL

# Aviso (no bloquea): el ref de la base de producción documentado en CLAUDE.md §20.
if ! grep -q "iynirtcehmufkeaeniuy" "$API_ENV"; then
  echo "AVISO: DATABASE_URL no apunta al proyecto Supabase de producción (iynirtcehmufkeaeniuy). ¿Es intencional?" >&2
fi

echo "==> [1/7] Traer el código (origin/main)"
git fetch origin main
git reset --hard origin/main
echo "    commit: $(git rev-parse --short HEAD) — $(git log -1 --pretty=%s)"

echo "==> [2/7] Instalar dependencias (solo API + web y lo que necesitan)"
# --frozen-lockfile: el lockfile manda; si package.json y pnpm-lock.yaml no coinciden, falla (igual que Railway).
# Se filtra para no bajar Expo/React Native (apps/mobile), que el VPS no usa.
pnpm install --frozen-lockfile --filter "@gymapp/api..." --filter "@gymapp/web..."

MISSING=""
[ -x "$REPO_DIR/apps/api/node_modules/.bin/nest" ] || MISSING="$MISSING nest"
[ -x "$REPO_DIR/apps/api/node_modules/.bin/prisma" ] || MISSING="$MISSING prisma"
[ -e "$REPO_DIR/apps/web/node_modules/next/dist/bin/next" ] || MISSING="$MISSING next"
if [ -n "$MISSING" ]; then
  echo "ERROR: faltan binarios críticos tras pnpm install:$MISSING" >&2
  exit 1
fi

echo "==> [3/7] Compilar la API (NestJS)"
pnpm --filter @gymapp/shared-types build
pnpm --filter @gymapp/api exec prisma generate
cd "$REPO_DIR/apps/api"
# `nest build` borra dist/ al empezar (deleteOutDir). Se respalda para poder restaurarlo si la compilación falla,
# y de paso queda el dist anterior (dist.prev) por si hay que volver atrás.
rm -rf dist.prev
if [ -d dist ]; then cp -a dist dist.prev; fi
if ! pnpm exec nest build; then
  echo "ERROR: falló la compilación de la API; se restaura el dist anterior." >&2
  rm -rf dist
  if [ -d dist.prev ]; then mv dist.prev dist; fi
  exit 1
fi
cd "$REPO_DIR"

echo "==> [4/7] Compilar la web (Next.js) en apps/web/.next-new, sin tocar el .next que está sirviendo"
# next.config.ts lee NEXT_DIST_DIR. Mientras compila (minutos) el sitio sigue con su .next intacto.
NEW_NEXT="apps/web/.next-new"
OLD_NEXT="apps/web/.next.old-$(date +%s)"
rm -rf "$NEW_NEXT"
# Los tipos que Next generó en el .next vivo referencian rutas que pueden haberse borrado y rompen la revisión de tipos.
rm -rf apps/web/.next/types 2>/dev/null || true
# El VPS tiene RAM de sobra (32 GB); se le da margen al heap de Node para «checking validity of types».
export NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=6144}"
export NEXT_DIST_DIR=".next-new"
BUILD_LOG="/tmp/build-gymapp-$(date +%s).log"
echo "    log: $BUILD_LOG"
if ! pnpm --filter @gymapp/web build 2>&1 | tee "$BUILD_LOG"; then
  echo "ERROR: falló la compilación de la web (el sitio sigue sirviendo la versión anterior). Últimas líneas:" >&2
  tail -30 "$BUILD_LOG" >&2
  rm -rf "$NEW_NEXT"
  git checkout -- apps/web/tsconfig.json apps/web/next-env.d.ts 2>/dev/null || true
  exit 1
fi
# Next reescribe tsconfig.json y next-env.d.ts apuntando a la carpeta de compilación; se devuelven a lo versionado.
git checkout -- apps/web/tsconfig.json apps/web/next-env.d.ts 2>/dev/null || true
unset NEXT_DIST_DIR

echo "==> [5/7] Migrar la base de datos (prisma migrate deploy)"
# Solo aplica migraciones pendientes y versionadas; jamás borra ni resetea. Usa DIRECT_URL.
pnpm --filter @gymapp/api exec prisma migrate deploy

echo "==> [6/7] Intercambiar .next y recargar PM2"
if [ -d apps/web/.next ]; then mv apps/web/.next "$OLD_NEXT"; fi
mv "$NEW_NEXT" apps/web/.next
if pm2 describe gymapp-api >/dev/null 2>&1 || pm2 describe gymapp-web >/dev/null 2>&1; then
  pm2 reload deploy/ecosystem.config.cjs --update-env
else
  pm2 start deploy/ecosystem.config.cjs
fi
pm2 save

echo "==> [7/7] Comprobar que responden"
wait_for() {
  local name="$1" url="$2" ok_codes="$3"
  for _ in $(seq 1 30); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url" || true)"
    case " $ok_codes " in *" $code "*) echo "    $name OK ($code)"; return 0;; esac
    sleep 2
  done
  echo "ERROR: $name no responde bien en $url (último código: ${code:-sin respuesta})." >&2
  echo "Revisá:  pm2 logs ${name} --lines 80" >&2
  return 1
}
HEALTH_OK=0
wait_for gymapp-api "http://127.0.0.1:${API_PORT}/api/v1/health" "200" || HEALTH_OK=1
# /login: 200 si carga; la web redirige al resto de rutas al login, que es pública.
wait_for gymapp-web "http://127.0.0.1:${WEB_PORT}/login" "200" || HEALTH_OK=1

# Restos de compilaciones anteriores (ya nadie los usa tras el reload). No debe fallar el despliegue.
rm -rf apps/web/.next.old-* apps/web/.next.failed-* 2>/dev/null || true

if [ "$HEALTH_OK" -ne 0 ]; then
  echo "==> Despliegue terminado CON ERRORES de salud (ver arriba). dist anterior de la API: apps/api/dist.prev" >&2
  exit 1
fi
echo "==> Despliegue completado: $(git rev-parse --short HEAD)"
