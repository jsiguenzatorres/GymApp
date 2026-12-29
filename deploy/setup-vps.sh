#!/usr/bin/env bash
# ════════════════════════════════════════════════════════════════════════════
# GymApp — instalación inicial en el VPS de Hostinger. Se corre UNA vez, como root.
#
# Es IDEMPOTENTE: se puede repetir sin romper nada. NO toca nginx ni certbot (eso lo hacés vos a mano,
# pasos 5 y 6 de docs/GUIA_DESPLIEGUE_VPS.md) y NO arranca la aplicación. Solo prepara:
#   1. pnpm 10.33.2 (la versión que fija package.json) vía corepack, para el usuario deploy
#   2. una llave SSH de solo lectura para que el VPS pueda clonar el repo privado (deploy key de GitHub)
#   3. el clon del repo en /home/deploy/gymapp
#   4. las plantillas de variables de entorno (si no existen), con permisos 600
#
# Paso a paso, porque el 3 necesita que antes hayas pegado la llave pública en GitHub:
#   scp deploy/setup-vps.sh root@72.61.4.66:/tmp/
#   ssh root@72.61.4.66 'bash /tmp/setup-vps.sh'      ← 1ª vez: genera la llave, la muestra y se detiene
#   (pegar la llave en GitHub → Settings → Deploy keys; SIN permiso de escritura)
#   ssh root@72.61.4.66 'bash /tmp/setup-vps.sh'      ← 2ª vez: clona y deja las plantillas de .env
# ════════════════════════════════════════════════════════════════════════════
set -euo pipefail

REPO_SSH="git@github-gymapp:jsiguenzatorres/GymApp.git"
REPO_DIR="/home/deploy/gymapp"
KEY="/home/deploy/.ssh/id_ed25519_gymapp"
PNPM_VERSION="10.33.2"

if [ "$(id -u)" != "0" ]; then echo "Correr como root." >&2; exit 1; fi
id deploy >/dev/null 2>&1 || { echo "No existe el usuario 'deploy'." >&2; exit 1; }

echo "==> [1/4] pnpm $PNPM_VERSION (corepack, solo para el usuario deploy)"
# En este VPS /usr/bin/pnpm es un shim de corepack (no un pnpm global de npm): NO se usa `npm i -g pnpm`.
# Se descarga la versión exacta que fija package.json al caché de `deploy`; no afecta a Nexus ni a los demás sistemas.
su - deploy -c "cd /tmp && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack prepare pnpm@$PNPM_VERSION --activate"
echo "    pnpm de deploy: $(su - deploy -c 'cd /tmp && pnpm -v')"

echo "==> [2/4] Llave SSH de solo lectura para clonar el repo (deploy key)"
install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
if [ ! -f "$KEY" ]; then
  su - deploy -c "ssh-keygen -t ed25519 -C 'gymapp-vps-deploy-key' -f $KEY -N ''"
fi
SSH_CONF=/home/deploy/.ssh/config
if ! grep -q "Host github-gymapp" "$SSH_CONF" 2>/dev/null; then
  cat >> "$SSH_CONF" <<EOF

Host github-gymapp
  HostName github.com
  User git
  IdentityFile $KEY
  IdentitiesOnly yes
EOF
  chown deploy:deploy "$SSH_CONF"; chmod 600 "$SSH_CONF"
fi
su - deploy -c "ssh-keyscan -t ed25519 github.com >> /home/deploy/.ssh/known_hosts 2>/dev/null; sort -u -o /home/deploy/.ssh/known_hosts /home/deploy/.ssh/known_hosts"

echo "==> [3/4] Clonar el repositorio"
if [ -d "$REPO_DIR/.git" ]; then
  echo "    ya clonado en $REPO_DIR"
# `|| true`: GitHub cierra `ssh -T` con código 1 aunque acepte la llave, y con pipefail eso parecería un rechazo.
elif { su - deploy -c "ssh -o BatchMode=yes -T git@github-gymapp" 2>&1 || true; } | grep "successfully authenticated" >/dev/null; then
  su - deploy -c "git clone $REPO_SSH $REPO_DIR"
else
  echo
  echo "    GitHub todavía no acepta la llave. Pegá ESTA llave pública en:"
  echo "    https://github.com/jsiguenzatorres/GymApp/settings/keys → «Add deploy key»  (dejar SIN «Allow write access»)"
  echo
  cat "$KEY.pub"
  echo
  echo "    Después volvé a correr este script."
  exit 0
fi

echo "==> [4/4] Plantillas de variables de entorno (no se pisan si ya existen)"
API_ENV="$REPO_DIR/apps/api/.env"
WEB_ENV="$REPO_DIR/apps/web/.env.production"
[ -f "$API_ENV" ] || { install -m 600 -o deploy -g deploy "$REPO_DIR/deploy/env/api.env.production.example" "$API_ENV"; echo "    creado $API_ENV"; }
[ -f "$WEB_ENV" ] || { install -m 600 -o deploy -g deploy "$REPO_DIR/deploy/env/web.env.production.example" "$WEB_ENV"; echo "    creado $WEB_ENV"; }
chmod +x "$REPO_DIR/deploy/"*.sh

cat <<EOF

Listo. Falta (a mano, en este orden — ver docs/GUIA_DESPLIEGUE_VPS.md):
  a) Editar $API_ENV y $WEB_ENV reemplazando cada «CAMBIAR» con los valores reales
     (nano; las variables de la API salen de Railway, las de la web de Vercel).
  b) Instalar los sitios de nginx y pedir el certificado HTTPS (pasos 5 y 6 de la guía).
  c) Primer despliegue:  su - deploy -c 'cd $REPO_DIR && ./deploy/deploy.sh'
  d) Una sola vez, para que PM2 arranque solo tras un reinicio del VPS (si Nexus ya lo hizo, no hace falta):
     pm2 startup systemd -u deploy --hp /home/deploy   (y ejecutar el comando que imprime)
EOF
