// Emby's REST API: the same endpoints, parameters and fallbacks as the Android client's EmbyClient,
// so the server sees the same requests from both.
import type { FolderContent, LibraryContent, Lyrics, PlaybackEvent, Playlist, Progress, Track } from '../shared/types'
import { GatewayError } from './errors'
import { readEmbeddedLyrics } from './lyricsTags'
import { byName, byTitle, distinctBy } from './order'
import type { Session, Source, TranscodeOptions } from './source'
import { fetchText, isExpired, mapLimited, orNull, type UpstreamRequest } from './upstream'

const ITEM_FIELDS = 'Album,AlbumId,AlbumArtist,AlbumPrimaryImageTag,Artists,Bitrate,Container,DateCreated,ImageTags,IndexNumber,'
  + 'MediaType,ParentId,ParentIndexNumber,PrimaryImageItemId,ProductionYear,RunTimeTicks,SortName,UserData'
const PAGE_SIZE = 200
const ID_CHUNK = 80
const TICKS_PER_MS = 10_000

type Query = Record<string, string>

interface EmbyItem {
  Id: string
  Name?: string
  Type?: string
  MediaType?: string
  IsFolder?: boolean
  Album?: string
  AlbumId?: string
  AlbumArtist?: string
  AlbumPrimaryImageTag?: string
  /** Normally a list, but some servers and plugins send a single string. */
  Artists?: string[] | string
  Container?: string
  Bitrate?: number
  MediaSources?: { Container?: string; Bitrate?: number; MediaStreams?: { Type?: string; Codec?: string; BitRate?: number }[] }[]
  RunTimeTicks?: number
  IndexNumber?: number
  ParentIndexNumber?: number
  PrimaryImageItemId?: string
  ProductionYear?: number
  ImageTags?: Record<string, string>
  DateCreated?: string
  UserData?: { IsFavorite?: boolean; PlaybackPositionTicks?: number; Played?: boolean; LastPlayedDate?: string }
  ChildCount?: number
  PlaylistItemId?: string
}

interface EmbyList { Items?: EmbyItem[]; TotalRecordCount?: number }
interface EmbyView { Id: string; Name?: string; CollectionType?: string }

const isAudio = (item: EmbyItem): boolean => item.Type === 'Audio' || item.Type === 'AudioBook' || item.MediaType === 'Audio'
const isMusic = (item: EmbyItem): boolean => isAudio(item) && item.Type !== 'AudioBook'

const NOT_AUDIO = new Set(['musicvideos', 'movies', 'tvshows', 'homevideos', 'photos', 'livetv', 'playlists', 'boxsets', 'trailers', 'games'])

function isBookView({ CollectionType, Name = '' }: EmbyView): boolean {
  const type = CollectionType?.trim().toLowerCase() ?? ''
  if (type === 'books' || type === 'audiobooks') return true
  return !NOT_AUDIO.has(type) && /audiobook|audio book|有声书|听书/i.test(Name)
}

function isMusicView(view: EmbyView): boolean {
  const type = view.CollectionType?.trim().toLowerCase() ?? ''
  if (isBookView(view)) return false
  return type === 'music' || (!NOT_AUDIO.has(type) && /music|音乐/i.test(view.Name ?? ''))
}

/** Emby writes seven fractional digits and sometimes leaves out the zone, which is UTC. */
function toMillis(date: string | undefined): number {
  if (!date) return 0
  const time = Date.parse(/(Z|[+-]\d\d:\d\d)$/.test(date) ? date : `${date}Z`)
  return Number.isNaN(time) ? 0 : time
}

function coverOf(item: EmbyItem): string | undefined {
  if (item.ImageTags?.Primary) return `${item.Id}:${item.ImageTags.Primary}`
  if (item.PrimaryImageItemId) {
    return `${item.PrimaryImageItemId}:${item.PrimaryImageItemId === item.AlbumId ? item.AlbumPrimaryImageTag ?? '' : ''}`
  }
  return item.AlbumId && item.AlbumPrimaryImageTag ? `${item.AlbumId}:${item.AlbumPrimaryImageTag}` : undefined
}

function toProgress(item: EmbyItem): Progress | undefined {
  const position = Math.floor((item.UserData?.PlaybackPositionTicks ?? 0) / TICKS_PER_MS)
  const finished = item.UserData?.Played === true
  if (!finished && position <= 1_000) return undefined
  const duration = Math.floor((item.RunTimeTicks ?? 0) / TICKS_PER_MS)
  return { position: finished && duration > 0 ? duration : position, duration, updatedAt: toMillis(item.UserData?.LastPlayedDate), finished }
}

function toTrack(item: EmbyItem): Track {
  const source = item.MediaSources?.[0]
  const stream = source?.MediaStreams?.find((s) => s.Type === 'Audio') ?? source?.MediaStreams?.find((s) => s.Codec)
  const artists = typeof item.Artists === 'string' ? [item.Artists] : item.Artists ?? []
  return {
    id: item.Id,
    title: item.Name ?? '',
    artists: artists.filter((name) => name.trim()),
    albumArtist: item.AlbumArtist || undefined,
    album: item.Album || undefined,
    albumId: item.AlbumId || undefined,
    disc: item.ParentIndexNumber,
    track: item.IndexNumber,
    year: item.ProductionYear,
    duration: Math.floor((item.RunTimeTicks ?? 0) / TICKS_PER_MS),
    cover: coverOf(item),
    format: (item.Container || source?.Container || stream?.Codec)?.split(',')[0]?.trim().toLowerCase(),
    codec: stream?.Codec?.toLowerCase(),
    bitrate: item.Bitrate || source?.Bitrate || stream?.BitRate || undefined,
    favorite: item.UserData?.IsFavorite || undefined,
    addedAt: toMillis(item.DateCreated) || undefined,
    progress: toProgress(item),
    entryId: item.PlaylistItemId,
  }
}

/** Defaults to HTTPS like the other clients; http:// must be typed out. */
export function normalizeEmbyAddress(raw: string): string {
  const text = raw.trim()
  const full = text.includes('://') ? text : `https://${text}`
  const url = URL.canParse(full) ? new URL(full) : null
  if (!url || !/^https?:$/.test(url.protocol) || !url.hostname || url.username || /[?#]/.test(full)) {
    throw new GatewayError('invalid', '服务器地址无效')
  }
  return url.href.endsWith('/') ? url.href : `${url.href}/`
}

function authorization(deviceId: string, token: string | null): string {
  const parts = ['MediaBrowser Client="PrivSong"', 'Device="Web"', `DeviceId="${deviceId}"`, `Version="${__APP_VERSION__}"`]
  if (token) parts.push(`Token="${token}"`)
  return parts.join(', ')
}

async function send(url: URL, method: string, auth: string, body?: unknown): Promise<string> {
  const headers: Record<string, string> = { Accept: 'application/json', 'X-Emby-Authorization': auth }
  if (body !== undefined) headers['Content-Type'] = 'application/json'
  const { status, text } = await fetchText(url.href, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) })
  if (status === 401) throw new GatewayError('expired', 'Emby 登录已过期')
  if (status < 200 || status > 299) throw new GatewayError('upstream', `服务器返回错误 ${status}`)
  return text
}

function parse<T>(text: string): T {
  try {
    return JSON.parse(text) as T
  } catch {
    throw new GatewayError('upstream', '无法解析服务器响应')
  }
}

export async function signInToEmby(server: string, username: string, password: string, deviceId: string): Promise<Session> {
  const serverUrl = normalizeEmbyAddress(server)
  let text: string
  try {
    text = await send(new URL('Users/AuthenticateByName', serverUrl), 'POST', authorization(deviceId, null), { Username: username, Pw: password })
  } catch (error) {
    // Here a 401 turns down the name and password, not a login.
    throw isExpired(error) ? new GatewayError('credentials', '用户名或密码错误') : error
  }
  const reply = parse<{ User?: { Id?: string; Name?: string }; AccessToken?: string }>(text)
  if (!reply.AccessToken || !reply.User?.Id) throw new GatewayError('upstream', '服务器没有返回登录信息')
  return { kind: 'emby', serverUrl, userId: reply.User.Id, username: reply.User.Name || username, token: reply.AccessToken, deviceId }
}

export class EmbySource implements Source {
  private readonly auth: string
  private readonly user: string

  constructor(private readonly session: Session, private readonly isPinned = false) {
    this.auth = authorization(session.deviceId, session.token)
    this.user = `Users/${session.userId}`
  }

  private url(path: string, query: Query = {}): URL {
    const url = new URL(path, this.session.serverUrl)
    for (const [key, value] of Object.entries(query)) url.searchParams.set(key, value)
    return url
  }

  private send(method: string, path: string, query?: Query, body?: unknown): Promise<string> {
    return send(this.url(path, query), method, this.auth, body)
  }

  private async list(path: string, query: Query): Promise<EmbyList> {
    return parse<EmbyList>(await this.send('GET', path, query))
  }

  /** Every page of a listing; once the total is known the rest is fetched four pages at a time. */
  private async all(path: string, query: Query): Promise<EmbyItem[]> {
    const page = (start: number) => this.list(path, { ...query, StartIndex: String(start), Limit: String(PAGE_SIZE) })
    const first = await page(0)
    const items = first.Items ?? []
    if (items.length < PAGE_SIZE) return items
    if (first.TotalRecordCount === undefined) {
      for (;;) {
        const next = (await page(items.length)).Items ?? []
        items.push(...next)
        if (next.length < PAGE_SIZE) return items
      }
    }
    const starts = Array.from({ length: Math.ceil(first.TotalRecordCount / PAGE_SIZE) - 1 }, (_, i) => (i + 1) * PAGE_SIZE)
    const rest = await mapLimited(starts, 4, async (start) => (await page(start)).Items ?? [])
    return [...items, ...rest.flat()]
  }

  private songs(parent: string | null, query: Query): Promise<EmbyItem[]> {
    return this.all(`${this.user}/Items`, {
      ...query, Recursive: 'true', Fields: ITEM_FIELDS, SortBy: 'SortName', SortOrder: 'Ascending', ...(parent ? { ParentId: parent } : {}),
    })
  }

  private async views(): Promise<EmbyView[]> {
    const reply = parse<{ Items?: EmbyView[] }>(await this.send('GET', `${this.user}/Views`, { IncludeExternalContent: 'false' }))
    return reply.Items ?? []
  }

  /** Audio in each library, by item type first, then by media type. */
  private async audioIn(views: EmbyView[], types: string): Promise<EmbyItem[]> {
    const found: EmbyItem[] = []
    for (const view of views) {
      const byType = await this.songs(view.Id, { IncludeItemTypes: types })
      found.push(...(byType.length ? byType : await this.songs(view.Id, { MediaTypes: 'Audio' })))
    }
    return distinctBy(found, (item) => item.Id)
  }

  async check(): Promise<void> {
    await this.send('GET', this.user)
  }

  async signOut(): Promise<void> {
    await this.send('POST', 'Sessions/Logout')
  }

  // ---- Library ----

  async library(): Promise<LibraryContent> {
    const views = await this.views()
    const music = views.filter(isMusicView)
    const books = views.filter(isBookView)
    let songs: Promise<EmbyItem[]>
    if (music.length || books.length) songs = this.audioIn(music, 'Audio')
    else {
      // No library says music: look for audio anywhere the account can see.
      songs = this.songs(null, { IncludeItemTypes: 'Audio' })
        .then((found) => (found.length ? found : this.songs(null, { MediaTypes: 'Audio' })))
        .then((found) => {
          if (!found.some(isMusic)) throw new GatewayError('upstream', '没有找到音乐或有声书资料库')
          return found
        })
    }
    const [audio, chapters, playlists] = await Promise.all([
      songs,
      orNull('audiobooks', this.audioIn(books, 'Audio,AudioBook')),
      orNull('playlists', this.playlists()),
    ])
    const played = audio.filter((item) => item.UserData?.LastPlayedDate)
      .sort((a, b) => toMillis(b.UserData!.LastPlayedDate) - toMillis(a.UserData!.LastPlayedDate))
    return {
      songs: audio.filter(isMusic).map(toTrack).sort(byTitle),
      chapters: chapters?.map(toTrack) ?? null,
      playlists,
      recentlyPlayed: played.slice(0, 100).map((item) => item.Id),
      capabilities: { folders: true, orderedPlaylists: true, progressReports: true, playlistNameLimit: 120 },
    }
  }

  async favorites(): Promise<Track[]> {
    const views = (await this.views()).filter(isMusicView)
    const found: EmbyItem[] = []
    for (const parent of views.length ? views.map((v) => v.Id) : [null]) {
      found.push(...await this.songs(parent, { IncludeItemTypes: 'Audio', Filters: 'IsFavorite' }))
    }
    return distinctBy(found.filter(isMusic), (item) => item.Id).map(toTrack)
  }

  async setFavorite(id: string, favorite: boolean): Promise<void> {
    await this.send(favorite ? 'POST' : 'DELETE', `${this.user}/FavoriteItems/${id}`)
  }

  async search(term: string): Promise<Track[]> {
    const views = (await this.views()).filter(isMusicView)
    const found = await mapLimited(views, 4, (view) => this.list(`${this.user}/Items`, {
      IncludeItemTypes: 'Audio', Recursive: 'true', Fields: ITEM_FIELDS, SortBy: 'SortName', SortOrder: 'Ascending',
      StartIndex: '0', Limit: '50', ParentId: view.Id, SearchTerm: term,
    }))
    return distinctBy(found.flatMap((page) => page.Items ?? []).filter(isMusic), (item) => item.Id).slice(0, 50).map(toTrack)
  }

  async folder(parent: string | null): Promise<FolderContent> {
    if (parent === null) {
      const views = (await this.views()).filter((view) => isMusicView(view) || isBookView(view))
      return { folders: views.map((view) => ({ id: view.Id, name: view.Name ?? '' })), tracks: [] }
    }
    const items = await this.all(`${this.user}/Items`, { ParentId: parent, Recursive: 'false', SortBy: 'IsFolder,SortName', Fields: ITEM_FIELDS })
    return {
      folders: items.filter((item) => item.IsFolder).map((item) => ({ id: item.Id, name: item.Name ?? '' })),
      tracks: items.filter((item) => !item.IsFolder && isAudio(item)).map(toTrack),
    }
  }

  async progress(ids: string[]): Promise<Record<string, Progress>> {
    const chunks = Array.from({ length: Math.ceil(ids.length / ID_CHUNK) }, (_, i) => ids.slice(i * ID_CHUNK, (i + 1) * ID_CHUNK))
    const pages = await mapLimited(chunks, 4, (chunk) =>
      this.list(`${this.user}/Items`, { Ids: chunk.join(','), Fields: 'UserData,RunTimeTicks', Limit: String(chunk.length) }))
    return Object.fromEntries(pages.flatMap((page) => page.Items ?? []).flatMap((item) => {
      const progress = toProgress(item)
      return progress ? [[item.Id, progress]] : []
    }))
  }

  async lyrics(id: string): Promise<Lyrics | null> {
    const text = await readEmbeddedLyrics(this.original(id)[0]!)
    return text === null ? null : { text, offset: 0 }
  }

  // ---- Playlists ----

  private async playlists(): Promise<Playlist[]> {
    const items = await this.all(`${this.user}/Items`, {
      Recursive: 'true', IncludeItemTypes: 'Playlist', Fields: 'ChildCount,DateCreated,ImageTags', SortBy: 'SortName', SortOrder: 'Ascending',
    })
    return items.map((item) => ({ id: item.Id, name: item.Name ?? '', count: item.ChildCount, cover: coverOf(item) })).sort(byName)
  }

  private entries(id: string): Promise<EmbyItem[]> {
    return this.all(`Playlists/${id}/Items`, { UserId: this.session.userId, Fields: `${ITEM_FIELDS},PlaylistItemId` })
  }

  async playlistTracks(id: string): Promise<Track[]> {
    return (await this.entries(id)).filter(isAudio).map(toTrack)
  }

  async createPlaylist(name: string): Promise<Playlist> {
    const reply = parse<{ Id?: string; PlaylistId?: string }>(
      await this.send('POST', 'Playlists', { UserId: this.session.userId, Name: name, MediaType: 'Audio' }),
    )
    const id = reply.Id || reply.PlaylistId
    if (!id) throw new GatewayError('upstream', '服务器没有返回新歌单编号')
    return { id, name, count: 0 }
  }

  async renamePlaylist(id: string, name: string): Promise<void> {
    // An update replaces the item, so it goes back whole. Emby answers 204 even when it ignored it.
    const read = async () => parse<{ Name?: string }>(await this.send('GET', `${this.user}/Items/${id}`))
    await this.send('POST', `Items/${id}`, {}, { ...await read(), Name: name, SortName: name })
    if ((await read()).Name !== name) throw new GatewayError('upstream', '服务器未保存歌单名称')
  }

  async deletePlaylist(id: string): Promise<void> {
    await this.send('POST', 'Items/Delete', { Ids: id })
    if ((await this.playlists()).some((p) => p.id === id)) throw new GatewayError('upstream', '服务器未删除此歌单，请检查 Emby 权限')
  }

  async addToPlaylist(id: string, trackIds: string[]): Promise<void> {
    await this.changeEntries(id, trackIds, 'POST')
  }

  async replacePlaylist(id: string, expected: string[], next: string[]): Promise<void> {
    const original = await this.entries(id)
    if (original.some((item) => !isAudio(item))) throw new GatewayError('conflict', '此歌单含有非音频条目，无法在这里编辑曲目')
    const same = (items: EmbyItem[], ids: string[]) => items.length === ids.length && items.every((item, i) => item.Id === ids[i])
    if (!same(original, expected)) throw new GatewayError('conflict', '歌单已在其他设备修改，请重新打开后再编辑')
    if (same(original, next)) return
    // Emby can't reorder reliably: unless songs were only added, the list is taken down and put up again.
    const appendOnly = same(original, next.slice(0, original.length))
    try {
      if (!appendOnly) await this.changeEntries(id, entryIds(original), 'DELETE')
      await this.addToPlaylist(id, appendOnly ? next.slice(original.length) : next)
      if (!same(await this.entries(id), next)) throw new GatewayError('upstream', '服务器返回的曲目顺序不符')
    } catch {
      const restored = await this.restore(id, expected, same).catch(() => false)
      throw new GatewayError('upstream', restored ? '歌单保存失败，原曲目已恢复' : '歌单保存中断，请重新打开并核对服务器上的曲目')
    }
  }

  private async restore(id: string, ids: string[], same: (items: EmbyItem[], ids: string[]) => boolean): Promise<boolean> {
    const current = await this.entries(id)
    if (same(current, ids)) return true
    await this.changeEntries(id, entryIds(current), 'DELETE')
    await this.addToPlaylist(id, ids)
    return same(await this.entries(id), ids)
  }

  private async changeEntries(id: string, ids: string[], method: 'POST' | 'DELETE'): Promise<void> {
    for (let at = 0; at < ids.length; at += ID_CHUNK) {
      const chunk = ids.slice(at, at + ID_CHUNK).join(',')
      await this.send(method, `Playlists/${id}/Items`, { UserId: this.session.userId, [method === 'POST' ? 'Ids' : 'EntryIds']: chunk })
    }
  }

  // ---- Media ----

  /** The login goes in a header, not the address, which would end up in logs and playlists. */
  private media(path: string, query: Query = {}): UpstreamRequest {
    return {
      url: this.url(path, query).href, credentials: { 'X-Emby-Authorization': this.auth, 'X-Emby-Token': this.session.token }, isPinned: this.isPinned,
    }
  }

  cover(id: string, size: number): UpstreamRequest {
    const [item = '', tag] = id.split(':')
    if (!/^[\w-]+$/.test(item)) throw new GatewayError('invalid', '封面编号无效')
    return this.media(`Items/${item}/Images/Primary`, { maxHeight: String(size), maxWidth: String(size), quality: '90', ...(tag ? { Tag: tag } : {}) })
  }

  original(id: string): UpstreamRequest[] {
    return [this.media(`Audio/${id}/stream`, { Static: 'true' }), this.media(`Items/${id}/Download`)]
  }

  async startTranscode(id: string, { bitrate, playId }: TranscodeOptions): Promise<UpstreamRequest> {
    const bits = String(bitrate * 1000)
    // Emby starts on the first segment and makes AAC, which every browser's HLS takes.
    return this.media(`Audio/${id}/universal`, {
      UserId: this.session.userId, DeviceId: this.session.deviceId, PlaySessionId: playId, Static: 'false', Container: 'ts',
      TranscodingContainer: 'ts', TranscodingProtocol: 'hls', AudioCodec: 'aac', AudioBitRate: bits, MaxAudioBitrate: bits,
      MaxStreamingBitrate: bits, EnableAutoStreamCopy: 'false', EnableDirectPlay: 'false', EnableDirectStream: 'false',
    })
  }

  transcodeFile(id: string, path: string, query: URLSearchParams): UpstreamRequest {
    return this.media(`Audio/${id}/${path}`, Object.fromEntries(query))
  }

  /** Emby goes by the progress reports. */
  async keepTranscode(): Promise<boolean> {
    return true
  }

  async stopTranscode(_id: string, playId: string): Promise<void> {
    await this.send('DELETE', 'Videos/ActiveEncodings', { DeviceId: this.session.deviceId, PlaySessionId: playId })
  }

  async report({ event, trackId, playId, transcoding, position, paused }: PlaybackEvent): Promise<void> {
    const path = { start: 'Sessions/Playing', progress: 'Sessions/Playing/Progress', stop: 'Sessions/Playing/Stopped' }[event]
    await this.send('POST', path, {}, {
      ItemId: trackId, PlaySessionId: playId, PlayMethod: transcoding ? 'Transcode' : 'DirectStream',
      PositionTicks: Math.round(position) * TICKS_PER_MS, IsPaused: paused, IsMuted: false, VolumeLevel: 100,
      ...(event === 'start' ? { CanSeek: true, QueueableMediaTypes: ['Audio'] } : {}),
    })
  }
}

function entryIds(items: EmbyItem[]): string[] {
  return items.map((item) => {
    if (!item.PlaylistItemId) throw new GatewayError('upstream', '此服务器未返回歌单条目编号')
    return item.PlaylistItemId
  })
}
