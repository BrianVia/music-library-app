import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// Same-origin in dev and prod: /rest and /auth go to Navidrome (nginx does this in production).
const navidrome = { target: 'http://localhost:4533', changeOrigin: true }
export default defineConfig({
  plugins: [react()],
  server: { host: true, port: 5180, proxy: { '/rest': navidrome, '/auth': navidrome } },
})
