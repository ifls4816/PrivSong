import { useEffect, useState, useSyncExternalStore } from 'react'

export function useMedia(query: string): boolean {
  return useSyncExternalStore((notify) => {
    const list = window.matchMedia(query)
    list.addEventListener('change', notify)
    return () => list.removeEventListener('change', notify)
  }, () => window.matchMedia(query).matches)
}

/** Keep in step with the media queries in styles/layout.css. */
export const usePhone = (): boolean => useMedia('(max-width: 719px)')

/** Keeps something on the page for as long as its way out takes. */
export function usePresence(open: boolean, duration: number): { mounted: boolean; shown: boolean } {
  const [mounted, setMounted] = useState(open)
  const [shown, setShown] = useState(open)
  if (open && !mounted) setMounted(true)
  useEffect(() => {
    if (open) {
      // A frame at the starting place, for the transition to have something to start from.
      let frame = requestAnimationFrame(() => { frame = requestAnimationFrame(() => setShown(true)) })
      return () => cancelAnimationFrame(frame)
    }
    const hide = requestAnimationFrame(() => setShown(false))
    const timer = setTimeout(() => setMounted(false), duration)
    return () => { cancelAnimationFrame(hide); clearTimeout(timer) }
  }, [open, duration])
  return { mounted, shown }
}

export type Loaded<T> = { value: T; error: null } | { value: null; error: string | null }

/**
 * What `load` brings for `key`. With a cached value to begin with, that shows until the answer
 * comes, and stays if none does.
 */
export function useLoaded<T>(key: string, load: () => Promise<T>, cached?: T): Loaded<T> & { reload: () => void } {
  const [state, setState] = useState<{ key: string; attempt: number; value: T | null; error: string | null }>({ key, attempt: 0, value: cached ?? null, error: null })
  if (state.key !== key) setState({ key, attempt: 0, value: cached ?? null, error: null })
  const { attempt } = state
  useEffect(() => {
    let current = true
    load().then(
      (value) => { if (current) setState((s) => ({ ...s, value, error: null })) },
      (error: unknown) => { if (current) setState((s) => ({ ...s, error: error instanceof Error ? error.message : '载入失败' })) },
    )
    return () => { current = false }
    // eslint-disable-next-line react-hooks/exhaustive-deps -- `load` is a new function each time; the key says when it differs.
  }, [key, attempt])
  const reload = () => setState((s) => ({ ...s, attempt: s.attempt + 1, error: null }))
  return state.value !== null ? { value: state.value, error: null, reload } : { value: null, error: state.error, reload }
}
