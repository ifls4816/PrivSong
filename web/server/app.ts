import { randomBytes } from 'node:crypto'
import type { IncomingMessage, ServerResponse } from 'node:http'
import type { ErrorBody, NeteaseSource, PlaybackEvent, SessionInfo, SourceKind } from '../shared/types'
import type { Config } from './config'
import { EmbySource, signInToEmby } from './emby'
import { GatewayError } from './errors'
import { FnosSource, signInToFnos } from './fnos'
import { isTranscodeFile, rewritePlaylist } from './hls'
import { isHttps, isSameOrigin, readCookie, readJson, sendJson, sendMedia } from './http'
import { Netease, type NeteaseSession } from './netease'
import { loadKey, publicAccount, seal, unseal } from './session'
import type { Session, Source } from './source'
import { openMedia, type UpstreamRequest } from './upstream'

const SESSION_COOKIE = 'privsong_session'
const DEVICE_COOKIE = 'privsong_device'
/** Apart from the session, so that signing out of one leaves the other alone. */
const NETEASE_COOKIE = 'privsong_netease'
const COOKIE_DAYS = 180
/** The longest browsers keep a cookie. */
const LONGEST = 400
const ID = /^[\w-]{1,64}$/

interface Context {
  req: IncomingMessage
  res: ServerResponse
  url: URL
  /** Aborted when the browser hangs up. */
  signal: AbortSignal
  params: string[]
}

interface SignedIn extends Context {
  session: Session
  source: Source
  netease: Netease
  /** Sends the browser NetEase's session as it is now. */
  keepNetease(): void
}

/** What a handler returns is sent as JSON; undefined means it has answered by itself. */
type Handler<C> = (context: C) => Promise<unknown>

const DONE = {}

// ---- Reading what the browser sends ----

function text(value: unknown, limit: number, message: string): string {
  if (typeof value !== 'string' || !value.trim() || value.length > limit) throw new GatewayError('invalid', message)
  return value
}

function ids(value: unknown): string[] {
  if (!Array.isArray(value) || !value.every((id): id is string => typeof id === 'string' && ID.test(id))) {
    throw new GatewayError('invalid', '歌曲编号无效')
  }
  return value
}

function number(value: string | null, low: number, high: number, fallback: number): number {
  const parsed = Math.round(Number(value))
  return value !== null && Number.isFinite(parsed) ? Math.min(Math.max(parsed, low), high) : fallback
}

function neteaseSource(value: string | null | undefined): NeteaseSource {
  if (value !== 'daily' && value !== 'radar' && value !== 'likes') throw new GatewayError('invalid', '歌曲来源无效')
  return value
}

const playlistName = (value: unknown): string => text(value, 120, '请输入歌单名称').trim()
const playId = (value: unknown): string => {
  if (typeof value !== 'string' || !ID.test(value)) throw new GatewayError('invalid', '播放编号无效')
  return value
}

function playbackEvent(body: Record<string, unknown>): PlaybackEvent {
  const { event, position } = body
  if (event !== 'start' && event !== 'progress' && event !== 'stop') throw new GatewayError('invalid', '播放事件无效')
  return {
    event, trackId: ids([body.trackId])[0]!, playId: playId(body.playId), transcoding: body.transcoding === true,
    position: typeof position === 'number' && position >= 0 ? position : 0, paused: body.paused === true,
  }
}

// ---- Media ----

/** Never lets a server's reply pass for a page of ours. */
const MEDIA_HEADERS = { 'Content-Security-Policy': "default-src 'none'; sandbox", 'Cache-Control': 'no-store' }

function mediaType(upstream: Response): string {
  const type = upstream.headers.get('content-type') ?? ''
  return /^(?:audio|video)\/|^application\/ogg\b/i.test(type) ? type : 'application/octet-stream'
}

function refuse(status: number): GatewayError {
  if (status === 401) return new GatewayError('expired', '登录已过期')
  if (status === 404) return new GatewayError('not_found', '服务器上没有这个文件')
  return new GatewayError('upstream', `服务器返回错误 ${status}`)
}

/** Serves the first of the places a file can come from that has it. */
async function sendFile({ req, res, signal }: Context, places: UpstreamRequest[]): Promise<void> {
  const headers: Record<string, string> = req.headers.range ? { Range: req.headers.range } : {}
  let refusal: GatewayError | undefined
  for (const place of places) {
    const upstream = await openMedia(place, { method: req.method, headers, signal })
    if (upstream.ok || upstream.status === 416) {
      return sendMedia(res, upstream, { ...MEDIA_HEADERS, 'Content-Type': mediaType(upstream) })
    }
    await upstream.body?.cancel()
    refusal ??= refuse(upstream.status)
  }
  throw refusal
}

async function sendPlaylist({ res, signal }: Context, trackId: string, place: UpstreamRequest): Promise<void> {
  const upstream = await openMedia(place, { signal })
  if (!upstream.ok) {
    await upstream.body?.cancel()
    throw refuse(upstream.status)
  }
  const playlist = await upstream.text()
  if (!playlist.startsWith('#EXTM3U')) throw new GatewayError('upstream', '服务器没有返回播放列表')
  res.writeHead(200, { ...MEDIA_HEADERS, 'Content-Type': 'application/vnd.apple.mpegurl' })
  res.end(rewritePlaylist(playlist, upstream.url, trackId))
}

// ---- Routes ----

const SIGNED_IN: [method: string, path: RegExp, handler: Handler<SignedIn>][] = [
  ['GET', /^\/api\/session\/check$/, async ({ source }) => { await source.check(); return DONE }],
  ['GET', /^\/api\/library$/, ({ source }) => source.library()],
  ['GET', /^\/api\/favorites$/, ({ source }) => source.favorites()],
  ['PUT', /^\/api\/favorites\/([\w-]{1,64})$/, async ({ source, params: [id] }) => { await source.setFavorite(id!, true); return DONE }],
  ['DELETE', /^\/api\/favorites\/([\w-]{1,64})$/, async ({ source, params: [id] }) => { await source.setFavorite(id!, false); return DONE }],
  ['GET', /^\/api\/search$/, ({ source, url }) => source.search(text(url.searchParams.get('q'), 200, '请输入搜索词').trim())],
  // A fnOS folder goes by its path, which may begin or end with a space.
  ['GET', /^\/api\/folders$/, ({ source, url }) => source.folder(url.searchParams.has('parent') ? text(url.searchParams.get('parent'), 4096, '文件夹无效') : null)],
  ['POST', /^\/api\/progress$/, async ({ source, req }) => source.progress(ids((await readJson(req)).ids))],

  ['POST', /^\/api\/playlists$/, async ({ source, req }) => source.createPlaylist(playlistName((await readJson(req)).name))],
  ['PATCH', /^\/api\/playlists\/([\w-]{1,64})$/, async ({ source, req, params: [id] }) => {
    await source.renamePlaylist(id!, playlistName((await readJson(req)).name))
    return DONE
  }],
  ['DELETE', /^\/api\/playlists\/([\w-]{1,64})$/, async ({ source, params: [id] }) => { await source.deletePlaylist(id!); return DONE }],
  ['GET', /^\/api\/playlists\/([\w-]{1,64})\/tracks$/, ({ source, params: [id] }) => source.playlistTracks(id!)],
  ['POST', /^\/api\/playlists\/([\w-]{1,64})\/tracks$/, async ({ source, req, params: [id] }) => {
    const wanted = ids((await readJson(req)).ids)
    const present = new Set((await source.playlistTracks(id!)).map((track) => track.id))
    const added = [...new Set(wanted)].filter((track) => !present.has(track))
    if (added.length) await source.addToPlaylist(id!, added)
    return { count: present.size + added.length, added: added.length }
  }],
  ['PUT', /^\/api\/playlists\/([\w-]{1,64})\/tracks$/, async ({ source, req, params: [id] }) => {
    const body = await readJson(req)
    await source.replacePlaylist(id!, ids(body.expected), ids(body.next))
    return DONE
  }],

  ['GET', /^\/api\/cover$/, async ({ source, netease, session, url, res, signal }) => {
    // The account is in the address so that two servers using the same ids never share a cached picture.
    if (url.searchParams.get('account') !== publicAccount(session).id) throw new GatewayError('not_found', '没有封面')
    const id = text(url.searchParams.get('id'), 512, '封面编号无效')
    const size = number(url.searchParams.get('size'), 32, 1200, 400)
    const upstream = await openMedia(netease.cover(id, size) ?? source.cover(id, size), { signal })
    const type = upstream.headers.get('content-type') ?? ''
    if (!upstream.ok || !/^image\/(?!svg)/i.test(type)) {
      await upstream.body?.cancel()
      throw new GatewayError('not_found', '没有封面')
    }
    await sendMedia(res, upstream, { ...MEDIA_HEADERS, 'Content-Type': type, 'Cache-Control': 'private, max-age=604800' })
  }],
  ['GET', /^\/api\/tracks\/([\w-]{1,64})\/lyrics$/, ({ source, url, params: [id] }) => source.lyrics(id!, url.searchParams.has('cue'))],
  ['GET', /^\/api\/tracks\/([\w-]{1,64})\/stream$/, (context) => sendFile(context, context.source.original(context.params[0]!))],
  ['GET', /^\/api\/tracks\/([\w-]{1,64})\/hls\/start\.m3u8$/, async (context) => {
    const { source, url, signal, params: [id] } = context
    const options = {
      codec: url.searchParams.get('codec') === 'flac' ? 'flac' as const : 'opus' as const,
      bitrate: number(url.searchParams.get('bitrate'), 64, 320, 320), playId: playId(url.searchParams.get('play')),
    }
    const playlist = await source.startTranscode(id!, options)
    // Skipped while it was getting ready: the browser's own request to end it came too early to count.
    if (signal.aborted) return source.stopTranscode(id!, options.playId).then(() => undefined)
    return sendPlaylist(context, id!, playlist)
  }],
  ['GET', /^\/api\/tracks\/([\w-]{1,64})\/hls\/(.+)$/, async (context) => {
    const [id, file] = context.params as [string, string]
    if (!isTranscodeFile(file)) throw new GatewayError('not_found', '没有这个文件')
    const place = context.source.transcodeFile(id, file, context.url.searchParams)
    return file.endsWith('.m3u8') ? sendPlaylist(context, id, place) : sendFile(context, [place])
  }],
  ['POST', /^\/api\/tracks\/([\w-]{1,64})\/transcode\/heartbeat$/, async ({ source, params: [id] }) => ({ alive: await source.keepTranscode(id!) })],
  ['POST', /^\/api\/tracks\/([\w-]{1,64})\/transcode\/quit$/, async ({ source, req, params: [id] }) => {
    await source.stopTranscode(id!, playId((await readJson(req)).playId))
    return DONE
  }],
  ['POST', /^\/api\/playback$/, async ({ source, req }) => { await source.report(playbackEvent(await readJson(req))); return DONE }],

  ['POST', /^\/api\/netease\/login$/, async ({ netease, keepNetease }) => {
    const code = await netease.startSignIn()
    keepNetease()
    return code
  }],
  ['POST', /^\/api\/netease\/login\/check$/, async ({ netease, req, keepNetease }) => {
    const answer = await netease.checkSignIn(text((await readJson(req)).key, 256, '二维码无效'))
    if (answer.status === 'signed_in') keepNetease()
    return answer
  }],
  ['DELETE', /^\/api\/netease\/login$/, async ({ netease, keepNetease }) => {
    netease.signOut()
    keepNetease()
    return DONE
  }],
  ['GET', /^\/api\/netease\/account$/, ({ netease }) => netease.account()],
  ['GET', /^\/api\/netease\/lists\/(\w+)$/, async ({ netease, params: [source] }) => netease.songs(neteaseSource(source))],
  ['GET', /^\/api\/netease\/liked$/, ({ netease }) => netease.likedIds()],
  ['PUT', /^\/api\/netease\/liked\/(\d{1,20})$/, async ({ netease, params: [id] }) => { await netease.setLiked(id!, true); return DONE }],
  ['DELETE', /^\/api\/netease\/liked\/(\d{1,20})$/, async ({ netease, params: [id] }) => { await netease.setLiked(id!, false); return DONE }],
  ['GET', /^\/api\/netease\/songs\/(\d{1,20})\/lyrics$/, ({ netease, params: [id] }) => netease.lyrics(id!)],
  ['GET', /^\/api\/netease\/songs\/(\d{1,20})\/stream$/, async ({ netease, url, params: [id] }) =>
    netease.stream(id!, neteaseSource(url.searchParams.get('source')), number(url.searchParams.get('duration'), 0, 86_400_000, 0))],
  ['GET', /^\/api\/netease\/media$/, async (context) =>
    sendFile(context, [context.netease.file(text(context.url.searchParams.get('url'), 4096, '地址无效'))])],
]

export function createApp(config: Config): (req: IncomingMessage, res: ServerResponse) => Promise<void> {
  const key = loadKey(config.dataDir)

  const cookie = (req: IncomingMessage, name: string, value: string, days = COOKIE_DAYS): string =>
    `${name}=${value}; Path=/api; HttpOnly; SameSite=Strict; Max-Age=${days * 86_400}${isHttps(req) ? '; Secure' : ''}`

  const createSource = (session: Session): Source =>
    new (session.kind === 'fnos' ? FnosSource : EmbySource)(session, config.fixedServer !== null)

  const sessionOf = (req: IncomingMessage): Session | null => {
    const sealed = readCookie(req, SESSION_COOKIE)
    const session = sealed ? unseal(sealed, key) : null
    // Pinned to another server since: the old login must not reach a server that is no longer allowed.
    const { fixedServer } = config
    return session && fixedServer && (session.kind !== fixedServer.kind || session.serverUrl !== fixedServer.url) ? null : session
  }

  const neteaseOf = (req: IncomingMessage): Netease => {
    const sealed = readCookie(req, NETEASE_COOKIE)
    return new Netease(sealed ? unseal<NeteaseSession>(sealed, key, 'privsong-netease-1') : null, config.neteaseServer)
  }

  const sessionInfo = (req: IncomingMessage, session: Session | null): SessionInfo =>
    ({ account: session && publicAccount(session), fixedKind: config.fixedServer?.kind ?? null, netease: neteaseOf(req).isSignedIn })

  const signIn = async ({ req, res }: Context): Promise<SessionInfo> => {
    const body = await readJson(req)
    const kind: SourceKind = config.fixedServer?.kind ?? (body.kind === 'emby' ? 'emby' : 'fnos')
    const server = config.fixedServer?.url ?? text(body.server, 2048, '请输入服务器地址')
    const username = text(body.username, 256, '请输入用户名')
    const password = typeof body.password === 'string' ? body.password.slice(0, 1024) : ''
    const known = readCookie(req, DEVICE_COOKIE)
    const deviceId = known && /^[0-9a-f]{32}$/.test(known) ? known : randomBytes(16).toString('hex')
    const session = await (kind === 'fnos' ? signInToFnos : signInToEmby)(server, username, password, deviceId)
    res.setHeader('Set-Cookie', [cookie(req, SESSION_COOKIE, seal(session, key)), cookie(req, DEVICE_COOKIE, deviceId, LONGEST)])
    return sessionInfo(req, session)
  }

  const signOut = async ({ req, res }: Context): Promise<SessionInfo> => {
    const session = sessionOf(req)
    res.setHeader('Set-Cookie', cookie(req, SESSION_COOKIE, '', 0))
    // Not waited for: the server may be gone, or have dropped the login already.
    if (session) void createSource(session).signOut().catch(() => {})
    return sessionInfo(req, null)
  }

  const currentSession = async ({ req, res }: Context): Promise<SessionInfo> => {
    const session = sessionOf(req)
    if (session) res.setHeader('Set-Cookie', cookie(req, SESSION_COOKIE, seal(session, key)))
    return sessionInfo(req, session)
  }

  const open: Record<string, Handler<Context>> = {
    'GET /api/health': async () => ({ ok: true }),
    'GET /api/session': currentSession,
    'POST /api/session': signIn,
    'DELETE /api/session': signOut,
  }

  async function answer(context: Context): Promise<unknown> {
    const { req, url } = context
    const method = req.method === 'HEAD' ? 'GET' : req.method ?? 'GET'
    if (method !== 'GET' && !isSameOrigin(req)) throw new GatewayError('forbidden', '请求来源无效')
    const handler = open[`${method} ${url.pathname}`]
    if (handler) return handler(context)
    for (const [verb, pattern, route] of SIGNED_IN) {
      const match = verb === method ? pattern.exec(url.pathname) : null
      if (!match) continue
      const session = sessionOf(req)
      if (!session) throw new GatewayError('signed_out', '请先登录')
      const netease = neteaseOf(req)
      const keepNetease = () => { context.res.setHeader('Set-Cookie', cookie(req, NETEASE_COOKIE, seal(netease.session, key, 'privsong-netease-1'), LONGEST)) }
      return route({ ...context, params: match.slice(1), session, source: createSource(session), netease, keepNetease })
    }
    throw new GatewayError('not_found', '没有这个接口')
  }

  return async (req, res) => {
    const hangUp = new AbortController()
    res.once('close', () => { if (!res.writableFinished) hangUp.abort() })
    res.setHeader('X-Content-Type-Options', 'nosniff')
    res.setHeader('Cross-Origin-Resource-Policy', 'same-origin')
    try {
      const result = await answer({ req, res, url: new URL(req.url ?? '/', 'http://gateway'), signal: hangUp.signal, params: [] })
      if (result !== undefined && !res.headersSent) await sendJson(req, res, 200, result)
    } catch (error) {
      if (hangUp.signal.aborted) return
      if (res.headersSent) {
        // The server stopped halfway through a file. Cutting the connection tells the player so.
        res.destroy()
        return
      }
      const known = error instanceof GatewayError ? error : null
      if (!known) console.error(error)
      const body: ErrorBody = { code: known?.code ?? 'upstream', message: known?.message ?? '网关内部错误' }
      await sendJson(req, res, known?.status ?? 500, body)
    }
  }
}
