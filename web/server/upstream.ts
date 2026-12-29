import { request as httpRequest, type IncomingMessage } from 'node:http'
import { request as httpsRequest } from 'node:https'
import { Readable } from 'node:stream'
import { ByteLengthQueuingStrategy } from 'node:stream/web'
import { GatewayError } from './errors'
import { checkHost, lookupOutside, plainAddress } from './inside'

export interface UpstreamRequest {
  url: string
  headers?: Record<string, string>
  /** Headers that prove who is asking. They go to the origin of `url` and nowhere else. */
  credentials: Record<string, string>
  /** Where the file may be, redirects included; without it, anywhere. */
  allows?: (url: URL) => boolean
  /** The server is the one PRIVSONG_SERVER names, so it may redirect to others on its own network. */
  isPinned?: boolean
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
  // fetch wraps what went wrong in an error of its own.
  const { code, cause } = error as { code?: string; cause?: { code?: string } }
  return new GatewayError('unreachable', CERTIFICATE_ERROR.test(cause?.code ?? code ?? '') ? '服务器证书不受信任' : '无法连接服务器')
}

const NO_BODY = new Set([204, 205, 304])

function toResponse(answer: IncomingMessage, url: URL, method: string): Response {
  const status = answer.statusCode!
  const headers = new Headers()
  for (const [name, values] of Object.entries(answer.headersDistinct)) for (const value of values ?? []) headers.append(name, value)
  const isEmpty = method === 'HEAD' || NO_BODY.has(status)
  if (isEmpty) answer.resume()
  const body = isEmpty ? null : Readable.toWeb(answer, { strategy: new ByteLengthQueuingStrategy({ highWaterMark: 256 * 1024 }) })
  return Object.defineProperty(new Response(body as ReadableStream | null, { status, headers }), 'url', { value: url.href })
}

interface Hop { method: string; headers: Record<string, string>; signal: AbortSignal; /** Where the first one was answered from, if this one has to stay there or go outside. */ home: string | null }

/** One request, and the address that answered it. Not with fetch, which has no say in where a name leads. */
function ask(url: URL, hop: Hop): Promise<{ response: Response; address: string }> {
  const { method, headers, signal, home } = hop
  if (home !== null) checkHost(url, home)
  return new Promise((resolve, reject) => {
    const request = (url.protocol === 'https:' ? httpsRequest : httpRequest)(
      // A connection of its own: one that's kept was made without looking where to.
      url, { method, headers, signal, ...(home === null ? {} : { agent: false, lookup: lookupOutside(home) }) },
      (answer) => {
        try {
          resolve({ response: toResponse(answer, url, method), address: plainAddress(answer.socket.remoteAddress ?? '') })
        } catch {
          // A status or a header that no response can have. Thrown from here it would end the gateway.
          answer.destroy()
          reject(new GatewayError('upstream', '服务器返回了无法识别的回复'))
        }
      },
    )
    request.on('error', (error: NodeJS.ErrnoException) => {
      // The server closed a connection that was kept for the next request, just as that one came.
      if (request.reusedSocket && error.code === 'ECONNRESET') resolve(ask(url, hop))
      else reject(error)
    })
    // It can also end without a word, as after an answer that only wants to change the protocol.
    request.on('close', () => reject(new Error('closed without a reply')))
    request.end()
  })
}

/**
 * Asks for a media file and follows redirects by hand: a file on a cloud drive answers with a link
 * to another host, which must never see the login. Once a redirect has left the server the login
 * stays behind for good, even if a later one points back. Unless the server is pinned, no redirect
 * leads to another machine behind the gateway: anyone could have it fetch pages from there.
 */
export async function openMedia(request: UpstreamRequest, options: OpenOptions = {}): Promise<Response> {
  const { method = 'GET', signal, timeout = 30_000 } = options
  const waiting = new AbortController()
  const timer = setTimeout(() => waiting.abort(), timeout)
  const home = new URL(request.url).origin
  let url = new URL(request.url)
  let trusted = true
  let address: string | null = null
  try {
    for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
      if (request.allows && !request.allows(url)) throw new GatewayError('upstream', '文件不在允许的地址上')
      const { response, address: answered } = await ask(url, {
        method, home: request.isPinned ? null : address,
        // Compressed audio gains nothing, and a decoded body would no longer match its Content-Length.
        headers: {
          Accept: '*/*', 'Accept-Encoding': 'identity', 'User-Agent': 'node',
          ...request.headers, ...options.headers, ...(trusted ? request.credentials : {}),
        },
        signal: signal ? AbortSignal.any([signal, waiting.signal]) : waiting.signal,
      })
      address ??= answered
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
