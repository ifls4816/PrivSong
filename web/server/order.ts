import type { Track } from '../shared/types'

/** Han characters sort by pinyin, as in the other clients; numbers by value, so 第2章 comes before 第10章. */
const collator = new Intl.Collator('zh-CN-u-co-pinyin', { sensitivity: 'base', numeric: true })

export const byTitle = (a: Track, b: Track): number => collator.compare(a.title, b.title)
export const byName = (a: { name: string }, b: { name: string }): number => collator.compare(a.name, b.name)

export function distinctBy<T>(items: T[], key: (item: T) => string): T[] {
  const seen = new Set<string>()
  return items.filter((item) => !seen.has(key(item)) && seen.add(key(item)))
}
