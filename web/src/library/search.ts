import type { Track } from '../../shared/types'
import { artistLine, type Album, type Artist } from './models'

export type BestMatch = { kind: 'song'; song: Track } | { kind: 'album'; album: Album } | { kind: 'artist'; artist: Artist }

export interface SearchResults {
  songs: Track[]
  albums: Album[]
  artists: Artist[]
  suggestions: string[]
  best: BestMatch | null
}

interface Searchable { songs: Track[]; albums: Album[]; artists: Artist[] }

/** The same ranking as the other clients: exact, then prefix, then inside the title, then every word anywhere. */
export function searchLibrary(library: Searchable, raw: string): SearchResults {
  const term = raw.trim().toLowerCase()
  if (!term) return { songs: [], albums: [], artists: [], suggestions: [], best: null }
  const words = term.split(/\s+/)

  const rank = (title: string, others: string): number | null => {
    const name = title.toLowerCase()
    if (name === term) return 0
    if (name.startsWith(term)) return 1
    if (name.includes(term)) return 2
    const fields = `${name} ${others.toLowerCase()}`
    return words.every((word) => fields.includes(word)) ? 3 : null
  }
  const ranked = <T>(items: T[], title: (item: T) => string, others: (item: T) => string) => {
    const matches: { item: T; rank: number }[] = []
    for (const item of items) {
      const place = rank(title(item), others(item))
      if (place !== null) matches.push({ item, rank: place })
    }
    return matches.sort((a, b) => a.rank - b.rank)
  }

  const songs = ranked(library.songs, (s) => s.title, (s) => `${s.album ?? ''} ${artistLine(s)}`)
  const albums = ranked(library.albums, (a) => a.title, (a) => a.artist)
  const artists = ranked(library.artists, (a) => a.name, () => '')

  const candidates: { match: BestMatch; rank: number }[] = []
  if (songs[0]) candidates.push({ match: { kind: 'song', song: songs[0].item }, rank: songs[0].rank })
  if (artists[0]) candidates.push({ match: { kind: 'artist', artist: artists[0].item }, rank: artists[0].rank })
  if (albums[0]) candidates.push({ match: { kind: 'album', album: albums[0].item }, rank: albums[0].rank })
  const best = candidates.sort((a, b) => a.rank - b.rank)[0]

  const suggestions = new Map<string, string>()
  const prefixed = [
    ...artists.filter((a) => a.rank === 1).map((a) => a.item.name),
    ...albums.filter((a) => a.rank === 1).map((a) => a.item.title),
    ...songs.filter((s) => s.rank === 1).map((s) => s.item.title),
  ]
  for (const text of prefixed) if (!suggestions.has(text.toLowerCase())) suggestions.set(text.toLowerCase(), text)

  return {
    songs: songs.slice(0, 200).map((s) => s.item),
    albums: albums.slice(0, 30).map((a) => a.item),
    artists: artists.slice(0, 30).map((a) => a.item),
    suggestions: [...suggestions.values()].slice(0, 4),
    best: best && best.rank <= 1 ? best.match : null,
  }
}
