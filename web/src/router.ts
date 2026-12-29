import { useLayoutEffect, useRef, type RefObject } from 'react'
import { Store, useStore } from './state/store'

export interface Route {
  path: string
  query: URLSearchParams
  /** The player page is open over this one. It has an address too, so the back button closes it. */
  playing: boolean
  /** Tells one visit of a page from another, for the scroll position. */
  key: string
}

const PLAYING = '#playing'

function readRoute(): Route {
  const { pathname, search, hash } = window.location
  return {
    path: pathname, query: new URLSearchParams(search), playing: hash === PLAYING,
    key: (history.state as { key?: string } | null)?.key ?? 'first',
  }
}

export const route = new Store<Route>(readRoute())
export const useRoute = (): Route => useStore(route)

let visits = 0
const scrolls = new Map<string, number>()
let scroller: HTMLElement | null = null

const rememberScroll = (): void => { if (scroller) scrolls.set(route.get().key, scroller.scrollTop) }

window.addEventListener('popstate', () => {
  rememberScroll()
  route.set(readRoute())
})

export function navigate(to: string, { replace = false } = {}): void {
  rememberScroll()
  if (replace) history.replaceState({ ...history.state, key: route.get().key }, '', to)
  else history.pushState({ key: `${Date.now()}.${++visits}`, inside: true }, '', to)
  route.set(readRoute())
}

/** Back within the app; from a page opened directly, to the first one. */
export function goBack(): void {
  if ((history.state as { inside?: boolean } | null)?.inside) history.back()
  else navigate('/', { replace: true })
}

export function openPlaying(): void {
  const { key, playing } = route.get()
  if (playing) return
  history.pushState({ key, inside: true }, '', PLAYING)
  route.set(readRoute())
}

export function closePlaying(): void {
  if (!route.get().playing) return
  if ((history.state as { inside?: boolean } | null)?.inside) history.back()
  else {
    history.replaceState(history.state, '', window.location.pathname + window.location.search)
    route.set(readRoute())
  }
}

/** From the player page to another, which takes its place in the history. */
export function leavePlayingFor(to: string): void {
  history.replaceState({ key: `${Date.now()}.${++visits}`, inside: true }, '', to)
  route.set(readRoute())
}

/** For what's shown both on the player page and elsewhere. */
export const goTo = (to: string): void => (route.get().playing ? leavePlayingFor(to) : navigate(to))

/** Puts each page back where it was scrolled to when it was left, and a new one at its top. */
export function useScrollMemory(element: RefObject<HTMLElement | null>): void {
  const { key } = useRoute()
  const shown = useRef<string | null>(null)
  useLayoutEffect(() => {
    scroller = element.current
    if (scroller && shown.current !== key) scroller.scrollTop = scrolls.get(key) ?? 0
    shown.current = key
  }, [element, key])
}

export const paths = {
  album: (id: string) => `/album/${encodeURIComponent(id)}`,
  artist: (name: string) => `/artist/${encodeURIComponent(name)}`,
  playlist: (id: string) => `/playlist/${encodeURIComponent(id)}`,
  editPlaylist: (id: string) => `/playlist/${encodeURIComponent(id)}/edit`,
  audiobook: (id: string) => `/audiobook/${encodeURIComponent(id)}`,
  folder: (parents: { id: string; name: string }[]) => (parents.length ? `/folders?path=${encodeURIComponent(JSON.stringify(parents.map((p) => [p.id, p.name])))}` : '/folders'),
}
