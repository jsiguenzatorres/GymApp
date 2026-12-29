#!/usr/bin/env bash
# ════════════════════════════════════════════════════════════════════════════
# GymApp — revisión previa del VPS (SOLO LECTURA: no instala, no crea, no cambia nada).
#
# Se corre UNA vez en el VPS (como root) antes del primer despliegue, porque el VPS es compartido con
# otros sistemas y hay que confirmar que GymApp cabe sin pisarlos. Desde esta PC (Git Bash):
#   scp deploy/preflight.sh root@72.61.4.66:/tmp/ && ssh root@72.61.4.66 'bash /tmp/preflight.sh'
#
# Sale con código 1 si hay algún ✗ (algo que arreglar antes de seguir). Los ⚠ son avisos.
# ════════════════════════════════════════════════════════════════════════════
set -uo pipefail

WEB_PORT=3050
API_PORT=4050
WEB_HOST="gymapp.ianovatechsystems.com"
API_HOST="gymapp-api.ianovatechsystems.com"
VPS_IP="72.61.4.66"

FAIL=0
ok()   { echo "  ✓ $*"; }
warn() { echo "  ⚠ $*"; }
bad()  { echo "  ✗ $*"; FAIL=1; }

echo "== Sistema"
. /etc/os-release 2>/dev/null && ok "SO: ${PRETTY_NAME:-desconocido}"
MEM_GB=$(awk '/MemTotal/ {printf "%.0f", $2/1024/1024}' /proc/meminfo)
MEM_FREE_GB=$(awk '/MemAvailable/ {printf "%.1f", $2/1024/1024}' /proc/meminfo)
ok "RAM: ${MEM_GB} GB totales, ${MEM_FREE_GB} GB disponibles ahora"
[ "${MEM_FREE_GB%.*}" -ge 3 ] 2>/dev/null || warn "Menos de 3 GB libres: la compilación de Next.js (~4-6 GB de heap) puede fallar por memoria"
DISK_FREE=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
ok "Disco libre en /: ${DISK_FREE} GB"
[ "${DISK_FREE:-0}" -ge 10 ] || warn "Menos de 10 GB libres en disco (node_modules + .next + dist pesan varios GB)"

TZ_NOW=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo desconocida)
if [ "$TZ_NOW" = "UTC" ] || [ "$TZ_NOW" = "Etc/UTC" ]; then ok "Zona horaria: $TZ_NOW (igual que Railway)"
else warn "Zona horaria: $TZ_NOW — Railway corre en UTC. Los crons sin zona fija de la API (renovaciones 03:00, risk score cada 6 h, mensual) cambiarían de hora; usar UTC o aceptarlo a sabiendas"; fi

echo "== Herramientas"
if command -v node >/dev/null; then
  NODE_MAJOR=$(node -p 'process.versions.node.split(".")[0]')
  if [ "$NODE_MAJOR" -ge 20 ]; then ok "Node $(node -v)"; else bad "Node $(node -v): GymApp necesita >= 20"; fi
else bad "Node no está instalado"; fi
# No se ejecuta `pnpm -v`: si pnpm es un shim de corepack, eso DESCARGA una versión (no es solo lectura).
command -v pnpm  >/dev/null && ok "pnpm presente ($(readlink -f "$(command -v pnpm)")); setup-vps.sh fija 10.33.2 para el usuario deploy" || warn "pnpm no está instalado (corepack enable)"
command -v pm2   >/dev/null && ok "pm2 $(pm2 -v)"  || bad  "pm2 no está instalado"
command -v nginx >/dev/null && ok "nginx $(nginx -v 2>&1 | cut -d/ -f2)" || bad "nginx no está instalado"
command -v certbot >/dev/null && ok "certbot instalado" || bad "certbot no está instalado (hace falta para el HTTPS)"
command -v git   >/dev/null && ok "git $(git --version | cut -d' ' -f3)" || bad "git no está instalado"
command -v flock >/dev/null && ok "flock disponible" || bad "flock no está disponible (lo usa deploy.sh; paquete util-linux)"
command -v curl  >/dev/null && ok "curl disponible" || bad "curl no está instalado"

echo "== Usuario y carpeta"
if id deploy >/dev/null 2>&1; then ok "Usuario 'deploy' existe"; else bad "No existe el usuario 'deploy'"; fi
if [ -d /home/deploy/gymapp ]; then warn "/home/deploy/gymapp ya existe (¿una instalación previa?)"; else ok "/home/deploy/gymapp libre"; fi

echo "== Puertos (deben estar LIBRES: $WEB_PORT web, $API_PORT API)"
for p in $WEB_PORT $API_PORT; do
  if ss -ltnH "sport = :$p" 2>/dev/null | grep -q .; then
    bad "Puerto $p YA está en uso por: $(ss -ltnpH "sport = :$p" 2>/dev/null | awk '{print $NF}' | head -1) — cambiarlo en deploy/ecosystem.config.cjs, deploy.sh y los nginx"
  else ok "Puerto $p libre"; fi
done
echo "  (referencia — puertos en escucha hoy en el VPS:)"
ss -ltnH 2>/dev/null | awk '{print $4}' | sed 's/.*://' | sort -n | uniq | tr '\n' ' ' | sed 's/^/    /'; echo

echo "== nginx"
for h in $WEB_HOST $API_HOST; do
  if grep -rqs "server_name[^;]*\b${h}\b" /etc/nginx/sites-enabled /etc/nginx/conf.d 2>/dev/null; then
    warn "Ya hay un server_name $h en nginx (¿ya instalado, o choque con otro sitio?)"
  else ok "$h sin configurar todavía en nginx"; fi
done
nginx -t >/dev/null 2>&1 && ok "nginx -t pasa con la configuración actual" || warn "nginx -t falla hoy (arreglar antes de agregar sitios)"

echo "== DNS (deben resolver a $VPS_IP)"
for h in $WEB_HOST $API_HOST; do
  R=$(getent hosts "$h" | awk '{print $1}' | head -1)
  if [ "$R" = "$VPS_IP" ]; then ok "$h → $R"
  elif [ -z "$R" ]; then bad "$h no resuelve: crear el registro A $h → $VPS_IP en el DNS de Hostinger (este dominio NO tiene comodín)"
  else warn "$h → $R (se esperaba $VPS_IP)"; fi
done

echo "== PM2 (procesos existentes — GymApp no debe pisar sus nombres)"
if command -v pm2 >/dev/null; then
  PM2_OUT=$(su - deploy -c 'pm2 jlist' 2>/dev/null || pm2 jlist 2>/dev/null)
  echo "$PM2_OUT" | grep -o '"name":"[^"]*"' | sort -u | sed 's/"name":/    /' || true
  echo "$PM2_OUT" | grep -qE '"name":"gymapp-(api|web)"' && warn "Ya existen procesos gymapp-* en PM2"
fi

echo
if [ "$FAIL" -eq 0 ]; then echo "Resultado: LISTO para instalar GymApp (revisá los ⚠ si hay)."; else echo "Resultado: hay ✗ por arreglar antes de seguir."; fi
exit "$FAIL"
