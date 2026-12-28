import { useRef, useSyncExternalStore } from 'react'

/** A value the UI observes. Small on purpose: everything here is replaced, never changed in place. */
export class Store<T> {
  private readonly listeners = new Set<() => void>()

  constructor(private value: T) {}

  get = (): T => this.value

  set(next: T): void {
    if (Object.is(next, this.value)) return
    this.value = next
    for (const listener of [...this.listeners]) listener()
  }

  patch(change: Partial<T>): void {
    this.set({ ...this.value, ...change })
  }

  subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener)
    return () => this.listeners.delete(listener)
  }
}

export function useStore<T>(store: Store<T>): T
export function useStore<T, S>(store: Store<T>, select: (value: T) => S): S
export function useStore<T, S>(store: Store<T>, select?: (value: T) => S): T | S {
  // The last selection is kept while it's equal, so a selector may build a small tuple or object.
  const last = useRef<{ value: S } | null>(null)
  return useSyncExternalStore(store.subscribe, () => {
    if (!select) return store.get()
    const value = select(store.get())
    if (last.current && isSame(last.current.value, value)) return last.current.value
    last.current = { value }
    return value
  })
}

function isSame(a: unknown, b: unknown): boolean {
  if (Object.is(a, b)) return true
  if (!Array.isArray(a) || !Array.isArray(b)) return false
  return a.length === b.length && a.every((item, i) => Object.is(item, b[i]))
}
