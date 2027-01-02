import react from '@vitejs/plugin-react';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vite';

// The sign-in page is the only public part of the site.
export default defineConfig({ root: 'login', publicDir: 'static', plugins: [react()], resolve: { alias: { './pt': fileURLToPath(new URL('login/pt.ts', import.meta.url)) } }, build: { outDir: '../../public', emptyOutDir: true, assetsDir: 'login-assets', assetsInlineLimit: 0, rolldownOptions: { input: 'login/login.html' } } });
