import { useEffect, useRef, type PointerEvent, type RefObject } from 'react'
import type { Track } from '../../shared/types'
import { coverUrl } from '../library/covers'
import { albumKey, artistLine, qualityTag } from '../library/models'
import { player } from '../player/player'
import { currentEntry } from '../player/queue'
import { closePlaying, leavePlayingFor, paths, useRoute } from '../router'
import { library } from '../state/library'
import { useStore } from '../state/store'
import { panels, type Panel } from '../state/ui'
import { IconButton } from '../ui/controls'
import { Cover } from '../ui/Cover'
import { usePhone, usePresence } from '../ui/hooks'
import { openMenu } from '../ui/Menu'
import { Badges, HeartButton, songMenu } from '../ui/songs'
import { Seek, SleepButton, Transport, Volume } from './controls'
import { LyricsPanel } from './LyricsPanel'
import { QueuePanel } from './QueuePanel'

/** Longer than the sheet's transition in styles/player.css. */
const LEAVE = 360
/** How far down the sheet has to be pulled to close. */
const PULL = 110

/** The player page: a sheet over everything, always dark, lit by the cover. */
export function NowPlaying() {
  const { playing } = useRoute()
  const track = useStore(player.state, (s) => currentEntry(s.queue)?.track)
  const { mounted, shown } = usePresence(playing && track !== undefined, LEAVE)

  // The address may say it's open when there's nothing to show, after a reload with no queue.
  useEffect(() => { if (playing && !track && !library.get().refreshing) closePlaying() }, [playing, track])

  return mounted && track ? <Sheet track={track} shown={shown} /> : null
}

function Sheet({ track, shown }: { track: Track; shown: boolean }) {
  const phone = usePhone()
  const chosen = useStore(panels, (p) => p.playing)
  // Beside the cover there's always room for one of the two; on a phone they take its place.
  const panel: Panel = !phone && chosen === 'cover' ? 'lyrics' : chosen
  const sheet = useRef<HTMLDivElement>(null)
  const pull = usePullDown((by) => pullSheet(sheet, by))
  const known = useStore(library, (l) => l.byId.has(track.id) && !l.chapterIds.has(track.id))
  const isSong = useStore(library, (l) => !l.chapterIds.has(track.id))

  useEffect(() => {
    if (shown) sheet.current?.focus({ preventScroll: true })
  }, [shown])

  const toggle = (next: Panel) => panels.patch({ playing: phone && panel === next ? 'cover' : next })
  const album = track.album && (known
    ? <button type="button" onClick={() => leavePlayingFor(paths.album(albumKey(track)))}>{track.album}</button>
    : <span>{track.album}</span>)

  return (
    <div ref={sheet} className="playing" role="dialog" aria-modal="true" aria-label="正在播放" tabIndex={-1} data-shown={shown || undefined} data-panel={panel} data-phone={phone || undefined}>
      <Backdrop cover={track.cover} />
      <header className="playing-top" {...pull}>
        <IconButton icon="down" size={26} label="收起" onClick={closePlaying} />
        <span className="playing-grabber" />
        <IconButton icon="more" size={22} label="更多操作" onClick={(event) => openMenu(event, track.title, songMenu(track))} />
      </header>
      <div className="playing-main">
        <section className="playing-song" aria-label="歌曲">
          <div className="playing-cover" {...(phone ? pull : {})}><Cover cover={track.cover} size={panel === 'cover' || !phone ? 420 : 64} /></div>
          <div className="playing-title">
            <div>
              <h1 className="ellipsis" title={track.title}>{track.title}</h1>
              <p className="ellipsis">
                <Badges track={track} />
                {known ? <button type="button" onClick={() => leavePlayingFor(paths.artist(track.artists[0] ?? '未知艺人'))}>{artistLine(track)}</button> : artistLine(track)}
                {!phone && album && <> · {album}</>}
              </p>
            </div>
            {isSong && <HeartButton track={track} size={24} />}
          </div>
          {phone && panel !== 'cover' && <div className="playing-panel">{panel === 'lyrics' ? <LyricsPanel track={track} /> : <QueuePanel />}</div>}
          <Seek note={qualityTag(track)} />
          <Transport size="large" />
          <div className="playing-extras">
            {phone && <IconButton icon="lyrics" size={22} label="歌词" active={panel === 'lyrics'} onClick={() => toggle('lyrics')} />}
            <SleepButton size={phone ? 22 : 20} />
            {phone ? <IconButton icon="queue" size={22} label="播放队列" active={panel === 'queue'} onClick={() => toggle('queue')} /> : <Volume />}
          </div>
        </section>
        {!phone && (
          <div className="playing-side">
            <div className="segments" role="group" aria-label="显示">
              <button type="button" aria-pressed={panel === 'lyrics'} onClick={() => toggle('lyrics')}>歌词</button>
              <button type="button" aria-pressed={panel === 'queue'} onClick={() => toggle('queue')}>播放队列</button>
            </div>
            <div className="playing-panel">{panel === 'lyrics' ? <LyricsPanel track={track} /> : <QueuePanel />}</div>
          </div>
        )}
      </div>
    </div>
  )
}

/** The cover, small and far out of focus: a wash of its colours for little work. */
function Backdrop({ cover }: { cover: string | undefined }) {
  const url = coverUrl(cover, 96)
  return <div className="playing-backdrop" aria-hidden="true">{url && <img key={url} src={url} alt="" />}</div>
}

/** Null lets the sheet go back to where its stylesheet wants it. */
function pullSheet(sheet: RefObject<HTMLDivElement | null>, by: number | null): void {
  const style = sheet.current?.style
  if (!style) return
  style.transition = by === null ? '' : 'none'
  style.transform = by === null ? '' : `translateY(${by}px)`
}

/** Follows a finger pulling the sheet down, and closes it when pulled far enough. */
function usePullDown(move: (by: number | null) => void) {
  const start = useRef<number | null>(null)
  const end = (event: PointerEvent) => {
    if (start.current === null) return
    const far = event.type === 'pointerup' && event.clientY - start.current > PULL
    start.current = null
    move(null)
    if (far) closePlaying()
  }
  return {
    onPointerDown: (event: PointerEvent) => {
      if (event.pointerType === 'mouse' || (event.target as Element).closest('button')) return
      event.currentTarget.setPointerCapture(event.pointerId)
      start.current = event.clientY
    },
    onPointerMove: (event: PointerEvent) => { if (start.current !== null) move(Math.max(0, event.clientY - start.current)) },
    onPointerUp: end,
    onPointerCancel: end,
  }
}
