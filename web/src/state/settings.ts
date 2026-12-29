import { QUALITIES, type Quality } from '../player/streams'
import { readLocal, writeLocal } from './storage'
import { Store } from './store'

export type Theme = 'system' | 'light' | 'dark'

export interface Settings {
  quality: Quality
  theme: Theme
  volume: number
  muted: boolean
  /** NetEase's VIP songs in 我喜欢的 play from the library. */
  vipFromLibrary: boolean
}

const saved = readLocal<Partial<Settings>>('settings', {})

export const settings = new Store<Settings>({
  quality: QUALITIES.some((q) => q.id === saved.quality) ? saved.quality! : 'lossless',
  theme: saved.theme === 'light' || saved.theme === 'dark' ? saved.theme : 'system',
  volume: typeof saved.volume === 'number' ? Math.min(Math.max(saved.volume, 0), 1) : 1,
  muted: saved.muted === true,
  vipFromLibrary: saved.vipFromLibrary === true,
})

settings.subscribe(() => {
  writeLocal('settings', settings.get())
  applyTheme()
})

/** public/theme.js does the same before the page is first drawn. */
function applyTheme(): void {
  const { theme } = settings.get()
  if (theme === 'system') delete document.documentElement.dataset.theme
  else document.documentElement.dataset.theme = theme
}
