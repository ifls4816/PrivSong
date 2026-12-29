import type { Track } from '../../shared/types'

/** Finds a NetEase song in the library. */
export type Matcher = (song: Track) => Track | undefined

const SEPARATORS = /[/&,，、;；]/
const BRACKETED = /[([（【].*?[)\]）】]/g

/** Lower case, half-width, letters and digits only, and in Simplified Chinese. */
export const matchKey = (text: string, simplify: (text: string) => string): string =>
  simplify(text.normalize('NFKD').toLowerCase()).replace(/[^\p{L}\p{N}]/gu, '')

/** 「七里香 (Live)【伴奏】」 without what's in the brackets. */
export const withoutBrackets = (title: string): string => title.replace(BRACKETED, '')

/** Several artists often share one string: 「周杰伦/费玉清」, 「A & B」. */
export function artistKeys(names: string[], simplify: (text: string) => string): string[] {
  const parts = names.flatMap((name) => [name, ...name.split(SEPARATORS)])
  return [...new Set(parts.map((part) => matchKey(part, simplify)))].filter(Boolean)
}

const isSameArtist = (a: string, b: string): boolean =>
  a === b || (Math.min(a.length, b.length) >= 2 && (a.includes(b) || b.includes(a)))

/**
 * A match has the same title, or the same but for its brackets, and at least one artist in common.
 * The same rules as in the other clients.
 */
export function createMatcher(library: Track[], simplify: (text: string) => string): Matcher {
  const keysOf = ({ title, artists, albumArtist }: Track) => ({
    title: matchKey(title, simplify), base: matchKey(withoutBrackets(title), simplify),
    artists: artistKeys(albumArtist ? [...artists, albumArtist] : artists, simplify),
  })
  interface Candidate { track: Track; artists: string[] }
  const byTitle = new Map<string, Candidate[]>()
  const byBase = new Map<string, Candidate[]>()
  const add = (index: Map<string, Candidate[]>, key: string, candidate: Candidate) => {
    const others = index.get(key)
    if (others) others.push(candidate)
    else index.set(key, [candidate])
  }
  for (const track of library) {
    const { title, base, artists } = keysOf(track)
    if (!title || track.unavailable) continue
    add(byTitle, title, { track, artists })
    if (base) add(byBase, base, { track, artists })
  }
  const pick = (candidates: Candidate[] | undefined, artists: string[]): Track | undefined => {
    const shared = candidates?.find((candidate) => candidate.artists.some((a) => artists.some((b) => isSameArtist(a, b))))
    // Without an artist to compare, a title is only trusted when the library has it once.
    return (shared ?? (!artists.length && candidates?.length === 1 ? candidates[0] : undefined))?.track
  }
  return (song) => {
    const { title, base, artists } = keysOf(song)
    return pick(byTitle.get(title), artists) ?? pick(byBase.get(base), artists)
  }
}

export interface MatchedList { tracks: Track[]; /** Ids of the songs that came from the library. */ fromLibrary: Set<string> }

/**
 * 「VIP 歌曲用资料库音源」: VIP songs give way to the library's own, and can't be played where it has none.
 * A library song that two of them match is listed once.
 */
export function matchVip(songs: Track[], find: Matcher): MatchedList {
  const fromLibrary = new Set<string>()
  const tracks = new Map<string, Track>()
  for (const song of songs) {
    const found = song.netease?.vip ? find(song) ?? { ...song, unavailable: true } : song
    if (tracks.has(found.id)) continue
    tracks.set(found.id, found)
    if (!found.netease) fromLibrary.add(found.id)
  }
  return { tracks: [...tracks.values()], fromLibrary }
}
