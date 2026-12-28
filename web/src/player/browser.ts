import type { Track } from '../../shared/types'

export interface Browser {
  decodes(track: Track): boolean
  playsOpusHls: boolean
}

/** No browser plays these; asking would only be told "maybe". */
const NEVER = new Set(['ape', 'dsf', 'dff', 'dsd', 'wma', 'wmav2', 'tta', 'wv', 'wavpack', 'mpc', 'dts'])

const MIME: Record<string, string> = {
  mp3: 'audio/mpeg', flac: 'audio/flac', wav: 'audio/wav', aac: 'audio/aac', aif: 'audio/aiff', aiff: 'audio/aiff',
  m4a: 'audio/mp4; codecs="mp4a.40.2"', mp4: 'audio/mp4; codecs="mp4a.40.2"', alac: 'audio/mp4; codecs="alac"',
  ogg: 'audio/ogg; codecs="vorbis"', oga: 'audio/ogg; codecs="vorbis"', opus: 'audio/ogg; codecs="opus"', webm: 'audio/webm; codecs="opus"',
}

const isApple = (): boolean => navigator.vendor.startsWith('Apple')

/**
 * Safari plays HLS by itself and only then keeps going in the background and over AirPlay. Other
 * browsers that claim to are newer at it than hls.js, which they all run.
 */
export const hasNativeHls = (): boolean =>
  document.createElement('audio').canPlayType('application/vnd.apple.mpegurl') !== '' && (isApple() || !('MediaSource' in window))

let probe: HTMLAudioElement | undefined

export const browser: Browser = {
  decodes({ format, codec }) {
    if (NEVER.has(format ?? '') || NEVER.has(codec ?? '')) return false
    const type = MIME[codec === 'alac' ? 'alac' : format ?? '']
    if (!type) return true // Not told or not known: trying is the only way to find out.
    probe ??= document.createElement('audio')
    return probe.canPlayType(type) !== ''
  },
  // fnOS's own page also asks for FLAC on Apple devices.
  get playsOpusHls() {
    return !isApple() && 'MediaSource' in window && MediaSource.isTypeSupported('audio/mp4; codecs="opus"')
  },
}
