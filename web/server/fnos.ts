// Everything this project knows about the fnOS Music protocol. fnOS doesn't publish it and may change
// it, so it stays in this one file. See docs/飞牛音乐接入规范.md.
import { createHash, randomInt } from 'node:crypto'
import type { FolderContent, LibraryContent, Lyrics, PlaybackEvent, Playlist, Progress, Track } from '../shared/types'
import { GatewayError } from './errors'
import { readEmbeddedLyrics } from './lyricsTags'
import { byTitle, distinctBy } from './order'
import type { Session, Source, TranscodeOptions } from './source'
import { fetchText, mapLimited, orNull, type UpstreamRequest } from './upstream'

// Constants from fnOS's own web page, served to everyone who opens it.
const SIGN_PREFIX = 'NDzZTVxnRKP8Z0jXg1VAMonaG8akvh'
const API_KEY = '6D5602D4-A342-4799-A0F0-BB795E7167D0'

const PAGE_SIZE = 500
const UNAUTHORIZED = 120001
/** How long the transcoder may take to get its first piece ready. */
const TRANSCODE_START = 40_000
const AUDIOBOOK_LIBRARY = /有声书|听书|audiobook/i

const hash = (algorithm: string, text: string): string => createHash(algorithm).update(text, 'utf8').digest('hex')

// ---- Address, password, signature ----

function isPrivateIPv4(host: string): boolean {
  const parts = /^(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}$/.exec(host)
  if (!parts) return false
  const [a, b] = [Number(parts[1]), Number(parts[2])]
  return a === 10 || a === 127 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 169 && b === 254)
}

/** Fills in what people leave out of a server address. The result ends in `/` and has no `/music`. */
export function normalizeFnosAddress(raw: string): string {
  const invalid = new GatewayError('invalid', '服务器地址无效')
  let text = raw.trim()
  if (!text || /[?#]/.test(text)) throw invalid
  if (!text.includes('://')) {
    const [, host = '', port, rest = ''] = /^([^/:]+)(?::(\d+))?(.*)$/.exec(text) ?? []
    const isLocal = isPrivateIPv4(host) || host === 'localhost' || host.endsWith('.local')
    const scheme = port === '5667' ? 'https' : port === '5666' || isLocal ? 'http' : 'https'
    text = `${scheme}://${host}${port ? `:${port}` : isLocal ? ':5666' : ''}${rest}`
  }
  const url = URL.canParse(text) ? new URL(text) : null
  if (!url || !/^https?:$/.test(url.protocol) || !url.hostname || url.username || url.password) throw invalid
  const segments = url.pathname.split('/').filter(Boolean)
  const music = segments.indexOf('music')
  const path = (music < 0 ? segments : segments.slice(0, music)).map((segment) => `${segment}/`).join('')
  return `${url.origin}/${path}`
}

export const passwordDigest = (password: string): string => hash('sha256', password)

export interface SignedParts {
  method: string
  path: string
  query: Record<string, string>
  body: string
  nonce: string
  timestamp: string
}

/** A GET signs its query, sorted and not percent-encoded; anything else signs the body as sent. */
export function signature({ method, path, query, body, nonce, timestamp }: SignedParts): string {
  const data = method === 'GET' ? Object.keys(query).sort().map((key) => `${key}=${query[key]}`).join('&') : body
  return hash('md5', [SIGN_PREFIX, path, nonce, timestamp, hash('md5', data), API_KEY].join('_'))
}

function authx(method: string, path: string, query: Record<string, string>, body: string): string {
  const nonce = String(randomInt(100_000, 1_000_000))
  const timestamp = String(Date.now())
  return `nonce=${nonce}&timestamp=${timestamp}&sign=${signature({ method, path, query, body, nonce, timestamp })}`
}

// ---- What the server sends ----

interface FnosTrack {
  guid: string
  title?: string
  coverId?: string | null
  year?: number | null
  discNo?: number | null
  trackNo?: number | null
  duration?: number | null
  isCue?: boolean | null
  createdAt?: number | null
  accessStatus?: number | null
  album?: { guid?: string; name?: string; coverId?: string | null } | null
  artists?: { name?: string }[] | null
  isFavorite?: boolean | null
  audioSpec?: { format?: string; codec?: string; bitrate?: number; path?: string } | null
}

interface FnosPlaylist { guid: string; name: string; coverId?: string | null; trackCount?: number }
interface FnosPage<T> { list?: T[] | null; total?: number }
interface FnosLibrary { guid: string; name: string; path: string }

/** Some timestamps are in seconds, some in milliseconds. */
const toMillis = (time: number): number => (time < 1e11 ? time * 1000 : time)

export function toTrack(t: FnosTrack): Track {
  const format = t.audioSpec?.format?.toLowerCase()
  const codec = t.audioSpec?.codec?.toLowerCase()
  return {
    id: t.guid,
    title: t.title ?? '',
    artists: (t.artists ?? []).map((artist) => artist.name ?? '').filter(Boolean),
    album: t.album?.name || undefined,
    albumId: t.album?.guid || undefined,
    disc: t.discNo ?? undefined,
    track: t.trackNo ?? undefined,
    year: t.year || undefined,
    duration: t.duration ?? 0,
    cover: t.coverId || t.album?.coverId || undefined,
    format: format === 'cue' ? codec : format,
    codec,
    bitrate: t.audioSpec?.bitrate || undefined,
    favorite: t.isFavorite || undefined,
    addedAt: t.createdAt ? toMillis(t.createdAt) : undefined,
    isCue: t.isCue || undefined,
    unavailable: t.accessStatus ? true : undefined,
  }
}

const toPlaylist = (p: FnosPlaylist): Playlist => ({ id: p.guid, name: p.name, count: p.trackCount, cover: p.coverId || undefined })

/** A folder's path, whichever way it was written, so that `/a/Books` doesn't take in `/a/Books 2`. */
const asFolder = (path: string): string => `${path.replace(/\/+$/, '')}/`

// ---- The source ----

const CONFLICTS: Record<number, string> = { 160001: '已有同名歌单', 160002: '歌单数量已达上限' }

async function call<T>(
  serverUrl: string, token: string | null, method: 'GET' | 'POST', endpoint: string,
  { query = {}, body }: { query?: Record<string, string>; body?: unknown } = {},
): Promise<T> {
  const url = new URL(`music/api/v1${endpoint}`, serverUrl)
  const text = body === undefined ? '' : JSON.stringify(body)
  const search = Object.entries(query).map(([key, value]) => `${key}=${encodeURIComponent(value)}`).join('&')
  const headers: Record<string, string> = { Accept: 'application/json', authx: authx(method, url.pathname, query, text) }
  if (token !== null) headers.Cookie = tokenCookie(token)
  if (text) headers['Content-Type'] = 'application/json'
  const response = await fetchText(search ? `${url}?${search}` : url.href, { method, headers, body: text || undefined })
  // Signing in, this turns down the name and password rather than a login.
  const refused = token === null ? new GatewayError('credentials', '用户名或密码错误') : new GatewayError('expired', '飞牛音乐登录已过期')
  if (response.status === 401) throw refused
  if (response.status < 200 || response.status > 299) throw new GatewayError('upstream', `服务器返回错误 ${response.status}`)
  let reply: { code?: number; data?: T }
  try {
    reply = JSON.parse(response.text)
  } catch {
    throw new GatewayError('upstream', '这个地址上没有找到飞牛音乐')
  }
  if (reply.code === UNAUTHORIZED) throw refused
  if (reply.code !== 0) {
    const conflict = CONFLICTS[reply.code ?? 0]
    throw conflict ? new GatewayError('conflict', conflict) : new GatewayError('upstream', `飞牛音乐返回错误 ${reply.code}`)
  }
  return reply.data as T
}

const tokenCookie = (token: string): string => `music-token=${encodeURIComponent(token)}`

export async function signInToFnos(server: string, username: string, password: string, deviceId: string): Promise<Session> {
  const serverUrl = normalizeFnosAddress(server)
  const reply = await call<{ userToken?: string; user?: { guid?: string; name?: string } }>(
    serverUrl, null, 'POST', '/user/password-login', { body: { username, password: passwordDigest(password), deviceId } },
  )
  if (!reply?.userToken || !reply.user?.guid) throw new GatewayError('upstream', '服务器没有返回登录信息')
  return { kind: 'fnos', serverUrl, userId: reply.user.guid, username: reply.user.name || username, token: reply.userToken, deviceId }
}

export class FnosSource implements Source {
  constructor(private readonly session: Session, private readonly isPinned = false) {}

  private get<T>(endpoint: string, query: Record<string, string> = {}): Promise<T> {
    return call<T>(this.session.serverUrl, this.session.token, 'GET', endpoint, { query })
  }

  private post<T>(endpoint: string, body?: unknown): Promise<T> {
    return call<T>(this.session.serverUrl, this.session.token, 'POST', endpoint, { body })
  }

  /** Audio, playlists and covers take the cookie alone. */
  private media(endpoint: string, query: Record<string, string> = {}): UpstreamRequest {
    const url = new URL(`music/api/v1${endpoint}`, this.session.serverUrl)
    for (const [key, value] of Object.entries(query)) url.searchParams.set(key, value)
    return { url: url.href, credentials: { Cookie: tokenCookie(this.session.token) }, isPinned: this.isPinned }
  }

  /** Every page of a list. The server may cap `size`, so the later pages go by what the first one held. */
  private async all<T extends { guid: string }>(endpoint: string, query: Record<string, string> = {}): Promise<T[]> {
    const page = (number: number, size: number) =>
      this.get<FnosPage<T>>(endpoint, { ...query, page: String(number), size: String(size) })
    const first = await page(1, PAGE_SIZE)
    const items = first.list ?? []
    const total = first.total ?? items.length
    if (items.length === 0 || items.length >= total) return items
    const size = items.length
    const rest = await mapLimited(
      Array.from({ length: Math.ceil(total / size) - 1 }, (_, i) => i + 2), 4,
      async (number) => (await page(number, size)).list ?? [],
    )
    // The library can change between pages and show a song on two of them.
    return distinctBy([...items, ...rest.flat()], (item) => item.guid)
  }

  async check(): Promise<void> {
    await this.get('/user/me')
  }

  async signOut(): Promise<void> {
    await this.post('/user/logout')
  }

  // ---- Library ----

  async library(): Promise<LibraryContent> {
    const [tracks, libraries, playlists, history, config] = await Promise.all([
      this.all<FnosTrack>('/track/list', { sort: 'title,asc' }),
      this.get<FnosPage<FnosLibrary>>('/shared-library/list'),
      orNull('playlists', this.all<FnosPlaylist>('/playlist/list')),
      orNull('play history', this.get<FnosPage<FnosTrack>>('/play-history/list', { page: '1', size: '100' })),
      orNull('config', this.get<{ capabilities?: { folderView?: boolean } }>('/sys/config')),
    ])
    const bookRoots = (libraries.list ?? []).filter((l) => AUDIOBOOK_LIBRARY.test(l.name)).map((l) => asFolder(l.path))
    const isChapter = (t: FnosTrack) => bookRoots.some((root) => t.audioSpec?.path?.startsWith(root))
    const playable = tracks.filter((t) => !t.accessStatus)
    return {
      songs: playable.filter((t) => !isChapter(t)).map(toTrack).sort(byTitle),
      chapters: playable.filter(isChapter).map(toTrack),
      playlists: playlists?.map(toPlaylist) ?? null,
      recentlyPlayed: history && [...new Set((history.list ?? []).map((t) => t.guid))],
      capabilities: {
        folders: config?.capabilities?.folderView === true, orderedPlaylists: false, progressReports: false, playlistNameLimit: 32,
      },
    }
  }

  async favorites(): Promise<Track[]> {
    const tracks = await this.all<FnosTrack>('/favorite-track/list')
    return tracks.map((t) => ({ ...toTrack(t), favorite: true }))
  }

  async setFavorite(id: string, favorite: boolean): Promise<void> {
    await this.post(`/favorite-track/${favorite ? 'create' : 'delete'}`, { trackGUID: id })
  }

  async search(term: string): Promise<Track[]> {
    const found = await this.get<FnosPage<FnosTrack>>('/search/track', { q: term, page: '1', size: '50' })
    return (found.list ?? []).filter((t) => !t.accessStatus).map(toTrack)
  }

  async folder(parent: string | null): Promise<FolderContent> {
    if (parent === null) {
      const libraries = await this.get<FnosPage<FnosLibrary>>('/shared-library/list')
      return { folders: (libraries.list ?? []).map((l) => ({ id: l.path, name: l.name })), tracks: [] }
    }
    const reply = await this.get<{
      folder?: { folders?: { name: string; path: string; itemCount?: number; isAdminDeleted?: boolean }[]; tracks?: (FnosTrack & { isAdminDeleted?: boolean })[] }
    }>('/folder-view/list', { parentPath: parent, sort: 'title,asc' })
    return {
      folders: (reply.folder?.folders ?? []).filter((f) => !f.isAdminDeleted).map((f) => ({ id: f.path, name: f.name, count: f.itemCount })),
      tracks: (reply.folder?.tracks ?? []).filter((t) => !t.isAdminDeleted && !t.accessStatus).map(toTrack),
    }
  }

  /** fnOS keeps no positions: the browser's own are all there is. */
  async progress(): Promise<Record<string, Progress>> {
    return {}
  }

  async lyrics(id: string, isCue: boolean): Promise<Lyrics | null> {
    const reply = await this.get<{ list?: { guid: string; content?: string; offset?: number }[]; preferred?: string }>(
      '/lyric/list', { trackGUID: id },
    )
    const written = (reply.list ?? []).filter((l) => l.content?.trim())
    const chosen = written.find((l) => l.guid === reply.preferred) ?? written[0]
    if (chosen) return { text: chosen.content!, offset: chosen.offset ?? 0 }
    if (isCue) return null
    const text = await readEmbeddedLyrics(this.original(id)[0]!)
    return text === null ? null : { text, offset: 0 }
  }

  // ---- Playlists ----

  async playlistTracks(id: string): Promise<Track[]> {
    return (await this.all<FnosTrack>('/track/playlist-detail/list', { playlistGUID: id })).map(toTrack)
  }

  async createPlaylist(name: string): Promise<Playlist> {
    const created = await this.post<FnosPlaylist | null>('/playlist/create', { name })
    if (created?.guid) return toPlaylist({ ...created, name })
    const found = (await this.all<FnosPlaylist>('/playlist/list')).find((p) => p.name === name)
    if (!found) throw new GatewayError('upstream', '服务器没有返回新歌单编号')
    return toPlaylist(found)
  }

  async renamePlaylist(id: string, name: string): Promise<void> {
    // An edit replaces the cover too: leaving it out would take it off.
    const current = await this.get<FnosPlaylist>('/playlist/detail', { guid: id })
    await this.post('/playlist/edit', { guid: id, name, ...(current.coverId ? { coverId: current.coverId } : {}) })
  }

  async deletePlaylist(id: string): Promise<void> {
    await this.post('/playlist/delete', { guid: id })
  }

  async addToPlaylist(id: string, trackIds: string[]): Promise<void> {
    await this.post('/playlist/add-track', { guid: id, trackGUIDs: trackIds })
  }

  /** There is no way to order a playlist, so this comes down to what was added and what was taken out. */
  async replacePlaylist(id: string, expected: string[], next: string[]): Promise<void> {
    const present = new Set((await this.playlistTracks(id)).map((track) => track.id))
    if (present.size !== expected.length || !expected.every((track) => present.has(track))) {
      throw new GatewayError('conflict', '歌单已在其他设备修改，请重新打开后再编辑')
    }
    const wanted = new Set(next)
    const removed = expected.filter((track) => !wanted.has(track))
    const added = [...wanted].filter((track) => !present.has(track))
    if (removed.length) await this.post('/playlist/remove-track', { guid: id, trackGUIDs: removed })
    if (added.length) await this.addToPlaylist(id, added)
  }

  // ---- Media ----

  cover(id: string, size: number): UpstreamRequest {
    return this.media('/static/cover', { coverId: id, size: String(size) })
  }

  original(id: string): UpstreamRequest[] {
    return [this.media('/track/stream', { guid: id })]
  }

  async startTranscode(id: string, { codec, bitrate }: TranscodeOptions): Promise<UpstreamRequest> {
    const deadline = Date.now() + TRANSCODE_START
    while (Date.now() < deadline) {
      const job = await this.post<{ status?: string; errno?: number }>('/track/transcode', { guid: id, output: { codec, bitrate, channel: 2 } })
      if (job.status === 'ready' || job.status === 'success') return this.transcodeFile(id, 'preset.m3u8')
      if (job.status === 'failed' || job.errno) break
      await new Promise((resolve) => setTimeout(resolve, 1_000))
    }
    throw new GatewayError('upstream', '飞牛音乐无法转码这首歌')
  }

  transcodeFile(id: string, path: string): UpstreamRequest {
    return this.media(`/track/hls/${id}/${path}`)
  }

  async keepTranscode(id: string): Promise<boolean> {
    const job = await this.post<{ status?: string } | null>('/track/transcode/heartbeat', { guid: id, timestamp: Math.floor(Date.now() / 1000) })
    return job?.status !== 'failed'
  }

  async stopTranscode(id: string): Promise<void> {
    await this.post('/track/transcode/quit', { guid: id })
  }

  /** fnOS only counts that a song was played, not how far. */
  async report({ event, trackId }: PlaybackEvent): Promise<void> {
    if (event !== 'start') return
    await this.post('/event/report', { events: [{ eventType: 'track_play', occurredAt: Date.now(), payload: { trackGUID: trackId } }] })
  }
}
