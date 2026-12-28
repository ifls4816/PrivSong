import { useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import { artistLine } from '../library/models'
import { player } from '../player/player'
import type { Entry } from '../player/queue'
import { useStore } from '../state/store'
import { Button, IconButton } from '../ui/controls'
import { Cover } from '../ui/Cover'
import { ConfirmDialog, openDialog } from '../ui/Dialog'
import { openMenu } from '../ui/Menu'
import { PlayingBars } from '../ui/songs'
import { ScrollContext, VirtualRows } from '../ui/VirtualRows'

const ROW = 56
/** How near an edge a dragged song has to be for the list to scroll. */
const EDGE = 48

const confirmClear = (): void => openDialog(
  <ConfirmDialog title="清空待播？" confirm="清空" onConfirm={() => player.clearUpcoming()}>当前曲目会继续播放，后面的待播曲目将从队列移除。</ConfirmDialog>,
)

interface Drag { key: number; from: number; target: number }

export function QueuePanel() {
  const { entries, index } = useStore(player.state, (s) => s.queue)
  const playing = useStore(player.state, (s) => s.playing)
  const scroller = useRef<HTMLDivElement>(null)
  const pointer = useRef(0)
  /** Whether the last press of a handle moved anything; if not, it was a tap. */
  const moved = useRef(false)
  const [drag, setDrag] = useState<Drag | null>(null)

  useLayoutEffect(() => {
    // The song before the current one stays in view, to show that there is one.
    if (scroller.current) scroller.current.scrollTop = Math.max(0, index - 1) * ROW
  }, [index])

  const targetAt = (y: number): number => {
    const box = scroller.current!
    const row = Math.floor((y - box.getBoundingClientRect().top + box.scrollTop) / ROW)
    return Math.min(Math.max(row, index + 1), entries.length - 1)
  }

  const dragging = drag !== null
  useEffect(() => {
    if (!dragging) return
    let frame = 0
    const scroll = () => {
      const box = scroller.current!
      const { top, bottom } = box.getBoundingClientRect()
      const by = pointer.current > bottom - EDGE ? 8 : pointer.current < top + EDGE ? -8 : 0
      if (by) {
        box.scrollTop += by
        setDrag((d) => d && { ...d, target: targetAt(pointer.current) })
      }
      frame = requestAnimationFrame(scroll)
    }
    frame = requestAnimationFrame(scroll)
    return () => cancelAnimationFrame(frame)
    // eslint-disable-next-line react-hooks/exhaustive-deps -- runs for as long as a drag does; the queue can't change under it.
  }, [dragging])

  const start = (event: PointerEvent<HTMLElement>, { key }: Entry, at: number) => {
    if (event.button !== 0) return
    event.currentTarget.setPointerCapture(event.pointerId)
    pointer.current = event.clientY
    moved.current = false
    setDrag({ key, from: at, target: at })
  }
  const move = (event: PointerEvent<HTMLElement>) => {
    if (!drag) return
    pointer.current = event.clientY
    const target = targetAt(event.clientY)
    if (target === drag.target) return
    moved.current = true
    setDrag({ ...drag, target })
  }
  const drop = () => {
    if (drag && drag.target !== drag.from) player.moveEntry(drag.key, drag.target)
    setDrag(null)
  }
  const nudge = (event: KeyboardEvent, { key }: Entry, at: number) => {
    const by = { ArrowUp: -1, ArrowDown: 1 }[event.key]
    if (!by) return
    event.preventDefault()
    event.stopPropagation()
    player.moveEntry(key, at + by)
  }

  /** Rows make way for the one being dragged. */
  const shift = (at: number): string | undefined => {
    if (!drag || at === drag.from) return undefined
    if (at > drag.from && at <= drag.target) return `translateY(${-ROW}px)`
    return at < drag.from && at >= drag.target ? `translateY(${ROW}px)` : undefined
  }

  return (
    <div className="queue">
      <header>
        <h2>播放队列 · {entries.length}</h2>
        {index >= 0 && index < entries.length - 1 && <Button look="plain" onClick={confirmClear}>清空待播</Button>}
      </header>
      <div ref={scroller} className="queue-scroll" data-dragging={dragging || undefined}>
        {!entries.length && <div className="panel-note"><p>队列里还没有歌曲</p></div>}
        <ScrollContext value={scroller}>
          <VirtualRows count={entries.length} rowHeight={ROW} label="播放队列" keyOf={(i) => entries[i]!.key} render={(i) => {
            const entry = entries[i]!
            const { track } = entry
            const isCurrent = i === index
            const upcoming = i > index
            const isDragged = drag?.from === i
            return (
              <div className="queue-row" data-current={isCurrent || undefined} data-played={i < index || undefined} data-dragged={isDragged || undefined}
                style={{ transform: isDragged ? `translateY(${(drag.target - drag.from) * ROW}px)` : shift(i) }}>
                <button type="button" className="queue-song" aria-current={isCurrent || undefined}
                  onClick={() => (isCurrent ? player.toggle() : player.playEntry(entry.key))}>
                  <span className="song-lead"><Cover cover={track.cover} size={40} />{isCurrent && <PlayingBars moving={playing} />}</span>
                  <span className="song-text">
                    <span className="song-title">{track.title}</span>
                    <span className="song-detail">{artistLine(track)}</span>
                  </span>
                </button>
                {!isCurrent && <IconButton icon="close" size={16} label={`移出队列：${track.title}`} onClick={() => player.removeEntry(entry.key)} />}
                {upcoming && (
                  <IconButton icon="grip" size={18} className="grip" label={`调整待播顺序：${track.title}`}
                    onPointerDown={(event) => start(event, entry, i)} onPointerMove={move} onPointerUp={drop} onPointerCancel={() => setDrag(null)}
                    onKeyDown={(event) => nudge(event, entry, i)}
                    onClick={(event) => {
                      if (event.detail !== 0 && moved.current) return
                      openMenu(event, track.title, [
                        { label: '上移', icon: 'up', disabled: i === index + 1, action: () => player.moveEntry(entry.key, i - 1) },
                        { label: '下移', icon: 'downArrow', disabled: i === entries.length - 1, action: () => player.moveEntry(entry.key, i + 1) },
                      ])
                    }} />
                )}
              </div>
            )
          }} />
        </ScrollContext>
      </div>
    </div>
  )
}

/** The queue beside the pages, for a wide window. */
export const QueueDrawer = () => <aside className="queue-drawer" aria-label="播放队列"><QueuePanel /></aside>
