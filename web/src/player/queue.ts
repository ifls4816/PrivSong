// The play queue as a value: songs in the order they play, each place with a key of its own, and the
// order from before shuffling. Same rules as the Windows client's queue.rs and docs/播放队列行为规范.md.
import type { Track } from '../../shared/types'

export type Repeat = 'off' | 'all' | 'one'

export interface Entry { key: number; track: Track }

export interface Queue {
  entries: Entry[]
  /** The entry playing, or -1 in an empty queue. */
  index: number
  repeat: Repeat
  /** The songs in the order from before shuffling; null when not shuffled. */
  unshuffled: Track[] | null
}

export const EMPTY_QUEUE: Queue = { entries: [], index: -1, repeat: 'off', unshuffled: null }

let nextKey = 1
export const toEntry = (track: Track): Entry => ({ key: nextKey++, track })

function shuffled<T>(items: T[]): T[] {
  const result = [...items]
  for (let i = result.length - 1; i > 0; i--) {
    const at = Math.floor(Math.random() * (i + 1))
    ;[result[i], result[at]] = [result[at]!, result[i]!]
  }
  return result
}

/** A new queue. Shuffled, the song at `start` (or a random one) comes first and the rest follow in random order. */
export function createQueue(tracks: Track[], start: number | null, shuffle: boolean, repeat: Repeat): Queue {
  if (!tracks.length) return { ...EMPTY_QUEUE, repeat }
  const entries = tracks.map(toEntry)
  if (!shuffle) return { entries, index: Math.min(Math.max(start ?? 0, 0), entries.length - 1), repeat, unshuffled: null }
  const first = start === null ? undefined : entries[start]
  const order = first ? [first, ...shuffled(entries.filter((entry) => entry !== first))] : shuffled(entries)
  return { entries: order, index: 0, repeat, unshuffled: tracks }
}

export const currentEntry = (queue: Queue): Entry | undefined => queue.entries[queue.index]

export function setShuffled(queue: Queue, on: boolean): Queue {
  if (on === (queue.unshuffled !== null)) return queue
  const playing = currentEntry(queue)
  if (on) {
    const rest = shuffled(queue.entries.filter((entry) => entry !== playing))
    return { ...queue, entries: playing ? [playing, ...rest] : rest, index: playing ? 0 : -1, unshuffled: queue.entries.map((entry) => entry.track) }
  }
  // Each song takes back the entry it has now, so the one playing goes on being the one playing.
  const byId = new Map<string, Entry[]>()
  for (const entry of queue.entries) byId.set(entry.track.id, [...(byId.get(entry.track.id) ?? []), entry])
  const entries = queue.unshuffled!.flatMap((track) => byId.get(track.id)?.shift() ?? [])
  return { ...queue, entries, index: playing ? entries.indexOf(playing) : -1, unshuffled: null }
}

/** `offset` places on, as 下一首 and 上一首 move: past either end it wraps round on repeat, else there is none. */
export function step(queue: Queue, offset: 1 | -1): number | null {
  if (queue.index < 0) return null
  const target = queue.index + offset
  if (target >= 0 && target < queue.entries.length) return target
  return queue.repeat === 'off' ? null : offset > 0 ? 0 : queue.entries.length - 1
}

/** What plays when the current song ends by itself. Repeat-one replays it. */
export const following = (queue: Queue): number | null => (queue.repeat === 'one' ? queue.index : step(queue, 1))

/** Keeps the order from before shuffling in step: songs taken out leave it, new ones join its end. */
function reconcile(queue: Queue): Queue {
  if (!queue.unshuffled) return queue
  const queued = new Set(queue.entries.map((entry) => entry.track.id))
  const kept = queue.unshuffled.filter((track) => queued.has(track.id))
  const known = new Set(kept.map((track) => track.id))
  return { ...queue, unshuffled: [...kept, ...queue.entries.filter((entry) => !known.has(entry.track.id)).map((entry) => entry.track)] }
}

/**
 * Queues songs right after the current one, or at the end. A song already in the queue moves there
 * instead of being listed twice; the one playing stays where it is.
 */
export function insert(queue: Queue, tracks: Track[], place: 'next' | 'end'): Queue {
  const playing = currentEntry(queue)
  const fresh = [...new Map(tracks.map((track) => [track.id, track])).values()].filter((track) => track.id !== playing?.track.id)
  const moving = new Set(fresh.map((track) => track.id))
  const old = new Map(queue.entries.map((entry) => [entry.track.id, entry]))
  const kept = queue.entries.filter((entry) => entry === playing || !moving.has(entry.track.id))
  const index = playing ? kept.indexOf(playing) : -1
  const added = fresh.map((track) => old.get(track.id) ?? toEntry(track))
  const at = place === 'next' ? index + 1 : kept.length
  const entries = [...kept.slice(0, at), ...added, ...kept.slice(at)]
  return reconcile({ ...queue, entries, index: index < 0 && entries.length ? 0 : index })
}

/** Takes out an entry that isn't playing. */
export function remove(queue: Queue, key: number): Queue {
  const at = queue.entries.findIndex((entry) => entry.key === key)
  if (at < 0 || at === queue.index) return queue
  return reconcile({ ...queue, entries: queue.entries.toSpliced(at, 1), index: at < queue.index ? queue.index - 1 : queue.index })
}

/** Moves an upcoming entry to `target`. What has played and the current entry stay put. */
export function moveUpcoming(queue: Queue, key: number, target: number): Queue {
  const from = queue.entries.findIndex((entry) => entry.key === key)
  if (from <= queue.index) return queue
  const to = Math.min(Math.max(target, queue.index + 1), queue.entries.length - 1)
  return to === from ? queue : { ...queue, entries: queue.entries.toSpliced(from, 1).toSpliced(to, 0, queue.entries[from]!) }
}

/** Leaves what has played and the current song, and turns shuffle and repeat off. */
export const clearUpcoming = (queue: Queue): Queue =>
  ({ entries: queue.entries.slice(0, queue.index + 1), index: queue.index, repeat: 'off', unshuffled: null })
