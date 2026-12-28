import type { Progress, Track } from '../../shared/types'
import { clockText } from './models'

const MINIMUM_RESUME = 5_000

/** What playing a chapter to `position` leaves behind. The last few seconds count as having finished it. */
export function progressFromPlayback(position: number, duration: number, ended: boolean, now: number): Progress {
  const at = Math.max(0, duration > 0 ? Math.min(position, duration) : position)
  const finished = ended || (duration > 0 && at >= Math.max(duration - 10_000, duration * 0.98))
  return { position: finished && duration > 0 ? duration : at, duration, updatedAt: now, finished }
}

export function resumePosition(progress: Progress | undefined, chapter: Track): number {
  if (!progress || progress.finished || progress.position <= MINIMUM_RESUME) return 0
  const duration = Math.max(progress.duration, chapter.duration)
  return duration > 0 && progress.position >= Math.max(duration - 30_000, duration * 0.98) ? 0 : progress.position
}

export function progressLabel(progress: Progress | undefined): string | null {
  if (progress?.finished) return '已听完'
  return progress && progress.position > MINIMUM_RESUME ? `上次 ${clockText(progress.position)}` : null
}

export interface Listening {
  chapters: (Progress | undefined)[]
  finished: boolean
  /** The chapter to go on with, or null for a book not begun. */
  index: number | null
  action: string
}

/**
 * Where a book was left, from this browser's positions and the server's, whichever is newer. The
 * chapter playing here right now goes by its own position.
 */
export function listeningState(
  chapters: Track[], local: Record<string, Progress>, server: Record<string, Progress>, playingId?: string,
): Listening {
  const known = chapters.map((chapter) => {
    const mine = local[chapter.id]
    const theirs = server[chapter.id] ?? chapter.progress
    return mine && (chapter.id === playingId || !theirs || mine.updatedAt >= theirs.updatedAt) ? mine : theirs
  })
  let begun = -1
  let lastFinished = -1
  known.forEach((progress, i) => {
    if (!progress) return
    if (progress.finished) lastFinished = i
    else if (begun < 0 || progress.updatedAt > known[begun]!.updatedAt) begun = i
  })
  const finished = begun < 0 && lastFinished >= 0 && lastFinished === chapters.length - 1
  const index = begun >= 0 ? begun : lastFinished >= 0 ? Math.min(lastFinished + 1, chapters.length - 1) : null
  return { chapters: known, finished, index, action: finished ? '从头播放' : index === null ? '开始收听' : '继续收听' }
}
