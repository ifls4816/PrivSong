// What the browser and the gateway say to each other. Neither fnOS nor Emby shows through here.

export type SourceKind = 'fnos' | 'emby'

export interface Track {
  id: string
  title: string
  artists: string[]
  albumArtist?: string
  album?: string
  albumId?: string
  disc?: number
  track?: number
  year?: number
  /** Milliseconds. */
  duration: number
  /** What /api/cover takes; opaque to the browser. */
  cover?: string
  /** Lower case: "flac", "mp3". */
  format?: string
  codec?: string
  /** Bits per second. */
  bitrate?: number
  favorite?: boolean
  /** Unix milliseconds. */
  addedAt?: number
  /** One track of a whole-disc file, which only a transcode can play by itself. */
  isCue?: boolean
  /** The file is missing or out of this account's reach. */
  unavailable?: boolean
  /** How far the server says an audiobook chapter has been heard. */
  progress?: Progress
  /** The place in a playlist, when the server numbers them. */
  entryId?: string
  /** On NetEase songs only: the list it was found in, which decides whether NetEase lets it play. */
  netease?: { source: NeteaseSource; vip: boolean }
}

export interface Progress {
  position: number
  duration: number
  updatedAt: number
  finished: boolean
}

export interface Playlist {
  id: string
  name: string
  count?: number
  cover?: string
}

export interface Capabilities {
  folders: boolean
  /** Playlists keep the order the client gives them, and may hold a song twice. */
  orderedPlaylists: boolean
  /** The server wants to hear how far a song has got, not only that it was played. */
  progressReports: boolean
  playlistNameLimit: number
}

/** The whole library in one go. A part that couldn't be fetched is null, which isn't the same as empty. */
export interface LibraryContent {
  songs: Track[]
  chapters: Track[] | null
  playlists: Playlist[] | null
  /** Track ids, the last played first. */
  recentlyPlayed: string[] | null
  capabilities: Capabilities
}

export interface Folder {
  id: string
  name: string
  count?: number
}

export interface FolderContent {
  folders: Folder[]
  tracks: Track[]
}

export interface Lyrics {
  text: string
  /** Milliseconds the lines come earlier than written. */
  offset: number
}

export interface Account {
  id: string
  kind: SourceKind
  serverUrl: string
  username: string
}

export interface SessionInfo {
  account: Account | null
  /** Set when the gateway only talks to one server. */
  fixedKind: SourceKind | null
  /** Whether this browser is signed in to NetEase, which has nothing to do with the account above. */
  netease: boolean
}

export interface SignInRequest {
  kind: SourceKind
  server: string
  username: string
  password: string
}

export type TranscodeCodec = 'opus' | 'flac'

export interface PlaybackEvent {
  event: 'start' | 'progress' | 'stop'
  trackId: string
  /** One playing of one song; the gateway makes nothing of it but passes it on. */
  playId: string
  transcoding: boolean
  position: number
  paused: boolean
}

// ---- NetEase Cloud Music, beside whichever server the account is on ----

export type NeteaseSource = 'daily' | 'radar' | 'likes'

export interface NeteaseProfile {
  userId: number
  nickname: string
  /** What /api/cover takes, like a track's. */
  avatar?: string
}

/** A code to sign in with: its picture shows `url`, and `key` is what to ask about. */
export interface NeteaseQrCode {
  key: string
  url: string
}

export type NeteaseSignIn =
  | { status: 'waiting' | 'expired' }
  | { status: 'scanned'; nickname?: string }
  | { status: 'signed_in'; profile: NeteaseProfile | null }

export interface NeteaseStream {
  /** On NetEase's CDN, good for some minutes. The gateway fetches it. */
  url: string
  /** Only a clip of the song, `duration` long. */
  trial: boolean
  duration?: number
}

export type ErrorCode =
  | 'signed_out' | 'expired' | 'credentials' | 'unreachable' | 'upstream' | 'invalid' | 'not_found' | 'conflict' | 'forbidden'
  /** NetEase takes the login no longer, or has none; or it takes it, but says nothing of the account. */
  | 'netease_signed_out' | 'netease_account'

export interface ErrorBody {
  code: ErrorCode
  message: string
}
