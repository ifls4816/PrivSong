import type { NeteaseProfile, NeteaseSource, NeteaseStream, Track } from '../../shared/types'
import { ApiError, errorText, neteaseApi } from '../api'
import { createMatcher, matchVip, type MatchedList, type Matcher } from '../library/match'
import { NETEASE_SOURCES, refreshPeriod } from '../library/netease'
import { isFavorite, library, toggleFavorite, useFavorite } from './library'
import { settings } from './settings'
import { readLocal, writeLocal } from './storage'
import { Store, useStore } from './store'
import { showToast } from './ui'

interface List {
  songs: Track[]
  loading: boolean
  error: string | null
  /** The `refreshPeriod` it was fetched in; null until it has been. */
  period: string | null
}

/** A like or unlike made here. */
interface Change {
  on: boolean
  track: Track
  madeAt: number
  /** When NetEase had taken it; until then, Infinity. */
  settledAt: number
}

interface Netease {
  signedIn: boolean
  profile: NeteaseProfile | null
  lists: Record<NeteaseSource, List>
  /** Null until NetEase has said. */
  likedIds: Set<string> | null
  /** Over what NetEase said when it was last asked. */
  changes: Record<string, Change>
  /** Songs NetEase only gave a clip of. */
  trials: Set<string>
  /** Something to be told about the login. */
  notice: string | null
}

const UNLOADED: List = { songs: [], loading: false, error: null, period: null }
const NONE: Set<string> = new Set()

const fresh = (signedIn: boolean, profile: NeteaseProfile | null): Netease => ({
  signedIn, profile, lists: { daily: UNLOADED, radar: UNLOADED, likes: UNLOADED }, likedIds: null, changes: {}, trials: NONE, notice: null,
})

const saved = readLocal<{ profile: NeteaseProfile | null } | null>('netease', null)

/** The NetEase account and its lists. It's this browser's, whichever server is connected. */
export const netease = new Store<Netease>(fresh(saved !== null, saved?.profile ?? null))

/** Changes with the login, so that what an earlier one asked for is dropped when it comes. */
let generation = 0
let loadingIds = false
/** Whether the account's trouble has been told of. Several requests run into it at once. */
let noticed = false

function begin(signedIn: boolean, profile: NeteaseProfile | null): void {
  generation++
  loadingIds = false
  noticed = false
  netease.set(fresh(signedIn, profile))
  writeLocal('netease', signedIn ? { profile } : null)
}

/** What the gateway says: the cookie with the login may have run out, or be from before this browser's memory was cleared. */
export function confirmNetease(signedIn: boolean): void {
  if (signedIn !== netease.get().signedIn) begin(signedIn, null)
}

export const completeSignIn = (profile: NeteaseProfile | null): void => begin(true, profile)

/** Throws when the gateway can't be reached: only it can take back the cookie. */
export async function signOutOfNetease(): Promise<void> {
  await neteaseApi.signOut()
  begin(false, null)
}

/** Only NetEase turning the login down ends it. Anything else may pass. */
function heed(error: unknown): void {
  const code = error instanceof ApiError ? error.code : null
  if (code === 'netease_signed_out' && netease.get().signedIn) {
    begin(false, null)
    netease.patch({ notice: errorText(error) })
    void neteaseApi.signOut().catch(() => {})
  } else if (code === 'netease_account' && !noticed) {
    noticed = true
    netease.patch({ notice: errorText(error) })
  }
}

async function ask<T>(request: Promise<T>, done: (value: T) => void, failed: (error: unknown) => void = () => {}): Promise<void> {
  const mine = generation
  try {
    const value = await request
    if (mine === generation) done(value)
  } catch (error) {
    if (mine !== generation) return
    failed(error)
    heed(error)
  }
}

// ---- Lists ----

const setList = (source: NeteaseSource, change: Partial<List>): void => {
  const { lists } = netease.get()
  netease.patch({ lists: { ...lists, [source]: { ...lists[source], ...change } } })
}

/** The changes that a request sent at `since` may have missed. */
const changesAfter = (since: number): Record<string, Change> =>
  Object.fromEntries(Object.entries(netease.get().changes).filter(([, change]) => change.settledAt >= since))

export async function refreshList(source: NeteaseSource): Promise<void> {
  const { signedIn, lists } = netease.get()
  if (!signedIn || lists[source].loading) return
  if (source === 'likes') noticed = false
  const started = Date.now()
  setList(source, { loading: true, error: null })
  await ask(neteaseApi.songs(source), (songs) => {
    // The period it was asked for in: one that began meanwhile has another list.
    setList(source, { songs, loading: false, period: refreshPeriod(source, started) })
    if (source === 'likes') netease.patch({ likedIds: new Set(songs.map((song) => song.id)), changes: changesAfter(started), notice: null })
    else loadLikedIds()
  }, (error) => {
    setList(source, { loading: false, error: errorText(error) })
    loadLikedIds()
  })
}

/** For the hearts in the other lists, when 我喜欢的 hasn't brought them and isn't about to. */
function loadLikedIds(): void {
  if (netease.get().likedIds || netease.get().lists.likes.loading || loadingIds) return
  loadingIds = true
  const started = Date.now()
  void ask(neteaseApi.likedIds(), (ids) => {
    loadingIds = false
    netease.patch({ likedIds: new Set(ids), changes: changesAfter(started) })
  }, () => { loadingIds = false })
}

export const refreshNetease = (): void => { for (const source of NETEASE_SOURCES) void refreshList(source) }

function refreshOutdated(): void {
  for (const source of NETEASE_SOURCES) if (netease.get().lists[source].period !== refreshPeriod(source, Date.now())) void refreshList(source)
}

/** For a page that shows them: fetches the account, and what's missing or from an earlier period. */
export function openNetease(): void {
  if (!netease.get().signedIn) return
  void ask(neteaseApi.account(), (profile) => {
    netease.patch({ profile })
    writeLocal('netease', { profile })
  })
  refreshOutdated()
}

/** For the app coming back to the front, perhaps on another day. NetEase isn't asked before its pages have been. */
export function wakeNetease(): void {
  if (NETEASE_SOURCES.some((source) => netease.get().lists[source].period !== null)) refreshOutdated()
}

// ---- Likes, of NetEase's songs and the library's ----

const likedOnNetease = ({ changes, likedIds }: Netease, id: string): boolean => changes[id]?.on ?? likedIds?.has(id) ?? false

export const isLiked = (track: Track): boolean => (track.netease ? likedOnNetease(netease.get(), track.id) : isFavorite(track))

export function useLiked(track: Track): boolean {
  const favorite = useFavorite(track)
  const liked = useStore(netease, (n) => likedOnNetease(n, track.id))
  return track.netease ? liked : favorite
}

function setChange(id: string, change: Change | undefined): void {
  const others = Object.entries(netease.get().changes).filter(([other]) => other !== id)
  netease.patch({ changes: Object.fromEntries(change ? [...others, [id, change]] : others) })
}

/** Shows at once, and goes back should the server refuse. */
export async function toggleLike(track: Track): Promise<void> {
  if (!track.netease) return toggleFavorite(track)
  const { id } = track
  const { signedIn, changes } = netease.get()
  if (!signedIn) return showToast('请先登录云音乐')
  const before = changes[id]
  if (before?.settledAt === Infinity) return
  const change: Change = {
    on: !isLiked(track), track: { ...track, unavailable: undefined, netease: { ...track.netease, source: 'likes' } }, madeAt: Date.now(), settledAt: Infinity,
  }
  setChange(id, change)
  await ask(neteaseApi.setLiked(id, change.on), () => setChange(id, { ...change, settledAt: Date.now() }), (error) => {
    setChange(id, before)
    showToast(errorText(error))
  })
}

/** 我喜欢的 with the likes made here on top, and the VIP songs from the library where that's wanted. */
const likes = new Store<MatchedList>({ tracks: [], fromLibrary: NONE })
let matcher: { library: Track[]; find: Matcher } | null = null
let arranged: unknown[] = []

function arrange(): void {
  const { lists: { likes: { songs } }, changes } = netease.get()
  const { vipFromLibrary } = settings.get()
  if (vipFromLibrary && songs.length) void prepareMatcher()
  const from = [songs, changes, vipFromLibrary, matcher]
  if (from.every((part, i) => part === arranged[i])) return
  arranged = from
  const added = Object.values(changes).filter((change) => change.on).sort((a, b) => b.madeAt - a.madeAt)
  const tracks = [...added.map((change) => change.track), ...songs.filter((song) => !changes[song.id])]
  likes.set(vipFromLibrary ? matchVip(tracks, matcher?.find ?? (() => undefined)) : { tracks, fromLibrary: NONE })
}

let preparing: Track[] | null = null
async function prepareMatcher(): Promise<void> {
  const { songs } = library.get()
  if (matcher?.library === songs || preparing === songs) return
  preparing = songs
  const { simplified } = await import('../library/simplified').catch(() => ({ simplified: (text: string) => text }))
  // The library may have changed again meanwhile.
  if (preparing !== songs) return
  matcher = { library: songs, find: createMatcher(songs, simplified) }
  arrange()
}

for (const store of [netease, settings, library]) store.subscribe(arrange)

/** A list as it shows and plays. */
export function useNeteaseSongs(source: NeteaseSource): MatchedList {
  const liked = useStore(likes)
  const tracks = useStore(netease, (n) => n.lists[source].songs)
  return source === 'likes' ? liked : { tracks, fromLibrary: NONE }
}

// ---- Playing ----

/** Asks NetEase for the song's address, which changes and soon stops working. */
export async function findStream(track: Track): Promise<NeteaseStream> {
  if (!netease.get().signedIn) throw new ApiError('netease_signed_out', '请先登录云音乐')
  const mine = generation
  try {
    const stream = await neteaseApi.stream(track, track.netease!.source)
    const others = [...netease.get().trials].filter((id) => id !== track.id)
    netease.patch({ trials: new Set(stream.trial ? [...others, track.id] : others) })
    return stream
  } catch (error) {
    if (mine === generation) heed(error)
    throw error
  }
}

/** For a song that was to play without a login, say from a queue kept since. */
export function askToSignIn(): void {
  if (!netease.get().signedIn && !netease.get().notice) netease.patch({ notice: '播放云音乐的歌曲需要先扫码登录。' })
}
