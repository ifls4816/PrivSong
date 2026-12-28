import { readFileSync } from 'node:fs'
import react from '@vitejs/plugin-react'
import type { Plugin } from 'vite'
import { defineConfig } from 'vitest/config'
import { serviceWorker } from './plugins/serviceWorker.ts'

const { version } = JSON.parse(readFileSync(new URL('package.json', import.meta.url), 'utf8')) as { version: string }

/** `npm run dev` runs the gateway inside Vite's own server, so the page and its API share an origin there too. */
function gateway(): Plugin {
  return {
    name: 'privsong-gateway',
    apply: 'serve',
    configureServer(server) {
      let app: Promise<ReturnType<typeof import('./server/app').createApp>> | undefined
      server.watcher.on('change', (file) => { if (/[\\/]server[\\/]/.test(file)) app = undefined })
      server.middlewares.use((req, res, next) => {
        if (!req.url?.startsWith('/api/')) return next()
        app ??= Promise.all([server.ssrLoadModule('/server/app.ts'), server.ssrLoadModule('/server/config.ts')])
          .then(([{ createApp }, { readConfig }]) => createApp(readConfig(process.env)))
        app.then((handle) => handle(req, res)).catch(next)
      })
    },
  }
}

// The oldest that know light-dark(), which both themes are written with.
const BROWSERS = ['chrome123', 'edge123', 'firefox120', 'safari17.5']

export default defineConfig({
  plugins: [react(), gateway(), serviceWorker()],
  define: { __APP_VERSION__: JSON.stringify(version) },
  server: { port: 5180 },
  build: { outDir: 'dist/client', emptyOutDir: true, target: BROWSERS, modulePreload: { polyfill: false } },
  test: { include: ['test/**/*.test.ts'] },
})
