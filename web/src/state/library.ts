import type { Capabilities, LibraryContent, Playlist, Track } from '../../shared/types'
import { api, errorText } from '../api'
import { dailyPicks, today, type DailyPicks } from '../library/daily'
import { groupAlbums, groupArtists, groupAudiobooks, type Album, type Artist, type Audiobook } from '../library/models'
import { settlePlays } from './activity'
import { readLarge, writeLarge } from './storage'
import { Store, useStore } from './store'
import { showToast } from './ui'

/** The library as kept in IndexedDB. */
interface Snapshot {
  songs: Track[]
  chapters: Track[]
  playlists: Playlist[]
  recentlyPlayed: string[]
  capabilities: Capabilities
  daily: DailyPicks | null
  savedAt: number
}

export interface Library extends Snapshot {
  albums: Album[]
  artists: Artist[]
  audiobooks: Audiobook[]
  byId: Map<string, Track>
  /** Ids of the chapters, which are played and remembered differently from songs. */
  chapterIds: Set<string>
  refreshing: boolean
  error: string | null
}

const NOTHING: Snapshot = {
  songs: [], chapters: [], playlists: [], recentlyPlayed: [], daily: null, savedAt: 0,
  capabilities: { folders: false, orderedPlaylists: false, progressReports: false, playlistNameLimit: 32 },
}
/** How old a library may be when the page comes back to the front before it's refreshed. */
const STALE_AFTER = 4 * 3_600_000

function build(snapshot: Snapshot, previous?: Library): Library {
  // Grouping 20,000 songs takes a while, so only a change of the songs themselves is worth it.
  const songs = previous?.songs === snapshot.songs
    ? { albums: previous.albums, artists: previous.artists }
    : { albums: groupAlbums(snapshot.songs), artists: groupArtists(snapshot.songs) }
  const sameTracks = previous?.songs === snapshot.songs && previous.chapters === snapshot.chapters
  return {
    ...snapshot, ...songs,
    audiobooks: sameTracks ? previous.audiobooks : groupAudiobooks(snapshot.chapters),
    byId: sameTracks ? previous.byId : new Map([...snapshot.songs, ...snapshot.chapters].map((track) => [track.id, track])),
    chapterIds: sameTracks ? previous.chapterIds : new Set(snapshot.chapters.map((track) => track.id)),
    refreshing: previous?.refreshing ?? false, error: previous?.error ?? null,
  }
}

export const library = new Store<Library>(build(NOTHING))
let account: string | null = null
let refreshing: Promise<void> | null = null

/** Hearts set here, over what the library said when it was last fetched. */
export const hearts = new Store<Record<string, { on: boolean; at: number }>>({})

export const isFavorite = (track: Track): boolean =>
  hearts.get()[track.id]?.on ?? (library.get().byId.get(track.id) ?? track).favorite ?? false

export function useFavorite(track: Track | undefined): boolean {
  const known = useStore(library, (l) => (track ? l.byId.get(track.id) : undefined))
  const heart = useStore(hearts, (h) => (track ? h[track.id]?.on : undefined))
  return heart ?? (known ?? track)?.favorite ?? false
}

function save(): void {
  if (!account) return
  const { songs, chapters, playlists, recentlyPlayed, capabilities, daily, savedAt } = library.get()
  const snapshot: Snapshot = { songs, chapters, playlists, recentlyPlayed, capabilities, daily, savedAt }
  void writeLarge(`library.${account}`, snapshot)
}

function publish(snapshot: Snapshot, status: Partial<Pick<Library, 'refreshing' | 'error'>> = {}): void {
  library.set({ ...build(snapshot, library.get()), ...status })
  save()
}

/** Shows the account's library as it was last seen, then fetches it again behind that. */
export async function openLibrary(accountId: string | null): Promise<void> {
  account = accountId
  refreshing = null
  hearts.set({})
  library.set({ ...build(NOTHING), refreshing: accountId !== null })
  if (!accountId) return
  const saved = await readLarge<Snapshot>(`library.${accountId}`)
  if (account !== accountId) return
  if (saved) {
    const daily = dailyPicks(saved.songs, saved.daily, today(), accountId)
    library.set({ ...build({ ...NOTHING, ...saved, daily }), refreshing: true })
  }
  await refreshLibrary()
}

export function refreshLibrary(): Promise<void> {
  if (refreshing) return refreshing
  const running = refresh().finally(() => { if (refreshing === running) refreshing = null })
  return refreshing = running
}

async function refresh(): Promise<void> {
  const accountId = account
  if (!accountId) return
  const started = Date.now()
  const playlistsBefore = library.get().playlists
  library.patch({ refreshing: true, error: null })
  let content: LibraryContent
  try {
    content = await api.library()
  } catch (error) {
    if (account === accountId) library.patch({ refreshing: false, error: errorText(error) })
    return
  }
  if (account !== accountId) return
  const current = library.get()
  const partial = !content.chapters || !content.playlists || !content.recentlyPlayed
  // Hearts and plays from after the refresh began may be missing from what it brought.
  hearts.set(Object.fromEntries(Object.entries(hearts.get()).filter(([, heart]) => heart.at >= started)))
  if (content.recentlyPlayed) settlePlays(started - 5_000)
  publish({
    songs: content.songs,
    chapters: content.chapters ?? current.chapters,
    // A playlist changed here meanwhile is newer than the list just fetched.
    playlists: current.playlists === playlistsBefore ? content.playlists ?? current.playlists : current.playlists,
    recentlyPlayed: content.recentlyPlayed ?? current.recentlyPlayed,
    capabilities: content.capabilities,
    daily: dailyPicks(content.songs, current.daily, today(), accountId),
    // Not a whole refresh: coming back to the page tries again rather than waiting for hours.
    savedAt: partial ? current.savedAt : started,
  }, { refreshing: false, error: partial ? '部分内容没有同步，已保留上次的数据' : null })
}

/** For the page coming back to the front, perhaps on another day. */
export function wakeLibrary(): void {
  const current = library.get()
  if (!account || refreshing) return
  if (current.songs.length && current.daily?.day !== today()) {
    publish({ ...current, daily: dailyPicks(current.songs, current.daily, today(), account) })
  }
  if (Date.now() - current.savedAt >= STALE_AFTER) void refreshLibrary()
}

export async function toggleFavorite(track: Track): Promise<void> {
  const on = !isFavorite(track)
  const before = hearts.get()[track.id]
  const heart = { on, at: Date.now() }
  hearts.patch({ [track.id]: heart })
  try {
    await api.setFavorite(track.id, on)
    // Counted from when the server had it, so that a refresh that began earlier doesn't undo it.
    if (hearts.get()[track.id] === heart) hearts.patch({ [track.id]: { on, at: Date.now() } })
  } catch (error) {
    if (hearts.get()[track.id] === heart) {
      const others = Object.entries(hearts.get()).filter(([id]) => id !== track.id)
      hearts.set(Object.fromEntries(before ? [...others, [track.id, before]] : others))
    }
    showToast(errorText(error))
  }
}

// ---- Playlists ----

const setPlaylists = (change: (playlists: Playlist[]) => Playlist[]): void =>
  publish({ ...library.get(), playlists: change(library.get().playlists) })

export async function createPlaylist(name: string): Promise<Playlist> {
  const playlist = await api.createPlaylist(name)
  setPlaylists((all) => [...all, { ...playlist, count: 0 }])
  return playlist
}

export async function renamePlaylist(id: string, name: string): Promise<void> {
  await api.renamePlaylist(id, name)
  setPlaylists((all) => all.map((p) => (p.id === id ? { ...p, name } : p)))
}

export async function deletePlaylist(id: string): Promise<void> {
  await api.deletePlaylist(id)
  setPlaylists((all) => all.filter((p) => p.id !== id))
}

const setCount = (id: string, count: number): void => setPlaylists((all) => all.map((p) => (p.id === id ? { ...p, count } : p)))

/** Returns how many were new to the playlist. */
export async function addToPlaylist(id: string, tracks: Track[]): Promise<number> {
  const { count, added } = await api.addToPlaylist(id, tracks.map((track) => track.id))
  setCount(id, count)
  return added
}

export async function replacePlaylist(id: string, expected: string[], next: string[]): Promise<void> {
  await api.replacePlaylist(id, expected, next)
  setCount(id, next.length)
}
