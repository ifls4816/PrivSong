import type Hls from 'hls.js/light'
import type { NeteaseStream, Track } from '../../shared/types'
import { api, neteaseFileUrl, streamUrl, transcodeUrl } from '../api'
import { findStream } from '../state/netease'
import { hasNativeHls } from './browser'
import type { Stream } from './streams'
import { dropTranscode, holdTranscode } from './transcodes'

const HEARTBEAT = 10_000
/** How long a song may stand still for want of data before its stream counts as failed. */
const STALL_LIMIT = 25_000
/** The same for a transcode's first sound: the server's transcoder has to get going first. */
const TRANSCODE_START_LIMIT = 60_000
/** A stream failing again within this much of where it last failed won't get past that point. */
const PROGRESS = 5_000

export interface DeckListener {
  playing(deck: Deck): void
  paused(deck: Deck): void
  waiting(deck: Deck): void
  moved(deck: Deck): void
  ended(deck: Deck): void
  /** None of the song's streams played. `reason` is why, for one that NetEase gave no stream for and for a page that is outdated. */
  failed(deck: Deck, reason?: unknown): void
}

/** The code that plays transcodes couldn't be fetched: most likely the gateway has another build by now. */
export class PageOutdated extends Error {}

/** An id for one playing of one song. crypto.randomUUID only exists over HTTPS. */
const newPlayId = (): string => Array.from(crypto.getRandomValues(new Uint8Array(16)), (byte) => byte.toString(16).padStart(2, '0')).join('')

/**
 * One audio element and the song it holds. The player has two and takes turns, so that the next
 * song is already loaded when the current one ends. A song that needs a transcode keeps the server's
 * transcoder alive for as long as it's held here, and ends it when it's let go.
 */
export class Deck {
  readonly audio = new Audio()
  /** The queue entry loaded, or null. */
  entry: number | null = null
  track: Track | null = null
  playId = ''
  private streams: Stream[] = []
  private at = 0
  private failedAt: number | null = null
  /** Whether a transcode was passed over because this page can't play any. */
  private isOutdated = false
  /** Whether the transcode has been made again since the song last sounded. */
  private renewed = false
  /** Whether it should be sounding, which the element forgets whenever its source changes. */
  private wanted = false
  /** Where to begin once the element knows the song's length. */
  private startAt = 0
  /** How long the stream is, where that isn't the song's own length: NetEase may only give a clip. */
  private length: number | undefined
  private hls: Hls | null = null
  private heartbeat: ReturnType<typeof setInterval> | undefined
  private stall: ReturnType<typeof setTimeout> | undefined
  /** Changes with every stream opened, so what an earlier one still brings is ignored. */
  private generation = 0

  constructor(private readonly listener: DeckListener) {
    const { audio } = this
    audio.preload = 'auto'
    const on = (type: string, action: () => void) => audio.addEventListener(type, () => { if (this.entry !== null) action() })
    on('playing', () => { this.clearStall(); this.renewed = false; listener.playing(this) })
    on('pause', () => {
      // Told a moment late: it may be playing again by now.
      if (audio.ended || !audio.paused) return
      this.clearStall()
      this.wanted = false
      listener.paused(this)
    })
    on('waiting', () => { this.watchStall(); listener.waiting(this) })
    on('timeupdate', () => { this.clearStall(); listener.moved(this) })
    on('durationchange', () => listener.moved(this))
    on('seeked', () => listener.moved(this))
    on('loadedmetadata', () => { if (this.startAt > 0) audio.currentTime = this.startAt / 1000; this.startAt = 0 })
    on('ended', () => listener.ended(this))
    on('error', () => this.fail())
  }

  get stream(): Stream | undefined {
    return this.streams[this.at]
  }

  get isTranscode(): boolean {
    return this.stream?.kind === 'transcode'
  }

  /** Milliseconds. */
  get position(): number {
    return this.startAt || this.audio.currentTime * 1000
  }

  /**
   * The server's figure comes first: it has read the whole file, while a browser may go by what has
   * arrived. WebKit took the first second of a FLAC for all of it.
   */
  get duration(): number {
    const told = this.length ?? this.track?.duration
    if (told) return told
    const known = this.audio.duration * 1000
    return Number.isFinite(known) && known > 0 ? known : 0
  }

  load(entry: number, track: Track, streams: Stream[], position: number): void {
    this.release()
    this.entry = entry
    this.track = track
    this.streams = streams
    this.at = 0
    this.failedAt = null
    this.isOutdated = false
    this.renewed = false
    this.wanted = false
    this.open(position)
  }

  /** Must run inside a tap or key press the first time: browsers only let sound begin from one. */
  play(): void {
    this.wanted = true
    this.watchStall()
    const generation = this.generation
    this.audio.play().catch((error: DOMException) => {
      // Anything else shows up as the element's own error event.
      if (error.name === 'NotAllowedError' && generation === this.generation) this.listener.paused(this)
    })
  }

  pause(): void {
    this.wanted = false
    this.audio.pause()
  }

  /** Lets an element that hasn't played yet start later without a tap of its own (iOS). */
  unlock(): void {
    if (this.entry === null) this.audio.load()
  }

  seek(position: number): void {
    if (this.audio.readyState === HTMLMediaElement.HAVE_NOTHING) this.startAt = position
    else this.audio.currentTime = position / 1000
  }

  release(): void {
    if (this.entry === null) return
    this.close()
    this.entry = null
    this.track = null
    this.startAt = 0
    this.audio.removeAttribute('src')
    this.audio.load()
  }

  // ---- Streams ----

  private open(position: number): void {
    const { audio, stream } = this
    const track = this.track!
    this.generation++
    this.playId = newPlayId()
    this.startAt = position
    this.length = undefined
    if (stream!.kind === 'netease') {
      this.openNetease(track)
      return
    }
    if (stream!.kind === 'original') {
      audio.src = streamUrl(track.id)
      audio.load()
      return
    }
    const url = transcodeUrl(track.id, stream!.codec, stream!.bitrate, this.playId)
    const start = this.whileOpen(() => {
      if (!hasNativeHls()) {
        void this.openHls(url, position)
        return
      }
      audio.addEventListener('loadedmetadata', this.whileOpen(() => this.keepAlive()), { once: true })
      audio.src = url
      audio.load()
      if (this.wanted) this.play()
    })
    const ending = holdTranscode(track.id)
    // Straight away where possible: Safari only lets sound begin in the tap itself.
    if (ending) void ending.then(start)
    else start()
  }

  private openNetease(track: Track): void {
    const { audio } = this
    // Emptied now, in the tap itself: Safari lets an element that was loaded in one go on without.
    audio.removeAttribute('src')
    audio.load()
    const attach = this.whileOpen((stream: NeteaseStream) => {
      if (stream.trial) this.length = stream.duration ?? 0
      audio.src = neteaseFileUrl(stream)
      audio.load()
      if (this.wanted) this.play()
    })
    void findStream(track).then(attach, this.whileOpen((reason: unknown) => this.fail(reason)))
  }

  private async openHls(url: string, position: number): Promise<void> {
    const attach = this.whileOpen((Player: typeof Hls) => {
      const hls = new Player({
        startPosition: position / 1000, maxBufferLength: 60,
        // The gateway answers once the server's transcoder is running, which can take a while.
        manifestLoadPolicy: { default: { maxTimeToFirstByteMs: 45_000, maxLoadTimeMs: 60_000, timeoutRetry: null, errorRetry: null } },
        fragLoadPolicy: {
          default: {
            maxTimeToFirstByteMs: 15_000, maxLoadTimeMs: 60_000, timeoutRetry: { maxNumRetry: 2, retryDelayMs: 0, maxRetryDelayMs: 0 },
            // A piece the transcoder hasn't got to yet is a 404 for a moment.
            errorRetry: { maxNumRetry: 5, retryDelayMs: 1_000, maxRetryDelayMs: 4_000, shouldRetry: (retry, count) => !!retry && count < retry.maxNumRetry },
          },
        },
      })
      this.hls = hls
      hls.on(Player.Events.MANIFEST_PARSED, this.whileOpen(() => this.keepAlive()))
      hls.on(Player.Events.ERROR, this.whileOpen((_: unknown, data: { fatal: boolean }) => { if (data.fatal) this.fail() }))
      hls.loadSource(url)
      hls.attachMedia(this.audio)
      if (this.wanted) this.play()
    })
    const failed = this.whileOpen(() => {
      this.isOutdated = true
      this.fail()
    })
    try {
      attach((await import('hls.js/light')).default)
    } catch {
      failed()
    }
  }

  /** Runs `action` only while the stream it was made for is still the one open. */
  private whileOpen<A extends unknown[]>(action: (...args: A) => void): (...args: A) => void {
    const generation = this.generation
    return (...args) => { if (generation === this.generation) action(...args) }
  }

  private keepAlive(): void {
    clearInterval(this.heartbeat)
    const id = this.track!.id
    // Dropped by the server while paused: made again now, rather than found missing on playing. Once
    // only, or a server that always says so would be asked for ever.
    const renew = this.whileOpen(() => {
      if (this.wanted || this.renewed) return
      this.renewed = true
      const { position } = this
      this.close()
      this.open(position)
    })
    api.heartbeat(id).catch(() => {})
    this.heartbeat = setInterval(() => { api.heartbeat(id).then(({ alive }) => { if (!alive) renew() }, () => {}) }, HEARTBEAT)
  }

  private close(): void {
    this.generation++
    this.clearStall()
    clearInterval(this.heartbeat)
    this.heartbeat = undefined
    this.hls?.destroy()
    this.hls = null
    if (this.isTranscode) dropTranscode(this.track!.id, this.playId)
  }

  /**
   * Tries what's left to try, from where the song stopped. A stream that has already played gets a
   * second go first: a server drops a transcode it hasn't heard about for a while, say on a laptop
   * that slept. With a `reason` there's nothing left to try.
   */
  private fail(reason?: unknown): void {
    const { position, wanted } = this
    const again = this.audio.played.length > 0 && (this.failedAt === null || position > this.failedAt + PROGRESS)
    this.failedAt = position
    this.close()
    if (!again) this.at++
    if (reason !== undefined || !this.stream) {
      this.listener.failed(this, reason ?? (this.isOutdated ? new PageOutdated() : undefined))
      return
    }
    this.open(position)
    if (wanted) this.play()
  }

  private watchStall(): void {
    this.clearStall()
    const starting = this.isTranscode && this.audio.played.length === 0
    this.stall = setTimeout(this.whileOpen(() => { if (this.wanted) this.fail() }), starting ? TRANSCODE_START_LIMIT : STALL_LIMIT)
  }

  private clearStall(): void {
    clearTimeout(this.stall)
  }
}
