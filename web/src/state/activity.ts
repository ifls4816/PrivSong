import { useMemo } from 'react'
import type { Progress } from '../../shared/types'
import { readLocal, writeLocal } from './storage'
import { Store, useStore } from './store'

interface Play { id: string; at: number }

/** What this browser remembers of one account's listening. */
interface Activity {
  searches: string[]
  /** Songs played here; the ones the server's list doesn't have yet lead 最近播放. */
  plays: Play[]
  progress: Record<string, Progress>
}

const EMPTY: Activity = { searches: [], plays: [], progress: {} }

export const activity = new Store<Activity>(EMPTY)
let account: string | null = null

export function openActivity(accountId: string | null): void {
  account = accountId
  activity.set(accountId ? { ...EMPTY, ...readLocal<Partial<Activity>>(`activity.${accountId}`, {}) } : EMPTY)
}

function change(patch: Partial<Activity>): void {
  activity.patch(patch)
  if (account) writeLocal(`activity.${account}`, activity.get())
}

const sameText = (a: string, b: string): boolean => a.toLowerCase() === b.toLowerCase()

export function recordSearch(raw: string): void {
  const term = raw.trim()
  if (term) change({ searches: [term, ...activity.get().searches.filter((s) => !sameText(s, term)).slice(0, 19)] })
}

export const forgetSearch = (term: string): void => change({ searches: activity.get().searches.filter((s) => s !== term) })
export const forgetSearches = (): void => change({ searches: [] })

export const recordPlay = (id: string): void =>
  change({ plays: [{ id, at: Date.now() }, ...activity.get().plays.filter((play) => play.id !== id).slice(0, 99)] })

/** Drops the plays from before `time`, which the server has had the time to count. */
export const settlePlays = (time: number): void => change({ plays: activity.get().plays.filter((play) => play.at >= time) })

export function recordProgress(id: string, progress: Progress): void {
  change({ progress: { ...activity.get().progress, [id]: progress } })
}

/** Played here since the last refresh, then the server's own list. */
export function useRecentIds(fromServer: string[]): string[] {
  const plays = useStore(activity, (a) => a.plays)
  return useMemo(() => [...new Set([...plays.map((play) => play.id), ...fromServer])].slice(0, 100), [plays, fromServer])
}
