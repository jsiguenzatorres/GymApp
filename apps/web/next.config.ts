import type { NextConfig } from 'next';

const nextConfig: NextConfig = {
  // deploy/deploy.sh compila en `.next-new` (NEXT_DIST_DIR) para no tocar el `.next` que está sirviendo
  // y luego intercambia las carpetas. Sin la variable (Vercel, desarrollo) se usa `.next` como siempre.
  distDir: process.env.NEXT_DIST_DIR || '.next',
  transpilePackages: ['@gymapp/ui-components', '@gymapp/shared-types', '@gymapp/shared-schemas'],
  images: {
    remotePatterns: [
      { protocol: 'https', hostname: '**.r2.cloudflarestorage.com' },
      { protocol: 'https', hostname: '**.cloudflare.com' },
    ],
  },
};

export default nextConfig;
