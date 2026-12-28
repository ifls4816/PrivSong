import { createHash } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'
import type { IncomingMessage, ServerResponse } from 'node:http'
import { extname, join, relative, sep } from 'node:path'
import { gzipSync } from 'node:zlib'
import { acceptsGzip } from './http'

const TYPES: Record<string, string> = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.svg': 'image/svg+xml', '.png': 'image/png', '.webmanifest': 'application/manifest+json',
}

const PAGE_HEADERS = {
  'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self'; style-src-attr 'unsafe-inline'; img-src 'self' data: blob:; "
    + "media-src 'self' blob:; connect-src 'self'; worker-src 'self' blob:; manifest-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
  'Referrer-Policy': 'same-origin',
}

interface Asset { body: Buffer; zipped: Buffer | null; type: string; etag: string; immutable: boolean }

/** The built app, read once: it is small, and only files found at the start can ever be served. */
export function createStatic(root: string): (req: IncomingMessage, res: ServerResponse, path: string) => void {
  const assets = new Map<string, Asset>()
  for (const entry of readdirSync(root, { recursive: true, withFileTypes: true })) {
    if (!entry.isFile()) continue
    const file = join(entry.parentPath, entry.name)
    const body = readFileSync(file)
    const type = TYPES[extname(file)] ?? 'application/octet-stream'
    const path = `/${relative(root, file).split(sep).join('/')}`
    assets.set(path, {
      body, type, zipped: type === 'image/png' ? null : gzipSync(body),
      etag: `"${createHash('sha256').update(body).digest('base64url').slice(0, 22)}"`,
      // Vite puts a hash of the contents in these names.
      immutable: path.startsWith('/assets/'),
    })
  }

  return (req, res, path) => {
    // Any other address the browser opens as a page is one of the app's, which finds its own way from there.
    const isPage = path === '/' || req.headers.accept?.includes('text/html')
    const asset = assets.get(path) ?? (isPage ? assets.get('/index.html') : undefined)
    if (!asset || (req.method !== 'GET' && req.method !== 'HEAD')) {
      res.writeHead(asset ? 405 : 404, { 'Content-Type': 'text/plain; charset=utf-8' }).end(asset ? 'Method not allowed' : 'Not found')
      return
    }
    const headers: Record<string, string | number> = {
      'Content-Type': asset.type, ETag: asset.etag, Vary: 'Accept-Encoding',
      'Cache-Control': asset.immutable ? 'public, max-age=31536000, immutable' : 'no-cache',
      ...(asset.type.startsWith('text/html') ? PAGE_HEADERS : {}),
    }
    if (req.headers['if-none-match'] === asset.etag) {
      res.writeHead(304, headers).end()
      return
    }
    const body = asset.zipped && acceptsGzip(req) ? asset.zipped : asset.body
    if (body === asset.zipped) headers['Content-Encoding'] = 'gzip'
    res.writeHead(200, { ...headers, 'Content-Length': body.length }).end(req.method === 'HEAD' ? undefined : body)
  }
}
