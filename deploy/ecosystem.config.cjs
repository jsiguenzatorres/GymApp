// GymApp — PM2 ecosystem para el VPS de Hostinger (compartido con Nexus Finance, AuditMind, Agropoly, DTEs).
//
// Puertos (solo escuchan en 127.0.0.1; nginx es lo único público):
//   gymapp-api  → 4050   (NestJS)
//   gymapp-web  → 3050   (Next.js)
// Verificados contra los demás proyectos del VPS: 3000, 3002, 3008, 3040, 4002, 4003, 8003, 3310 ya están ocupados.
// `deploy/preflight.sh` revisa en el propio VPS que 3050/4050 sigan libres antes del primer arranque.
//
// Variables de entorno (NO van en este archivo ni en git):
//   /home/deploy/gymapp/apps/api/.env          → la API (ConfigModule de Nest lo carga solo; Prisma también)
//   /home/deploy/gymapp/apps/web/.env.production → la web (Next lo lee en `build` y en `start`)
//
// IMPORTANTE: la API se queda en UNA sola instancia (fork). Corre crons (@nestjs/schedule): con varias
// instancias/cluster cada tarea se ejecutaría repetida (doble cobro de recordatorios, doble dunning, etc.).

const REPO_DIR = '/home/deploy/gymapp';

module.exports = {
  apps: [
    {
      name: 'gymapp-api',
      cwd: `${REPO_DIR}/apps/api`,
      script: 'dist/main.js',
      instances: 1,
      exec_mode: 'fork',
      env: {
        NODE_ENV: 'production',
        PORT: 4050,
        LISTEN_HOST: '127.0.0.1',
      },
      max_memory_restart: '1G',
      autorestart: true,
      watch: false,
      // Da tiempo a cerrar conexiones de Prisma al recargar.
      kill_timeout: 8000,
    },
    {
      name: 'gymapp-web',
      cwd: `${REPO_DIR}/apps/web`,
      // Con pnpm el binario de next vive en apps/web/node_modules, no en la raíz.
      script: 'node_modules/next/dist/bin/next',
      args: 'start -p 3050 -H 127.0.0.1',
      instances: 1,
      exec_mode: 'fork',
      env: {
        NODE_ENV: 'production',
        PORT: 3050,
      },
      max_memory_restart: '1G',
      autorestart: true,
      watch: false,
    },
  ],
};
