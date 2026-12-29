import type { Track } from '../../shared/types'
import { api, neteaseApi } from '../api'
import { useLoaded } from '../ui/hooks'
import { parseLrc, type LyricLine } from './lrc'

/** The last few songs' lyrics, for going back and forth between the panels. */
const recent = new Map<string, LyricLine[]>()

async function load(track: Track): Promise<LyricLine[]> {
  const { id, netease } = track
  const known = recent.get(id)
  if (known) return known
  const lyrics = await (netease ? neteaseApi : api).lyrics(track)
  const lines = lyrics ? parseLrc(lyrics.text, lyrics.offset) : []
  recent.set(id, lines)
  if (recent.size > 24) recent.delete(recent.keys().next().value!)
  return lines
}

export const useLyrics = (track: Track) => useLoaded(track.id, () => load(track), recent.get(track.id))
