import { Store } from './store'

export interface Toast { id: number; text: string }

export const toasts = new Store<Toast[]>([])

let nextId = 1
export function showToast(text: string): void {
  const toast = { id: nextId++, text }
  toasts.set([...toasts.get().slice(-2), toast])
  setTimeout(() => toasts.set(toasts.get().filter((t) => t !== toast)), 3_500)
}

export type Panel = 'lyrics' | 'queue' | 'cover'

/** What the player page shows beside the cover, and whether the queue is open beside the pages. */
export const panels = new Store<{ playing: Panel; queueOpen: boolean }>({ playing: 'lyrics', queueOpen: false })
