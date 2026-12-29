import { GatewayError } from './errors'

export interface UpstreamRequest {
  url: string
  headers?: Record<string, string>
  /** Headers that prove who is asking. They go to the origin of `url` and nowhere else. */
  credentials: Record<string, string>
  /** Where the file may be, redirects included; without it, anywhere. */
  allows?: (url: URL) => boolean
}

interface OpenOptions {
  method?: string
  headers?: Record<string, string>
  signal?: AbortSignal
  /** Milliseconds to wait for the response to begin; reading it may take as long as a song. */
  timeout?: number
}

const REDIRECTS = new Set([301, 302, 303, 307, 308])
const MAX_REDIRECTS = 5
const CERTIFICATE_ERROR = /CERT|SELF_SIGNED|UNABLE_TO_(VERIFY|GET)/

/** Says what went wrong without the address, which can carry a signed link to a cloud drive. */
function connectionError(error: unknown): GatewayError {
  const cause = error instanceof Error ? (error.cause as { code?: string } | undefined) : undefined
  return new GatewayError('unreachable', CERTIFICATE_ERROR.test(cause?.code ?? '') ? '服务器证书不受信任' : '无法连接服务器')
}

/**
 * Asks for a media file and follows redirects by hand: a file on a cloud drive answers with a link
 * to another host, which must never see the login. Once a redirect has left the server the login
 * stays behind for good, even if a later one points back.
 */
export async function openMedia(request: UpstreamRequest, options: OpenOptions = {}): Promise<Response> {
  const { method = 'GET', signal, timeout = 30_000 } = options
  const waiting = new AbortController()
  const timer = setTimeout(() => waiting.abort(), timeout)
  const home = new URL(request.url).origin
  let url = new URL(request.url)
  let trusted = true
  try {
    for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
      if (request.allows && !request.allows(url)) throw new GatewayError('upstream', '文件不在允许的地址上')
      const response = await fetch(url, {
        method, redirect: 'manual',
        // Compressed audio gains nothing, and a decoded body would no longer match its Content-Length.
        headers: { 'Accept-Encoding': 'identity', ...request.headers, ...options.headers, ...(trusted ? request.credentials : {}) },
        signal: signal ? AbortSignal.any([signal, waiting.signal]) : waiting.signal,
      })
      const location = REDIRECTS.has(response.status) ? response.headers.get('location') : null
      if (!location) return response
      await response.body?.cancel()
      url = new URL(location, url)
      if (url.protocol !== 'http:' && url.protocol !== 'https:') throw new GatewayError('upstream', '服务器给出了无效的跳转地址')
      trusted &&= url.origin === home
    }
    throw new GatewayError('upstream', '服务器跳转次数过多')
  } catch (error) {
    if (error instanceof GatewayError || signal?.aborted) throw error
    throw connectionError(error)
  } finally {
    clearTimeout(timer)
  }
}

/** One API call, read to the end. Redirects aren't followed: they'd take the login or a password along. */
export async function fetchText(
  url: string, init: { method?: string; headers?: Record<string, string>; body?: string } = {}, timeout = 20_000,
): Promise<{ status: number; text: string; cookies: string[] }> {
  try {
    const response = await fetch(url, { ...init, redirect: 'manual', signal: AbortSignal.timeout(timeout) })
    return { status: response.status, text: await response.text(), cookies: response.headers.getSetCookie() }
  } catch (error) {
    throw connectionError(error)
  }
}

/** Runs `task` over `items`, `limit` at a time, keeping their order. */
export async function mapLimited<T, R>(items: T[], limit: number, task: (item: T) => Promise<R>): Promise<R[]> {
  const results = new Array<R>(items.length)
  let next = 0
  const worker = async () => {
    while (next < items.length) {
      const at = next++
      results[at] = await task(items[at]!)
    }
  }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker))
  return results
}

export const isExpired = (error: unknown): boolean => error instanceof GatewayError && error.code === 'expired'

/** Null when one part of the library couldn't be fetched, so the rest still shows. A dead login still throws. */
export async function orNull<T>(part: string, fetching: Promise<T>): Promise<T | null> {
  try {
    return await fetching
  } catch (error) {
    if (isExpired(error)) throw error
    console.warn(`${part} not fetched: ${error instanceof Error ? error.message : 'unknown error'}`)
    return null
  }
}
