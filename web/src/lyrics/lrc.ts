export interface LyricLine {
  /** Milliseconds, or null in lyrics that aren't timed. */
  time: number | null
  text: string
}

const TIMESTAMP = /\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?]/g
const OFFSET = /\[offset:\s*([+-]?\d+)\s*]/i
const ID_TAG = /^\[[a-zA-Z#]+:[^\]]*]$/

/**
 * Reads LRC: timestamps (a line sung more than once carries several), an `[offset:±ms]` tag, and
 * plain lines when nothing is timed. `serverOffset` is one kept beside the text; like the tag, a
 * positive one makes the lyrics come earlier.
 */
export function parseLrc(raw: string, serverOffset = 0): LyricLine[] {
  const offset = Number(OFFSET.exec(raw)?.[1] ?? 0) + serverOffset
  const timed: { time: number; text: string }[] = []
  const plain: LyricLine[] = []
  for (const line of raw.split(/\r\n|\r|\n/)) {
    const text = line.replace(TIMESTAMP, '').trim()
    if (!text) continue
    const stamps = [...line.matchAll(TIMESTAMP)]
    if (!stamps.length && !ID_TAG.test(text)) plain.push({ time: null, text })
    for (const [, minutes, seconds, fraction = ''] of stamps) {
      const time = Number(minutes) * 60_000 + Number(seconds) * 1000 + Math.floor(Number(`0.${fraction || 0}`) * 1000 + 1e-6)
      timed.push({ time: Math.max(0, time - offset), text })
    }
  }
  return timed.length ? timed.sort((a, b) => a.time - b.time) : plain
}

/** The line being sung at `position`: the last one whose time has come, or -1 before the first. */
export function currentLine(lines: LyricLine[], position: number): number {
  if (lines[0]?.time == null) return -1
  let low = 0
  let high = lines.length - 1
  let found = -1
  while (low <= high) {
    const middle = (low + high) >> 1
    if (lines[middle]!.time! <= position) { found = middle; low = middle + 1 } else high = middle - 1
  }
  return found
}
