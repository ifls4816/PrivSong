import type {
  ErrorBody, ErrorCode, FolderContent, LibraryContent, Lyrics, NeteaseProfile, NeteaseQrCode, NeteaseSignIn, NeteaseSource, NeteaseStream,
  PlaybackEvent, Playlist, Progress, SessionInfo, SignInRequest, Track,
} from '../shared/types'

export class ApiError extends Error {
  constructor(readonly code: ErrorCode, message: string) {
    super(message)
  }
}

export const errorText = (error: unknown): string => (error instanceof Error && error.message ? error.message : '操作失败')

let onExpired: () => void = () => {}
export const whenExpired = (listener: () => void): void => { onExpired = listener }

interface Options {
  body?: unknown
  signal?: AbortSignal
  /** Lets the request outlive the page. */
  keepalive?: boolean
}

async function call<T>(method: string, path: string, { body, signal, keepalive }: Options = {}): Promise<T> {
  let response: Response
  try {
    response = await fetch(`/api${path}`, {
      method, signal, keepalive, body: body === undefined ? undefined : JSON.stringify(body),
      headers: body === undefined ? {} : { 'Content-Type': 'application/json' },
    })
  } catch (error) {
    if (signal?.aborted) throw error
    throw new ApiError('unreachable', '无法连接私音服务')
  }
  if (response.ok) return (await response.json()) as T
  const failure = (await response.json().catch(() => null)) as ErrorBody | null
  if (failure?.code === 'expired' || failure?.code === 'signed_out') onExpired()
  throw new ApiError(failure?.code ?? 'upstream', failure?.message ?? `服务返回错误 ${response.status}`)
}

const at = (id: string): string => encodeURIComponent(id)

export const api = {
  session: () => call<SessionInfo>('GET', '/session'),
  signIn: (request: SignInRequest) => call<SessionInfo>('POST', '/session', { body: request }),
  signOut: () => call<SessionInfo>('DELETE', '/session'),
  check: () => call('GET', '/session/check'),

  library: () => call<LibraryContent>('GET', '/library'),
  favorites: () => call<Track[]>('GET', '/favorites'),
  setFavorite: (id: string, on: boolean) => call(on ? 'PUT' : 'DELETE', `/favorites/${at(id)}`),
  search: (term: string, signal: AbortSignal) => call<Track[]>('GET', `/search?q=${at(term)}`, { signal }),
  folder: (parent: string | null) => call<FolderContent>('GET', parent === null ? '/folders' : `/folders?parent=${at(parent)}`),
  progress: (ids: string[]) => call<Record<string, Progress>>('POST', '/progress', { body: { ids } }),
  lyrics: ({ id, isCue }: Track) => call<Lyrics | null>('GET', `/tracks/${at(id)}/lyrics${isCue ? '?cue' : ''}`),

  playlistTracks: (id: string) => call<Track[]>('GET', `/playlists/${at(id)}/tracks`),
  createPlaylist: (name: string) => call<Playlist>('POST', '/playlists', { body: { name } }),
  renamePlaylist: (id: string, name: string) => call('PATCH', `/playlists/${at(id)}`, { body: { name } }),
  deletePlaylist: (id: string) => call('DELETE', `/playlists/${at(id)}`),
  addToPlaylist: (id: string, ids: string[]) => call<{ count: number; added: number }>('POST', `/playlists/${at(id)}/tracks`, { body: { ids } }),
  replacePlaylist: (id: string, expected: string[], next: string[]) => call('PUT', `/playlists/${at(id)}/tracks`, { body: { expected, next } }),

  heartbeat: (id: string) => call<{ alive: boolean }>('POST', `/tracks/${at(id)}/transcode/heartbeat`),
  endTranscode: (id: string, playId: string) => call('POST', `/tracks/${at(id)}/transcode/quit`, { body: { playId }, keepalive: true }),
  report: (event: PlaybackEvent) => call('POST', '/playback', { body: event, keepalive: true }),
}

/** Without the "netease:" that sets these songs apart from the server's. */
const songId = (id: string): string => id.slice(id.indexOf(':') + 1)

export const neteaseApi = {
  startSignIn: () => call<NeteaseQrCode>('POST', '/netease/login'),
  checkSignIn: (key: string) => call<NeteaseSignIn>('POST', '/netease/login/check', { body: { key } }),
  signOut: () => call('DELETE', '/netease/login'),
  account: () => call<NeteaseProfile>('GET', '/netease/account'),
  songs: (source: NeteaseSource) => call<Track[]>('GET', `/netease/lists/${source}`),
  likedIds: () => call<string[]>('GET', '/netease/liked'),
  setLiked: (id: string, liked: boolean) => call(liked ? 'PUT' : 'DELETE', `/netease/liked/${songId(id)}`),
  lyrics: ({ id }: Track) => call<Lyrics | null>('GET', `/netease/songs/${songId(id)}/lyrics`),
  stream: ({ id, duration }: Track, source: NeteaseSource) => call<NeteaseStream>('GET', `/netease/songs/${songId(id)}/stream?source=${source}&duration=${duration}`),
}

export const neteaseFileUrl = ({ url }: NeteaseStream): string => `/api/netease/media?url=${at(url)}`

export const streamUrl = (id: string): string => `/api/tracks/${at(id)}/stream`

export const transcodeUrl = (id: string, codec: string, bitrate: number, playId: string): string =>
  `/api/tracks/${at(id)}/hls/start.m3u8?codec=${codec}&bitrate=${bitrate}&play=${playId}`
