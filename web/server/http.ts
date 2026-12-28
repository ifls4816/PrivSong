import type { IncomingMessage, ServerResponse } from 'node:http'
import { Readable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import type { ReadableStream } from 'node:stream/web'
import { promisify } from 'node:util'
import { gzip } from 'node:zlib'
import { GatewayError } from './errors'

const compress = promisify(gzip)
const MAX_BODY = 4 * 1024 * 1024

export const acceptsGzip = (req: IncomingMessage): boolean => /\bgzip\b/.test(String(req.headers['accept-encoding'] ?? ''))

export async function sendJson(req: IncomingMessage, res: ServerResponse, status: number, value: unknown): Promise<void> {
  let body = Buffer.from(JSON.stringify(value))
  const headers: Record<string, string | number> = { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', Vary: 'Accept-Encoding' }
  // A library of 20,000 songs is some 8 MB of very repetitive text.
  if (body.length > 2048 && acceptsGzip(req)) {
    body = await compress(body, { level: 5 })
    headers['Content-Encoding'] = 'gzip'
  }
  res.writeHead(status, { ...headers, 'Content-Length': body.length })
  res.end(body)
}

export async function readJson(req: IncomingMessage): Promise<Record<string, unknown>> {
  // A form on another site can't send this type without asking first.
  if (!req.headers['content-type']?.startsWith('application/json')) throw new GatewayError('invalid', '请求格式无效')
  const chunks: Buffer[] = []
  let size = 0
  for await (const chunk of req as AsyncIterable<Buffer>) {
    size += chunk.length
    if (size > MAX_BODY) throw new GatewayError('invalid', '请求内容过大')
    chunks.push(chunk)
  }
  try {
    const value: unknown = JSON.parse(Buffer.concat(chunks).toString('utf8'))
    if (value && typeof value === 'object' && !Array.isArray(value)) return value as Record<string, unknown>
  } catch { /* the same answer as for JSON of the wrong shape */ }
  throw new GatewayError('invalid', '请求格式无效')
}

export function readCookie(req: IncomingMessage, name: string): string | null {
  for (const part of (req.headers.cookie ?? '').split(';')) {
    const equals = part.indexOf('=')
    if (equals > 0 && part.slice(0, equals).trim() === name) return part.slice(equals + 1).trim()
  }
  return null
}

export const isHttps = (req: IncomingMessage): boolean =>
  'encrypted' in req.socket || String(req.headers['x-forwarded-proto'] ?? '').split(',')[0]?.trim() === 'https'

/**
 * Whether a request that changes something came from our own page. Browsers only send Sec-Fetch-Site
 * over HTTPS and to localhost, so on a plain-HTTP home network the Origin has to do.
 */
export function isSameOrigin(req: IncomingMessage): boolean {
  const site = req.headers['sec-fetch-site']
  if (site !== undefined) return site === 'same-origin'
  const { origin } = req.headers
  return typeof origin === 'string' && URL.canParse(origin) && new URL(origin).host === req.headers.host
}

/** Passes a media response on as it arrives. The browser hanging up ends the request behind it. */
export async function sendMedia(res: ServerResponse, upstream: Response, headers: Record<string, string>): Promise<void> {
  const passed: Record<string, string> = { ...headers }
  for (const name of ['content-length', 'content-range', 'accept-ranges', 'last-modified', 'etag']) {
    const value = upstream.headers.get(name)
    if (value !== null) passed[name] = value
  }
  res.writeHead(upstream.status, passed)
  if (!upstream.body || res.req.method === 'HEAD') {
    await upstream.body?.cancel()
    res.end()
    return
  }
  await pipeline(Readable.fromWeb(upstream.body as ReadableStream), res)
}
