import type {
  FolderContent, LibraryContent, Lyrics, PlaybackEvent, Playlist, Progress, SourceKind, Track, TranscodeCodec,
} from '../shared/types'
import type { UpstreamRequest } from './upstream'

/** What the sealed cookie holds. The token never leaves the gateway in the clear. */
export interface Session {
  kind: SourceKind
  serverUrl: string
  userId: string
  username: string
  token: string
  deviceId: string
}

export interface TranscodeOptions {
  codec: TranscodeCodec
  /** Kilobits per second. */
  bitrate: number
  playId: string
}

/** One signed-in music server. fnOS and Emby each fill this in; nothing else knows them apart. */
export interface Source {
  /** Throws `expired` when the server no longer takes the login. */
  check(): Promise<void>
  signOut(): Promise<void>

  library(): Promise<LibraryContent>
  favorites(): Promise<Track[]>
  setFavorite(id: string, favorite: boolean): Promise<void>
  search(term: string): Promise<Track[]>
  folder(parent: string | null): Promise<FolderContent>
  progress(ids: string[]): Promise<Record<string, Progress>>
  /** For one track of a whole-disc file, `isCue`, the file's own tags are the disc's and say nothing. */
  lyrics(id: string, isCue: boolean): Promise<Lyrics | null>

  playlistTracks(id: string): Promise<Track[]>
  createPlaylist(name: string): Promise<Playlist>
  renamePlaylist(id: string, name: string): Promise<void>
  deletePlaylist(id: string): Promise<void>
  addToPlaylist(id: string, trackIds: string[]): Promise<void>
  /** Makes the playlist hold exactly `next`, provided it still holds `expected`. Throws `conflict` when it doesn't. */
  replacePlaylist(id: string, expected: string[], next: string[]): Promise<void>

  cover(id: string, size: number): UpstreamRequest
  /** Places to get the original file from, best first. */
  original(id: string): UpstreamRequest[]
  /** Gets a transcode going and returns its playlist. */
  startTranscode(id: string, options: TranscodeOptions): Promise<UpstreamRequest>
  /** A file a transcode's playlist pointed at. */
  transcodeFile(id: string, path: string, query: URLSearchParams): UpstreamRequest
  /** False when the server has already dropped the transcode. */
  keepTranscode(id: string): Promise<boolean>
  stopTranscode(id: string, playId: string): Promise<void>

  report(event: PlaybackEvent): Promise<void>
}

