import { defineConfig } from 'vite';

export default defineConfig({
  // Relative base so the built `dist/` can be hosted from any subpath
  // (GitHub Pages project sites serve under /<repo>/, not at the root).
  base: './',
  build: {
    target: 'es2022',
    sourcemap: false,
  },
});
