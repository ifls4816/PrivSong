import { readLarge, removeLarge } from './storage'

/** Filled by the service worker, plugins/sw.js. */
const COVERS = 'privsong-covers'

/** Without HTTPS there is no service worker, and the browser looks after the covers by itself. */
export const keepsCovers = 'caches' in window

/** Bytes taken by the covers of every account and by this account's library. */
export async function cacheSize(accountId: string): Promise<number> {
  const library = await readLarge(`library.${accountId}`)
  let size = library === undefined ? 0 : new Blob([JSON.stringify(library)]).size
  if (keepsCovers) {
    for (const response of await (await caches.open(COVERS)).matchAll()) size += Number(response.headers.get('content-length') ?? 0)
  }
  return size
}

/** The queue, the place in it, listening history and settings are kept elsewhere and stay. */
export async function clearCache(accountId: string): Promise<void> {
  await removeLarge(`library.${accountId}`)
  if (keepsCovers) await caches.delete(COVERS)
}

export function sizeText(bytes: number): string {
  if (bytes < 1024 * 1024) return `${Math.ceil(bytes / 1024)} KB`
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`
}
