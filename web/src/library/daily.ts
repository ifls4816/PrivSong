import type { Track } from '../../shared/types'

export interface DailyPicks { day: string; ids: string[] }

const COUNT = 50

/** The date where the listener is, not in UTC. */
export function today(now = new Date()): string {
  return [now.getFullYear(), now.getMonth() + 1, now.getDate()].map((part) => String(part).padStart(2, '0')).join('-')
}

/** A small seeded generator, so that a day's picks are the same after every reload. */
function randomFrom(seed: string): () => number {
  let state = 0
  for (const char of seed) state = Math.imul(state ^ char.codePointAt(0)!, 0x01000193) >>> 0
  return () => {
    state = (state + 0x6d2b79f5) >>> 0
    let t = Math.imul(state ^ (state >>> 15), state | 1)
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61)
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

/** Fifty songs for the day. The day's picks stay as they are when the library is refreshed. */
export function dailyPicks(songs: Track[], previous: DailyPicks | null, day: string, accountId: string): DailyPicks {
  if (previous?.day === day) {
    const present = new Set(songs.map((song) => song.id))
    const kept = previous.ids.filter((id) => present.has(id))
    if (kept.length) return { day, ids: kept }
  }
  const random = randomFrom(`${accountId} ${day}`)
  const pool = songs.map((song) => song.id)
  const count = Math.min(COUNT, pool.length)
  for (let i = 0; i < count; i++) {
    const at = i + Math.floor(random() * (pool.length - i))
    ;[pool[i], pool[at]] = [pool[at]!, pool[i]!]
  }
  return { day, ids: pool.slice(0, count) }
}
