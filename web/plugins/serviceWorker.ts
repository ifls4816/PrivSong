import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import type { Plugin } from 'vite'

const PUBLIC_FILES = ['theme.js', 'manifest.webmanifest', 'icons/icon-192.png']

/**
 * Writes sw.js with the names of the files this build produced. The version is a hash of what they
 * hold, so the worker changes exactly when the app does.
 */
export function serviceWorker(): Plugin {
  return {
    name: 'privsong-service-worker',
    apply: 'build',
    generateBundle(_, bundle) {
      const built = Object.keys(bundle).filter((name) => name.startsWith('assets/'))
      const template = readFileSync(new URL('./sw.js', import.meta.url), 'utf8')
      const hash = createHash('sha256').update(template).update(built.join())
      for (const name of PUBLIC_FILES) hash.update(readFileSync(new URL(`../public/${name}`, import.meta.url)))
      const shell = ['/', ...[...PUBLIC_FILES, ...built].map((name) => `/${name}`)]
      this.emitFile({
        type: 'asset', fileName: 'sw.js',
        source: template.replace('__VERSION__', JSON.stringify(hash.digest('hex').slice(0, 12))).replace('__SHELL__', JSON.stringify(shell)),
      })
    },
  }
}
