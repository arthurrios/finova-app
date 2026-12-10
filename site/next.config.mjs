import { fileURLToPath } from 'node:url';
/** @type {import('next').NextConfig} */
const root = fileURLToPath(new URL('.', import.meta.url));

const nextConfig = {
  turbopack: { root },
  output: 'export',
  trailingSlash: false,
  images: { unoptimized: true },
  poweredByHeader: false,
  experimental: { globalNotFound: true },
};
export default nextConfig;
