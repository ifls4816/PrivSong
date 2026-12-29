import type { NeteaseSource } from '../../shared/types'

export const NETEASE_LISTS: Record<NeteaseSource, { title: string; about: string; empty: string }> = {
  daily: { title: '每日推荐', about: ' · 每天 6:00 更新', empty: '云音乐这次没有返回歌曲' },
  radar: { title: '私人雷达', about: ' · 按你的口味推荐', empty: '云音乐这次没有返回歌曲' },
  likes: { title: '我喜欢的', about: '', empty: '还没有红心歌曲' },
}

export const NETEASE_SOURCES = Object.keys(NETEASE_LISTS) as NeteaseSource[]

const HOUR = 3_600_000

/**
 * The stretch of time a list fetched at `now` is good for; once another has begun it's fetched again.
 * 每日推荐 changes at 06:00 in Beijing. NetEase doesn't say when 私人雷达 does, so it's looked at after
 * midnight and after 06:00. 我喜欢的 only changes with a like, and those made here show by themselves.
 */
export function refreshPeriod(source: NeteaseSource, now: number): string {
  const beijing = new Date(now + 8 * HOUR).toISOString()
  if (source === 'daily') return new Date(now + 2 * HOUR).toISOString().slice(0, 10)
  return source === 'radar' ? `${beijing.slice(0, 10)} ${beijing.slice(11, 13) < '06' ? '00:00' : '06:00'}` : ''
}

export function greeting(hour: number): string {
  if (hour >= 5 && hour < 11) return '早上好'
  if (hour >= 11 && hour < 13) return '中午好'
  return hour >= 13 && hour < 18 ? '下午好' : '晚上好'
}
