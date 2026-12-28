import type { Track } from '../../shared/types'
import { compareText } from './order'

export interface Album { id: string; title: string; artist: string; year?: number; tracks: Track[] }
export interface Artist { name: string; tracks: Track[] }
export interface Audiobook { id: string; title: string; author: string; chapters: Track[] }

const firstFilled = (...values: (string | undefined)[]): string | undefined => values.find((value) => value?.trim())

export const artistLine = (track: Track): string => track.artists.join(', ') || track.albumArtist || '未知艺人'

export const subtitle = (track: Track): string => (track.album ? `${artistLine(track)} - ${track.album}` : artistLine(track))

/** The server's album id, else title plus album artist, so same-named albums by different artists stay apart. */
export const albumKey = (track: Track): string => track.albumId || `${track.album ?? '未知专辑'}\u001f${track.albumArtist ?? ''}`

/** 「flac 911k」, shown beside a song's length. */
export function qualityTag(track: Track): string {
  return [track.format, track.bitrate && `${Math.max(1, Math.floor(track.bitrate / 1000))}k`].filter(Boolean).join(' ')
}

/** Disc, then track, then title: the order songs have on the album. */
function byTrackOrder(a: Track, b: Track): number {
  const last = Number.MAX_SAFE_INTEGER
  return (a.disc ?? last) - (b.disc ?? last) || (a.track ?? last) - (b.track ?? last) || compareText(a.title, b.title)
}

function groupBy(tracks: Track[], keysOf: (track: Track) => string[]): Map<string, Track[]> {
  const groups = new Map<string, Track[]>()
  for (const track of tracks) {
    for (const key of keysOf(track)) {
      const group = groups.get(key)
      if (group) group.push(track)
      else groups.set(key, [track])
    }
  }
  return groups
}

/** The artist most of an album's songs share, for servers that name no album artist: 「A」 rather than 「A, B」. */
function albumArtist(tracks: Track[]): string {
  const named = firstFilled(...tracks.map((track) => track.albumArtist))
  if (named) return named
  const counts = new Map<string, number>()
  for (const track of tracks) for (const name of track.artists) counts.set(name, (counts.get(name) ?? 0) + 1)
  const [most] = [...counts].sort((a, b) => b[1] - a[1])
  return most?.[0] ?? '未知艺人'
}

function toAlbum(id: string, songs: Track[]): Album {
  const tracks = songs.toSorted(byTrackOrder)
  const years = tracks.flatMap((track) => track.year ?? [])
  return {
    id, title: tracks[0]?.album ?? '未知专辑', artist: albumArtist(tracks), tracks, year: years.length ? Math.min(...years) : undefined,
  }
}

export function groupAlbums(songs: Track[]): Album[] {
  return [...groupBy(songs, (track) => [albumKey(track)])]
    .map(([id, tracks]) => toAlbum(id, tracks))
    .sort((a, b) => compareText(a.title, b.title) || compareText(a.artist, b.artist))
}

export function groupArtists(songs: Track[]): Artist[] {
  return [...groupBy(songs, (track) => (track.artists.length ? [...new Set(track.artists)] : [track.albumArtist || '未知艺人']))]
    .map(([name, tracks]) => ({ name, tracks }))
    .sort((a, b) => compareText(a.name, b.name))
}

export function groupAudiobooks(chapters: Track[]): Audiobook[] {
  return [...groupBy(chapters, (track) => [firstFilled(track.albumId, track.album) ?? track.id])]
    .map(([id, tracks]) => {
      const sorted = tracks.toSorted(byTrackOrder)
      const first = sorted[0]!
      return {
        id, title: firstFilled(first.album, first.title) ?? '未知有声书',
        author: firstFilled(first.albumArtist, first.artists.join(', ')) ?? '未知作者', chapters: sorted,
      }
    })
    .sort((a, b) => compareText(a.title, b.title))
}

export function clockText(ms: number): string {
  const total = Math.max(0, Math.floor(ms / 1000))
  const seconds = String(total % 60).padStart(2, '0')
  if (total < 3600) return `${Math.floor(total / 60)}:${seconds}`
  return `${Math.floor(total / 3600)}:${String(Math.floor(total / 60) % 60).padStart(2, '0')}:${seconds}`
}

/** 「42 分钟」 or 「1 小时 5 分钟」, for a whole list. */
export function durationText(tracks: Track[]): string {
  const minutes = Math.max(1, Math.round(tracks.reduce((sum, track) => sum + track.duration, 0) / 60_000))
  return minutes < 60 ? `${minutes} 分钟` : `${Math.floor(minutes / 60)} 小时${minutes % 60 ? ` ${minutes % 60} 分钟` : ''}`
}
