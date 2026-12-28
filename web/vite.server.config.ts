import { readFileSync } from 'node:fs'
import { defineConfig } from 'vite'

const { version } = JSON.parse(readFileSync(new URL('package.json', import.meta.url), 'utf8')) as { version: string }

/** Packs the gateway into one file with nothing left to install beside it. */
export default defineConfig({
  define: { __APP_VERSION__: JSON.stringify(version) },
  publicDir: false,
  ssr: { noExternal: true },
  build: { ssr: 'server/index.ts', outDir: 'dist/server', emptyOutDir: true, target: 'node22', minify: false },
})
