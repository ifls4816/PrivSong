import { useEffect, useRef } from 'react'
import type { Track } from '../../shared/types'
import { currentLine } from '../lyrics/lrc'
import { useLyrics } from '../lyrics/useLyrics'
import { player } from '../player/player'
import { useStore } from '../state/store'
import { Button, Spinner } from '../ui/controls'

/** A little early, so a line lights up as it's sung rather than after the next tick. */
const LEAD = 250
/** After scrolling by hand the lyrics stay put this long. */
const HANDS_OFF = 4_000

export function LyricsPanel({ track }: { track: Track }) {
  const lyrics = useLyrics(track)
  const lines = lyrics.value ?? []
  const active = useStore(player.position, (position) => currentLine(lines, position + LEAD))
  const view = useRef<HTMLDivElement>(null)
  const touchedAt = useRef(0)

  useEffect(() => {
    const box = view.current
    const line = box?.querySelector<HTMLElement>('[aria-current]')
    if (!box || !line || Date.now() - touchedAt.current < HANDS_OFF) return
    // Not scrollIntoView, which would also move whatever the panel itself is in.
    box.scrollTo({
      top: line.offsetTop - box.clientHeight * 0.4 + line.offsetHeight / 2,
      behavior: window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth',
    })
  }, [active, lines.length])

  if (lyrics.error) return <div className="panel-note"><p>歌词加载失败</p><Button onClick={lyrics.reload}>重试</Button></div>
  if (!lyrics.value) return <div className="panel-note"><Spinner label="正在载入歌词" /></div>
  if (!lines.length) return <div className="panel-note"><p>暂无歌词</p></div>

  const timed = lines[0]!.time !== null
  const touch = () => { touchedAt.current = Date.now() }
  const jump = (time: number) => {
    touchedAt.current = 0
    player.seek(time)
    if (!player.state.get().playing) player.resume()
  }
  return (
    <div ref={view} className="lyrics" data-timed={timed || undefined} aria-label="歌词" role="region" tabIndex={-1} onWheel={touch} onTouchMove={touch}>
      {lines.map((line, i) => line.time === null ? <p key={i}>{line.text}</p> : (
        <button key={i} type="button" aria-current={i === active || undefined} onClick={() => jump(line.time!)}>{line.text}</button>
      ))}
    </div>
  )
}
