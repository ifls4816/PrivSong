import type { Track, TranscodeCodec } from '../../shared/types'
import { browser, type Browser } from './browser'

export const QUALITIES = [
  { id: 'lossless', title: '无损（不转码）', bitrate: null },
  { id: 'very-high', title: '极高 (320 kbps)', bitrate: 320 },
  { id: 'high', title: '较高 (256 kbps)', bitrate: 256 },
  { id: 'standard', title: '标准 (192 kbps)', bitrate: 192 },
  { id: 'low', title: '较低 (128 kbps)', bitrate: 128 },
] as const

export type Quality = (typeof QUALITIES)[number]['id']

export type Stream = { kind: 'original' } | { kind: 'transcode'; codec: TranscodeCodec; bitrate: number } | { kind: 'netease' }

/**
 * The ways to play a song, best first; when one fails the next is tried. A limit on the bitrate asks
 * for a transcode only of a song above it, or whose bitrate isn't known. A track of a whole-disc
 * file only exists as a transcode: its original would play the disc from the start. NetEase has one
 * stream, whose address may have run out by the time it's used: then it's asked for another, once.
 */
export function streamsFor(track: Track, quality: Quality, can: Browser = browser): Stream[] {
  if (track.netease) return [{ kind: 'netease' }, { kind: 'netease' }]
  const { bitrate } = QUALITIES.find((q) => q.id === quality)!
  const best = bitrate === null || track.isCue
  const transcode: Stream = { kind: 'transcode', codec: best || !can.playsOpusHls ? 'flac' : 'opus', bitrate: best ? 320 : bitrate }
  const original: Stream = { kind: 'original' }
  if (track.isCue) return [transcode]
  const fits = bitrate === null || (track.bitrate !== undefined && track.bitrate <= bitrate * 1000)
  return fits && can.decodes(track) ? [original, transcode] : [transcode, original]
}

/** The most songs in a row to give up on before stopping, as in the other clients. */
const MAX_SKIPS_IN_A_ROW = 10

/**
 * Whether to go on to the next song after one that none of its streams played, `skipped` counting
 * that one. Not once the whole queue or ten in a row have failed: then the songs aren't at fault,
 * and with repeat on the queue would go round for ever.
 */
export const skipsPastFailure = (skipped: number, queueSize: number): boolean => skipped < Math.min(queueSize, MAX_SKIPS_IN_A_ROW)
