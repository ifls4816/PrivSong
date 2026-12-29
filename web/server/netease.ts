// NetEase Cloud Music (网易云音乐), which publishes no API. Which requests, with which encryption and
// parameters, follows NeteaseCloudMusicApi 4.34.1 and is the same as in the Windows client's netease/client.rs.
import { randomBytes, randomInt } from 'node:crypto'
import type { Lyrics, NeteaseProfile, NeteaseQrCode, NeteaseSignIn, NeteaseSource, NeteaseStream, Track } from '../shared/types'
import { GatewayError } from './errors'
import { eapi, weapi } from './neteaseCrypto'
import { distinctBy } from './order'
import { fetchText, mapLimited, type UpstreamRequest } from './upstream'

const WEB = 'https://music.163.com'
const DESKTOP = 'https://interfacepc.music.163.com'
/** Where the songs and pictures are. */
const MEDIA_HOST = /(?:^|\.)(?:126\.net|127\.net|music\.163\.com)$/
/** Begins the id of every NetEase song and picture. No server's id has a colon. */
const PREFIX = 'netease:'

const WEB_AGENT = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0'
const DESKTOP_AGENT = 'NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)'
const CLIENT = { osver: 'Microsoft-Windows-10-Professional-build-19045-64bit', os: 'pc', channel: 'netease', appver: '3.1.17.204416' }

/** The official 私人雷达 playlist, which NetEase fills for each account. */
const RADAR = 3_136_952_023
/** What marks an account's own 我喜欢的音乐 among its playlists. */
const LIKED_PLAYLIST = 5
/** Songs of 我喜欢的 asked for in full; the rest are looked up by id, this many at a time. */
const FULL_SONGS = 1000
const LOOKUP = 500
/** NetEase lets an account play a song or not by the list it was found in, its "scene". */
const SCENE: Record<NeteaseSource, number> = { daily: 35, radar: 37, likes: 43 }
/** 极高, the best there is without VIP. */
const BEST_BITRATE = 320_000
/** A stream this much shorter than its song is only a clip of it. */
const CLIP_MARGIN = 5_000

/** What tells one installation of NetEase's own client from another. Made once per browser and kept. */
interface Device { deviceId: string; nuid: string; nnid: string; wnmcid: string; nmtid: string }

/** What the sealed cookie for NetEase holds. */
export interface NeteaseSession {
  device: Device
  /** The login, by cookie name; empty when signed out. */
  cookies: Record<string, string>
  userId?: number
}

const hex = (bytes: number): string => randomBytes(bytes).toString('hex')

function newDevice(): Device {
  const now = Date.now()
  const nuid = hex(32)
  const letters = Array.from({ length: 6 }, () => String.fromCharCode(97 + randomInt(26))).join('')
  return { deviceId: hex(26).toUpperCase(), nuid, nnid: `${nuid},${now}`, wnmcid: `${letters}.${now}.01.0`, nmtid: `00O${hex(19)}` }
}

// ---- What NetEase sends ----

type Json = Record<string, unknown>

const isObject = (value: unknown): value is Json => value !== null && typeof value === 'object' && !Array.isArray(value)
const object = (value: unknown): Json => (isObject(value) ? value : {})
const list = (value: unknown): Json[] | null => (Array.isArray(value) ? value.map(object) : null)
const text = (value: unknown): string | undefined => (typeof value === 'string' ? value.trim() || undefined : undefined)
/** Some numbers come as strings. */
function number(value: unknown): number | undefined {
  const read = typeof value === 'number' || (typeof value === 'string' && value.trim()) ? Number(value) : NaN
  return Number.isFinite(read) ? Math.trunc(read) : undefined
}

/** A song under either the current field names or the older ones. */
export function toTrack(song: Json, source: NeteaseSource): Track | null {
  const id = number(song.id)
  if (!id || id < 0) return null
  const artists = (list(song.ar) ?? list(song.artists) ?? []).flatMap((artist) => text(artist.name) ?? [])
  const album = object(song.al ?? song.album)
  const cover = text(album.picUrl)
  const bitrates = [song.l, song.m, song.h].map((level) => number(object(level).br) ?? 0).filter((rate) => rate > 0)
  return {
    id: `${PREFIX}${id}`,
    title: text(song.name) ?? '未知歌曲',
    artists,
    albumArtist: artists[0],
    album: text(album.name),
    duration: Math.max(number(song.dt) ?? number(song.duration) ?? 0, 0),
    cover: cover && PREFIX + cover,
    ...(bitrates.length ? { format: 'mp3', bitrate: Math.min(Math.max(...bitrates), BEST_BITRATE) } : {}),
    netease: { source, vip: (number(song.fee) ?? number(object(song.privilege).fee)) === 1 },
  }
}

function toTracks(songs: unknown, source: NeteaseSource): Track[] | null {
  const read = list(songs)
  return read && distinctBy(read.flatMap((song) => toTrack(song, source) ?? []), (track) => track.id)
}

/** What NetEase allows for one stream request; null when it's nothing. */
export function toStream(entry: Json, duration: number, isMedia: (address: string) => boolean): NeteaseStream | null {
  const url = text(entry.url)
  if ((number(entry.code) ?? 200) !== 200 || !url || !isMedia(url)) return null
  const length = number(entry.time) ?? 0
  // Being there at all, even empty, is how this object says it's a clip.
  const trial = isObject(entry.freeTrialInfo) || (length > 0 && duration - length > CLIP_MARGIN)
  return { url, trial, duration: length > 0 ? length : undefined }
}

/** See docs/数据同步规范.md: a redirect with status 301 isn't one of these. */
export const isLoginOver = (status: number, code: number | undefined): boolean => status === 401 || code === 301 || code === 401

const signedOut = (): GatewayError => new GatewayError('netease_signed_out', '云音乐登录已失效，请重新扫码登录。')
const unreadable = (): GatewayError => new GatewayError('upstream', '云音乐返回了无法识别的数据。')

type Scheme = 'weapi' | 'eapi'
interface Reply { body: Json; code: number | undefined; cookies: Record<string, string> }

// ---- The client ----

/** NetEase for one browser. `testServer` stands in for all of NetEase's hosts. */
export class Netease {
  constructor(public session: NeteaseSession | null, private readonly testServer: string | null) {}

  get isSignedIn(): boolean {
    return !!this.session?.cookies.MUSIC_U
  }

  private get login(): Record<string, string> {
    if (!this.session?.cookies.MUSIC_U) throw signedOut()
    return this.session.cookies
  }

  private get device(): Device {
    return (this.session ??= { device: newDevice(), cookies: {} }).device
  }

  // ---- Signing in: the only requests that go without a login ----

  async startSignIn(): Promise<NeteaseQrCode> {
    const { body } = await this.call('eapi', '/api/login/qrcode/unikey', { type: 3 }, {})
    const key = text(body.unikey)
    if (!key) throw unreadable()
    return { key, url: `${WEB}/login?codekey=${encodeURIComponent(key)}` }
  }

  /** Asks what has become of a code. Once it's confirmed the session has the login. */
  async checkSignIn(key: string): Promise<NeteaseSignIn> {
    const { body, code, cookies } = await this.ask('eapi', '/api/login/qrcode/client/login', { key, type: 3 }, {})
    switch (code) {
      case 800: return { status: 'expired' }
      case 801: return { status: 'waiting' }
      case 802: return { status: 'scanned', nickname: text(body.nickname) }
      case 803: break
      default: throw new GatewayError('upstream', `云音乐返回错误 ${code ?? 0}。`)
    }
    if (!cookies.MUSIC_U) throw unreadable()
    this.session = { device: this.device, cookies }
    // Signed in even if this fails: the account can be asked for again.
    const profile = await this.account().catch(() => null)
    if (profile) this.session.userId = profile.userId
    return { status: 'signed_in', profile }
  }

  signOut(): void {
    this.session = { device: this.device, cookies: {} }
  }

  /** A reply without an account doesn't end the login: NetEase's risk control answers like that too. */
  async account(): Promise<NeteaseProfile> {
    const { body } = await this.call('weapi', '/api/nuser/account/get')
    const profile = object(body.profile)
    const userId = number(profile.userId) ?? number(object(body.account).id) ?? 0
    if (userId <= 0) throw new GatewayError('netease_account', '暂时无法读取云音乐账号信息，请稍后重试。')
    const avatar = text(profile.avatarUrl)
    return { userId, nickname: text(profile.nickname) ?? '云音乐用户', avatar: avatar && PREFIX + avatar }
  }

  private async userId(): Promise<number> {
    return this.session?.userId ?? (await this.account()).userId
  }

  // ---- Lists ----

  async songs(source: NeteaseSource): Promise<Track[]> {
    if (source === 'likes') return this.likedSongs()
    if (source === 'radar') return (await this.playlist(RADAR, 100, 'radar', { trialMode: SCENE.radar })).tracks
    const { body } = await this.call('eapi', '/api/v3/discovery/recommend/songs', { ispush: false })
    const tracks = toTracks(object(body.data).dailySongs, 'daily') ?? toTracks(body.recommend, 'daily')
    if (!tracks) throw unreadable()
    return tracks
  }

  /** The songs that came in full, and the ids of all of them. */
  private async playlist(id: number, count: number, source: NeteaseSource, scene: Json = {}): Promise<{ tracks: Track[]; ids: number[] | null }> {
    const { body } = await this.call('weapi', '/api/v6/playlist/detail', { id, n: count, s: 0, newStyle: true, ...scene })
    const playlist = object(body.playlist)
    const tracks = toTracks(playlist.tracks, source)
    if (!tracks) throw unreadable()
    return { tracks, ids: list(playlist.trackIds)?.flatMap((entry) => number(entry.id) ?? []) ?? null }
  }

  private async likedSongs(): Promise<Track[]> {
    // Always asked, never remembered: only this shows that the login still works.
    const { userId } = await this.account()
    const { body } = await this.call('weapi', '/api/user/playlist', { uid: userId, limit: 50, offset: 0, includeVideo: true })
    const playlists = list(body.playlist)
    if (!playlists) throw unreadable()
    const id = number(playlists.find((playlist) => number(playlist.specialType) === LIKED_PLAYLIST
      && (number(playlist.userId) ?? number(object(playlist.creator).userId)) === userId)?.id)
    if (!id) throw new GatewayError('netease_account', '未找到「我喜欢的」歌单，请重试或重新扫码登录。')
    const { tracks, ids } = await this.playlist(id, FULL_SONGS, 'likes')
    if (!ids) return tracks
    const known = new Map(tracks.map((track) => [track.id, track]))
    const missing = ids.filter((song) => !known.has(PREFIX + song))
    const lookups = Array.from({ length: Math.ceil(missing.length / LOOKUP) }, (_, i) => missing.slice(i * LOOKUP, (i + 1) * LOOKUP))
    for (const found of await mapLimited(lookups, 4, (songs) => this.details(songs))) for (const track of found) known.set(track.id, track)
    return distinctBy(ids.flatMap((song) => known.get(PREFIX + song) ?? []), (track) => track.id)
  }

  private async details(ids: number[]): Promise<Track[]> {
    const { body } = await this.call('weapi', '/api/v3/song/detail', { c: JSON.stringify(ids.map((id) => ({ id }))) })
    const tracks = toTracks(body.data, 'likes') ?? toTracks(body.songs, 'likes')
    if (!tracks) throw unreadable()
    return tracks
  }

  /** Track ids. */
  async likedIds(): Promise<string[]> {
    const { body } = await this.call('weapi', '/api/song/like/get', { uid: await this.userId() })
    if (!Array.isArray(body.ids)) throw unreadable()
    return body.ids.map((id) => `${PREFIX}${id}`)
  }

  async setLiked(songId: string, liked: boolean): Promise<void> {
    await this.call('weapi', '/api/song/like', { userId: await this.userId(), trackId: songId, like: liked })
  }

  // ---- Playing ----

  /** Asks for 极高, and for 标准 where that only gives a clip: some lists grant the whole song at that alone. */
  async stream(songId: string, source: NeteaseSource, duration: number): Promise<NeteaseStream> {
    const at = async (level: 'exhigh' | 'standard') => {
      const { body } = await this.call('weapi', '/api/song/enhance/player/url/v1', { ids: `[${songId}]`, level, encodeType: 'mp3', trialMode: SCENE[source] })
      const entries = list(body.data)
      if (!entries) throw unreadable()
      return toStream(entries.find((entry) => String(number(entry.id)) === songId) ?? {}, duration, (address) => this.isMedia(address))
    }
    const best = await at('exhigh')
    if (best && !best.trial) return best
    const standard = await at('standard').catch(() => null)
    const stream = standard && !standard.trial ? standard : best
    if (!stream) throw new GatewayError('not_found', '这首歌暂时无法播放')
    return stream
  }

  async lyrics(songId: string): Promise<Lyrics | null> {
    const { body } = await this.call('eapi', '/api/song/lyric', { id: songId, tv: -1, lv: -1, rv: -1, kv: -1, _nmclfl: 1 })
    const lyric = text(object(body.lrc).lyric)
    return lyric ? { text: lyric, offset: 0 } : null
  }

  // ---- Files ----

  private isMedia(address: string): boolean {
    if (!URL.canParse(address)) return false
    const { protocol, hostname, port, username, password, origin } = new URL(address)
    if (this.testServer && origin === new URL(this.testServer).origin) return true
    return /^https?:$/.test(protocol) && !port && !username && !password && MEDIA_HOST.test(hostname)
  }

  /** A file on NetEase's CDN, which is never told who is asking. */
  file(address: string): UpstreamRequest {
    if (!this.isMedia(address)) throw new GatewayError('not_found', '没有这个文件')
    return { url: address, credentials: {}, allows: (url) => this.isMedia(url.href) }
  }

  /** The picture behind a `cover` this client gave out, or null for one that isn't NetEase's. */
  cover(id: string, size: number): UpstreamRequest | null {
    if (!id.startsWith(PREFIX)) return null
    const file = this.file(id.slice(PREFIX.length))
    const url = new URL(file.url)
    // They're listed as http, but the CDN has them all over https.
    if (!this.testServer) url.protocol = 'https:'
    url.searchParams.set('param', `${size}y${size}`)
    return { ...file, url: url.href }
  }

  // ---- Asking ----

  private async call(scheme: Scheme, path: string, params: Json = {}, login = this.login): Promise<Reply> {
    const reply = await this.ask(scheme, path, params, login)
    if (reply.code !== undefined && reply.code !== 200) {
      const detail = text(reply.body.message) ?? text(reply.body.msg)
      throw new GatewayError('upstream', `云音乐返回错误 ${reply.code}${detail ? `：${detail}` : '。'}`)
    }
    return reply
  }

  private async ask(scheme: Scheme, path: string, params: Json, login: Record<string, string>): Promise<Reply> {
    const { url, headers, body } = request(this.device, login, scheme, path, params, this.testServer)
    const response = await fetchText(url, { method: 'POST', headers, body }, 15_000)
      .catch(() => { throw new GatewayError('unreachable', '无法连接云音乐，请检查网络。') })
    let answer: unknown
    try { answer = JSON.parse(response.text) } catch { /* told apart by the status below */ }
    const code = number(object(answer).code)
    if (isLoginOver(response.status, code)) throw signedOut()
    if (code === undefined && (response.status < 200 || response.status > 299)) throw new GatewayError('upstream', `云音乐返回错误 ${response.status}。`)
    if (!isObject(answer)) throw unreadable()
    return { body: answer, code, cookies: readCookies(response.cookies) }
  }
}

/** The cookies a reply sets, without those it clears. */
function readCookies(lines: string[]): Record<string, string> {
  const cookies: Record<string, string> = {}
  for (const line of lines) {
    const [, name, value] = /^([^=;]+)=([^;]*)/.exec(line) ?? []
    if (name && value?.trim()) cookies[name.trim()] = value.trim()
  }
  return cookies
}

const cookieHeader = (cookies: Record<string, string>): string =>
  Object.entries(cookies).map(([name, value]) => `${encodeURIComponent(name)}=${encodeURIComponent(value)}`).join('; ')

/** One request as NetEase's own clients put it together. */
export function request(device: Device, login: Record<string, string>, scheme: Scheme, path: string, params: Json, testServer: string | null) {
  const csrf = login.__csrf ?? ''
  const cookies: Record<string, string> = {
    _ntes_nuid: device.nuid, _ntes_nnid: device.nnid, WNMCID: device.wnmcid, WEVNSM: '1.0.0', deviceId: device.deviceId, NMTID: device.nmtid, ...CLIENT,
    ...login, __remember_me: 'true', ntes_kaola_ad: '1',
  }
  const at = `${testServer ?? (scheme === 'weapi' ? WEB : DESKTOP)}/${scheme}${path.slice('/api'.length)}`
  const form = { 'Content-Type': 'application/x-www-form-urlencoded' }
  if (scheme === 'weapi') {
    const body = new URLSearchParams(weapi(JSON.stringify({ ...params, e_r: false, csrf_token: csrf })))
    return { url: at, headers: { ...form, Referer: WEB, 'User-Agent': WEB_AGENT, Cookie: cookieHeader(cookies) }, body: body.toString() }
  }
  // The same few fields go along as cookies and inside what's encrypted.
  const { osver, deviceId, os, appver, channel, NMTID } = cookies as Record<string, string>
  const now = Date.now()
  const header: Record<string, string> = {
    osver: osver!, deviceId: deviceId!, os: os!, appver: appver!, channel: channel!, NMTID: NMTID!, versioncode: '140', mobilename: '',
    buildver: String(Math.floor(now / 1000)), resolution: '1920x1080', __csrf: csrf, requestId: `${now}_${String(randomInt(1000)).padStart(4, '0')}`,
    ...(login.MUSIC_U ? { MUSIC_U: login.MUSIC_U } : {}),
  }
  const body = `params=${eapi(path, JSON.stringify({ ...params, e_r: false, header }))}`
  return { url: at, headers: { ...form, 'User-Agent': DESKTOP_AGENT, Cookie: cookieHeader(header) }, body }
}
