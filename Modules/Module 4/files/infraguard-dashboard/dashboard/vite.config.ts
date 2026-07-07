import { fileURLToPath, URL } from 'node:url'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  resolve: {
    alias: {
      // Import from '@/...' instead of long relative paths.
      '@': fileURLToPath(new URL('./src', import.meta.url)),
    },
  },
  server: {
    port: 5173,
    // Optional dev proxy to the InfraGuard server (kept commented until the
    // dashboard consumes real endpoints). Axios uses VITE_API_BASE_URL for now.
    // proxy: {
    //   '/api': { target: 'http://localhost:8443', changeOrigin: true },
    // },
  },
})
