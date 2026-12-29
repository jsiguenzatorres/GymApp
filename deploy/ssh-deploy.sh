#!/usr/bin/env bash
# ════════════════════════════════════════════════════════════════════════════
# deploy/ssh-deploy.sh — despliegue directo por SSH desde tu PC, sin GitHub Actions.
#
# Hace lo mismo que .github/workflows/deploy-vps.yml: entra al VPS y corre deploy/deploy.sh como el
# usuario `deploy`. Sirve cuando la Action no arranca (p. ej. se acabaron los minutos de Actions).
# Desde Git Bash, en la raíz del repositorio:
#
#   ./deploy/ssh-deploy.sh           despliega origin/main
#   ./deploy/ssh-deploy.sh --estado  commit del VPS, estado de PM2 y salud de web/API
#
# - Despliega origin/main (deploy.sh hace git reset --hard origin/main): primero `git push`.
#   Se niega si hay commits locales sin subir.
# - Llave SSH: ~/.ssh/id_ed25519_vps (GYMAPP_VPS_KEY para usar otra).
# ════════════════════════════════════════════════════════════════════════════
set -euo pipefail

VPS="${GYMAPP_VPS:-root@72.61.4.66}"
KEY="${GYMAPP_VPS_KEY:-$HOME/.ssh/id_ed25519_vps}"
WEB_URL="https://gymapp.ianovatechsystems.com"
API_URL="https://gymapp-api.ianovatechsystems.com"
APP_DIR="/home/deploy/gymapp"

vps() { ssh -i "$KEY" -o ConnectTimeout=15 "$VPS" "$@"; }

estado() {
  git fetch -q origin main
  echo "==> origin/main: $(git rev-parse --short origin/main) · VPS: $(vps "cd $APP_DIR && git rev-parse --short HEAD")"
  vps 'su deploy -c "pm2 jlist"' | python3 -c '
import json, sys
for p in json.load(sys.stdin):
    if p["name"] in ("gymapp-web", "gymapp-api"):
        print("==> %s: %s (reinicios: %s)" % (p["name"], p["pm2_env"]["status"], p["pm2_env"]["restart_time"]))
'
  echo "==> $API_URL/api/v1/health: $(curl -s -o /dev/null -w '%{http_code}' "$API_URL/api/v1/health")"
  echo "==> $WEB_URL/login: $(curl -s -o /dev/null -w '%{http_code}' "$WEB_URL/login")"
}

desplegar() {
  git fetch -q origin main
  if [ -n "$(git log origin/main..HEAD --oneline)" ]; then
    echo "Hay commits locales sin subir: primero git push origin main." >&2
    exit 1
  fi
  local sha log
  sha=$(git rev-parse --short origin/main)
  log="/tmp/deploy-gymapp-$sha.log"
  echo "==> Desplegando $sha (registro en el VPS: $log)"
  vps "(nohup su deploy -c 'cd $APP_DIR && ./deploy/deploy.sh' > $log 2>&1 &)"

  local seen=0 steps n i
  for i in $(seq 1 80); do # hasta 20 minutos
    sleep 15
    steps=$(vps "grep -E '^==>' $log || true")
    n=$(printf '%s\n' "$steps" | grep -c . || true)
    if [ "$n" -gt "$seen" ]; then
      printf '%s\n' "$steps" | tail -n "$((n - seen))"
      seen=$n
    fi
    if printf '%s\n' "$steps" | grep -q 'Despliegue completado'; then
      estado
      return 0
    fi
    if ! vps "pgrep -u deploy -f 'deploy/deploy.sh' > /dev/null"; then
      if vps "grep -q 'Despliegue completado' $log"; then
        estado
        return 0
      fi
      echo "El despliegue terminó sin éxito. Últimas líneas del registro:" >&2
      vps "tail -30 $log" >&2
      exit 1
    fi
  done
  echo "El despliegue sigue después de 20 minutos: revisá $log en el VPS." >&2
  exit 1
}

case "${1:-}" in
  --estado) estado ;;
  "") desplegar ;;
  *)
    echo "Uso: $0 [--estado]" >&2
    exit 2
    ;;
esac
