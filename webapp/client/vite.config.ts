import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

// The app goes inside the server folder: only the function can hand it out, after its checks.
export default defineConfig({ plugins: [react()], build: { outDir: '../server/app', emptyOutDir: true, assetsInlineLimit: 0 } });
