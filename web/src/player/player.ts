import type { PlaybackEvent, Track } from '../../shared/types'
import { api, ApiError } from '../api'
import { progressFromPlayback } from '../library/audiobook'
import { recordPlay, recordProgress } from '../state/activity'
import { library } from '../state/library'
import { askToSignIn } from '../state/netease'
import { signOut } from '../state/session'
import { settings } from '../state/settings'
import { readLarge, readLocal, writeLarge, writeLocal } from '../state/storage'
import { Store } from '../state/store'
import { outdated, showToast } from '../state/ui'
import { Deck, PageOutdated, type DeckListener } from './deck'
import {
  clearUpcoming, createQueue, currentEntry, EMPTY_QUEUE, following, insert, moveUpcoming, remove, setShuffled, step, toEntry,
  type Queue, type Repeat,
} from './queue'
import { skipsPastFailure, streamsFor } from './streams'

const REPORT_EVERY = 10_000
const SAVE_EVERY = 5_000
/** How long before the end of a song the next one starts loading. */
const PRELOAD_BEFORE = 30_000
/** Paused this long, a song lets go of its connection and of the server's transcoder. */
const IDLE_LIMIT = 10 * 60_000

export interface PlayerState {
  queue: Queue
  /** Whether it plays, or will as soon as the song has loaded. */
  playing: boolean
  buffering: boolean
  duration: number
  /** When the sleep timer stops the music, and how many minutes it was set to. */
  sleep: { at: number; minutes: number } | null
}

interface SavedQueue { tracks: Track[]; repeat: Repeat; unshuffled: Track[] | null }
/** Kept apart from the songs: it changes all the time, and has to be written while the page closes. */
interface SavedPlace { index: number; trackId: string; position: number }

/** Plays the queue: the web counterpart of the Android client's PlaybackService. */
class Player implements DeckListener {
  readonly state = new Store<PlayerState>({ queue: EMPTY_QUEUE, playing: false, buffering: false, duration: 0, sleep: null })
  /** Milliseconds. On its own, as it moves four times a second. */
  readonly position = new Store(0)

  private readonly decks = [new Deck(this), new Deck(this)] as const
  private front: Deck = this.decks[0]
  private account: string | null = null
  private skipped = 0
  /** The playing the server has been told of. */
  private reported: { track: Track; playId: string; transcoding: boolean } | null = null
  /** The entry already counted as played, so that a pause or a new stream doesn't count it again. */
  private counted: number | null = null
  /** The next entry, once it has failed to load ahead: it gets another chance in its turn, not before. */
  private notAhead: number | null = null
  private lastReport = 0
  private lastSave = 0
  private sleepTimer: ReturnType<typeof setTimeout> | undefined
  private idleTimer: ReturnType<typeof setTimeout> | undefined
  private saving: ReturnType<typeof setTimeout> | undefined

  constructor() {
    this.applyVolume()
    let { quality } = settings.get()
    settings.subscribe(() => {
      this.applyVolume()
      // What was loaded ahead is of the old quality.
      if (settings.get().quality !== quality) this.back.release()
      quality = settings.get().quality
    })
  }

  get queue(): Queue {
    return this.state.get().queue
  }

  get current(): Track | undefined {
    return currentEntry(this.queue)?.track
  }

  get volume(): number {
    const { volume, muted } = settings.get()
    return muted ? 0 : volume
  }

  private get back(): Deck {
    return this.front === this.decks[0] ? this.decks[1] : this.decks[0]
  }

  private get isLoaded(): boolean {
    return this.front.entry !== null && this.front.entry === currentEntry(this.queue)?.key
  }

  // ---- What the interface asks for ----

  /** Replaces the queue and plays. Songs whose files are gone are left out. */
  play(tracks: Track[], start: number | null = 0, { shuffle = false, position = 0 } = {}): void {
    const picked = start === null ? undefined : tracks[start]
    const playable = tracks.filter((track) => !track.unavailable)
    if (!playable.length || picked?.unavailable) return
    const at = picked ? playable.indexOf(picked) : null
    this.leave()
    this.setQueue(createQueue(playable, at, shuffle, this.queue.repeat))
    this.skipped = 0
    this.start(position)
  }

  toggle(): void {
    if (this.state.get().playing) this.pause()
    else this.resume()
  }

  resume(): void {
    if (!this.current) return
    this.skipped = 0
    if (this.isLoaded && this.front.audio.ended) this.goTo(0)
    else if (this.isLoaded) this.sound()
    else this.start(this.position.get())
  }

  pause(): void {
    this.front.pause()
    this.stopped()
  }

  next(): void {
    const target = step(this.queue, 1)
    if (target !== null) this.goTo(target)
  }

  /** The song before, however far into this one. The first song has none, so it starts over. */
  previous(): void {
    const target = step(this.queue, -1)
    if (target === null) this.seek(0)
    else this.goTo(target)
  }

  playEntry(key: number): void {
    const at = this.queue.entries.findIndex((entry) => entry.key === key)
    if (at >= 0) this.goTo(at)
  }

  seek(position: number): void {
    if (!this.current) return
    const target = Math.min(Math.max(position, 0), Math.max(this.state.get().duration - 500, 0))
    if (this.isLoaded) this.front.seek(target)
    this.position.set(target)
    this.checkpoint()
    this.report('progress')
  }

  /** Queues songs after the current one or at the end; in an empty queue they start playing. */
  enqueue(tracks: Track[], place: 'next' | 'end'): void {
    const playable = tracks.filter((track) => !track.unavailable)
    if (!playable.length) return
    if (!this.current) {
      this.play(playable)
      return
    }
    this.setQueue(insert(this.queue, playable, place))
    showToast(place === 'next' ? '将在下一首播放' : '已加入播放队列')
  }

  removeEntry(key: number): void {
    this.setQueue(remove(this.queue, key))
  }

  moveEntry(key: number, target: number): void {
    this.setQueue(moveUpcoming(this.queue, key, target))
  }

  clearUpcoming(): void {
    this.setQueue(clearUpcoming(this.queue))
  }

  toggleShuffle(): void {
    this.setQueue(setShuffled(this.queue, this.queue.unshuffled === null))
  }

  cycleRepeat(): void {
    const next = { off: 'all', all: 'one', one: 'off' } as const
    this.setQueue({ ...this.queue, repeat: next[this.queue.repeat] })
  }

  setVolume(volume: number): void {
    settings.patch({ volume: Math.min(Math.max(volume, 0), 1), muted: false })
  }

  toggleMute(): void {
    if (settings.get().volume === 0) this.setVolume(0.5)
    else settings.patch({ muted: !settings.get().muted })
  }

  sleepIn(minutes: number | null): void {
    clearTimeout(this.sleepTimer)
    this.state.patch({ sleep: minutes === null ? null : { at: Date.now() + minutes * 60_000, minutes } })
    if (minutes === null) return
    this.sleepTimer = setTimeout(() => {
      this.pause()
      this.state.patch({ sleep: null })
    }, minutes * 60_000)
  }

  // ---- Accounts and leaving the page ----

  /** Brings back the account's queue where it was left, paused, and without loading anything yet. */
  async open(accountId: string | null): Promise<void> {
    this.close()
    this.account = accountId
    if (!accountId) return
    const saved = await readLarge<SavedQueue>(`queue.${accountId}`)
    // Something may have been played while it was being read.
    if (this.account !== accountId || this.current || !saved?.tracks.length) return
    const place = readLocal<SavedPlace | null>(`place.${accountId}`, null)
    const index = Math.min(Math.max(place?.index ?? 0, 0), saved.tracks.length - 1)
    this.state.patch({
      queue: { entries: saved.tracks.map(toEntry), index, repeat: saved.repeat, unshuffled: saved.unshuffled },
      duration: saved.tracks[index]!.duration,
    })
    this.position.set(place && place.trackId === saved.tracks[index]!.id ? place.position : 0)
  }

  /** Stops, keeping the queue for the next time this account signs in. */
  close(): void {
    this.suspend()
    this.sleepIn(null)
    this.account = null
    this.counted = null
    this.state.set({ queue: EMPTY_QUEUE, playing: false, buffering: false, duration: 0, sleep: null })
    this.position.set(0)
  }

  /** For a page being left: ends any transcode and remembers the place. Playing again starts from there. */
  suspend(): void {
    clearTimeout(this.idleTimer)
    this.checkpoint()
    this.report('stop')
    if (this.saving !== undefined) this.saveQueue()
    for (const deck of this.decks) deck.release()
    this.state.patch({ playing: false, buffering: false })
  }

  // ---- Moving through the queue ----

  private goTo(index: number, position = 0): void {
    this.leave()
    this.changeQueue({ ...this.queue, index })
    this.start(position)
  }

  /** Before the current song gives way to another. */
  private leave(): void {
    this.checkpoint()
    this.report('stop')
    this.counted = null
  }

  /** Loads the current entry, or brings forward the deck that already has it, and plays. */
  private start(position: number): void {
    const { key, track } = currentEntry(this.queue)!
    if (this.back.entry === key && position === 0) {
      this.front.release()
      this.front = this.back
    } else {
      this.back.release()
      this.front.load(key, track, streamsFor(track, settings.get().quality), position)
    }
    this.position.set(position)
    this.state.patch({ duration: this.front.duration })
    this.sound()
    this.savePlace()
  }

  private sound(): void {
    clearTimeout(this.idleTimer)
    this.back.unlock()
    this.front.play()
    this.state.patch({ playing: true, buffering: this.front.audio.readyState < HTMLMediaElement.HAVE_FUTURE_DATA })
  }

  private stopped(): void {
    this.state.patch({ playing: false, buffering: false })
    this.checkpoint()
    this.report('progress')
    clearTimeout(this.idleTimer)
    this.idleTimer = setTimeout(() => this.suspend(), IDLE_LIMIT)
  }

  private setQueue(queue: Queue): void {
    if (queue === this.queue) return
    this.changeQueue(queue)
    // What was loaded ahead may no longer be what comes next.
    if (this.back.entry !== null && this.back.entry !== this.nextEntry()?.key) this.back.release()
  }

  private changeQueue(queue: Queue): void {
    this.state.patch({ queue })
    this.savePlace()
    this.saving ??= setTimeout(() => this.saveQueue(), 200)
  }

  private nextEntry() {
    const next = following(this.queue)
    return next === null || next === this.queue.index ? undefined : this.queue.entries[next]
  }

  private preload(): void {
    const next = this.nextEntry()
    if (!next || this.back.entry === next.key || this.notAhead === next.key) return
    this.back.load(next.key, next.track, streamsFor(next.track, settings.get().quality), 0)
  }

  // ---- What the decks tell ----

  playing(deck: Deck): void {
    if (deck !== this.front) return
    this.skipped = 0
    this.state.patch({ playing: true, buffering: false, duration: deck.duration })
    this.count(deck)
  }

  paused(deck: Deck): void {
    // Also from outside: a headset taken off, or a browser that won't let sound begin.
    if (deck === this.front) this.stopped()
  }

  waiting(deck: Deck): void {
    if (deck === this.front) this.state.patch({ buffering: true })
  }

  moved(deck: Deck): void {
    if (deck !== this.front) return
    const { position, duration } = deck
    this.position.set(position)
    if (duration !== this.state.get().duration) this.state.patch({ duration })
    if (!this.state.get().playing) return
    const now = Date.now()
    if (now - this.lastSave >= SAVE_EVERY) this.checkpoint()
    if (now - this.lastReport >= REPORT_EVERY) this.report('progress')
    if (duration - position < PRELOAD_BEFORE) this.preload()
  }

  ended(deck: Deck): void {
    if (deck !== this.front) return
    this.checkpoint(true)
    const next = following(this.queue)
    if (next === null) {
      this.report('stop')
      this.counted = null
      this.state.patch({ playing: false, buffering: false })
      return
    }
    if (next !== this.queue.index) {
      this.goTo(next)
      return
    }
    // The same song again: repeat-one, or a queue of one song on repeat.
    this.leave()
    deck.seek(0)
    this.position.set(0)
    this.sound()
  }

  failed(deck: Deck, reason?: unknown): void {
    if (deck !== this.front) {
      this.notAhead = deck.entry
      deck.release()
      return
    }
    const position = this.position.get()
    const entry = deck.entry
    deck.release()
    if (!this.state.get().playing) return
    this.state.patch({ buffering: true })
    void this.checkServer(reason).then((server) => {
      if (currentEntry(this.queue)?.key !== entry || this.isLoaded || !this.state.get().playing) return
      const target = step(this.queue, 1)
      if (server === 'answers' && target !== null && skipsPastFailure(++this.skipped, this.queue.entries.length)) {
        showToast(`无法播放「${this.current!.title}」，已跳到下一首`)
        this.goTo(target)
        return
      }
      // Stays on this song, where it stopped; playing tries it again from its best stream.
      this.state.patch({ playing: false, buffering: false })
      this.position.set(position)
      this.report('stop')
      if (server === 'answers') showToast(`无法播放「${this.current!.title}」`)
      else if (server === 'gone') showToast(`无法连接${this.current!.netease ? '云音乐' : '服务器'}，播放已暂停`)
      else if (server === 'outdated') outdated.set(true)
      else if (this.current!.netease) askToSignIn()
    })
  }

  /**
   * If the server is gone, or no longer takes the login, the next song wouldn't fare better. NetEase has
   * said by itself what was wrong; where only the file failed, there's nothing wrong with NetEase.
   */
  private async checkServer(reason: unknown): Promise<'answers' | 'gone' | 'expired' | 'outdated'> {
    const isOutdated = reason instanceof PageOutdated
    try {
      if (reason !== undefined && !isOutdated) throw reason
      if (!this.current?.netease) await api.check()
      if (isOutdated) return 'outdated'
      return 'answers'
    } catch (error) {
      switch (error instanceof ApiError ? error.code : null) {
        case 'upstream': case 'not_found': return 'answers'
        case 'expired': case 'signed_out': case 'netease_signed_out': return 'expired'
        default: return 'gone'
      }
    }
  }

  // ---- Telling the server and remembering ----

  /** Once per playing, when sound actually comes out. */
  private count(deck: Deck): void {
    const track = deck.track!
    // The server doesn't know NetEase's songs, so nor do its history and 最近播放.
    if (track.netease) return
    if (this.counted === deck.entry && this.reported?.playId === deck.playId) return
    // A song that moved to another stream is still the same playing to the listener.
    const isNew = this.counted !== deck.entry
    if (!isNew && this.reported) this.report('stop')
    this.counted = deck.entry
    this.reported = { track, playId: deck.playId, transcoding: deck.isTranscode }
    if (isNew || library.get().capabilities.progressReports) this.send('start')
    if (isNew && !library.get().chapterIds.has(track.id)) recordPlay(track.id)
    else if (isNew) this.checkpoint()
  }

  private report(event: 'progress' | 'stop'): void {
    if (!this.reported) return
    if (library.get().capabilities.progressReports) this.send(event)
    if (event === 'stop') this.reported = null
  }

  private send(event: PlaybackEvent['event']): void {
    const { track, playId, transcoding } = this.reported!
    this.lastReport = Date.now()
    api.report({ event, trackId: track.id, playId, transcoding, position: Math.round(this.position.get()), paused: !this.state.get().playing })
      .catch(() => {})
  }

  /** Remembers the place in the queue, and in a chapter that has been listened to. */
  private checkpoint(ended = false): void {
    this.savePlace()
    const track = this.current
    if (!track || !library.get().chapterIds.has(track.id) || this.counted !== currentEntry(this.queue)?.key) return
    recordProgress(track.id, progressFromPlayback(Math.round(this.position.get()), Math.round(this.state.get().duration), ended, Date.now()))
  }

  private savePlace(): void {
    this.lastSave = Date.now()
    const track = this.current
    if (!this.account || !track) return
    const place: SavedPlace = { index: this.queue.index, trackId: track.id, position: Math.round(this.position.get()) }
    writeLocal(`place.${this.account}`, place)
  }

  private saveQueue(): void {
    clearTimeout(this.saving)
    this.saving = undefined
    if (!this.account || !this.current) return
    const { entries, repeat, unshuffled } = this.queue
    const saved: SavedQueue = { tracks: entries.map((entry) => entry.track), repeat, unshuffled }
    void writeLarge(`queue.${this.account}`, saved)
  }

  private applyVolume(): void {
    const { volume, muted } = settings.get()
    for (const { audio } of this.decks) {
      audio.volume = volume
      audio.muted = muted
    }
  }
}

export const player = new Player()

/** Signs out. What's playing stops first: ending its transcode takes the login. */
export async function leave(): Promise<void> {
  player.suspend()
  await signOut()
}
