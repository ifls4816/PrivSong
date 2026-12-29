import { describe, expect, it } from 'vitest'
import { skipsPastFailure, streamsFor } from '../src/player/streams'
import { track } from './helpers'

const browser = { decodes: () => true, playsOpusHls: true }
const flac = { kind: 'transcode', codec: 'flac', bitrate: 320 }
const original = { kind: 'original' }

describe('the ways to play a song', () => {
  it('begin with the original file when lossless, then a lossless transcode', () => {
    expect(streamsFor(track('a'), 'lossless', browser)).toEqual([original, flac])
  })

  it('begin with the transcode for a set bitrate or a format the browser lacks', () => {
    expect(streamsFor(track('a'), 'high', browser)).toEqual([{ kind: 'transcode', codec: 'opus', bitrate: 256 }, original])
    expect(streamsFor(track('a'), 'lossless', { ...browser, decodes: () => false })).toEqual([flac, original])
    // What a server makes of a bitrate for FLAC is up to it.
    expect(streamsFor(track('a'), 'low', { ...browser, playsOpusHls: false })).toEqual([{ ...flac, bitrate: 128 }, original])
  })

  it('leave a song alone that is within the limit already', () => {
    const at = (bitrate: number | undefined, can = browser) => streamsFor(track('a', { bitrate }), 'standard', can)[0]!.kind
    expect([at(128_000), at(192_000), at(320_000), at(undefined)]).toEqual(['original', 'original', 'transcode', 'transcode'])
    expect(at(128_000, { ...browser, decodes: () => false })).toBe('transcode')
  })

  it('are NetEase\'s one stream, asked for twice, whatever the quality', () => {
    expect(streamsFor(track('netease:1', { netease: { source: 'daily', vip: false } }), 'low', browser)).toEqual([{ kind: 'netease' }, { kind: 'netease' }])
  })

  it('are only the transcode for one track of a whole-disc file', () => {
    expect(streamsFor(track('a', { isCue: true }), 'low', browser)).toEqual([flac])
  })
})

it('stops skipping after the whole queue or ten songs have failed', () => {
  expect([skipsPastFailure(1, 1), skipsPastFailure(1, 2), skipsPastFailure(2, 2)]).toEqual([false, true, false])
  expect([skipsPastFailure(9, 500), skipsPastFailure(10, 500)]).toEqual([true, false])
})
