import { albumKey, artistLine, qualityTag } from '../library/models'
import { player } from '../player/player'
import { currentEntry } from '../player/queue'
import { openPlaying, paths } from '../router'
import { library } from '../state/library'
import { useStore } from '../state/store'
import { panels } from '../state/ui'
import { IconButton, Link } from '../ui/controls'
import { Cover } from '../ui/Cover'
import { Badges, HeartButton } from '../ui/songs'
import { PlayPause, Seek, SleepButton, Transport, Volume } from './controls'

const useCurrent = () => useStore(player.state, (s) => currentEntry(s.queue)?.track)

/** Along the bottom of a wide window. */
export function PlayerBar() {
  const track = useCurrent()
  const queueOpen = useStore(panels, (p) => p.queueOpen)
  const known = useStore(library, (l) => (track ? l.byId.has(track.id) && !l.chapterIds.has(track.id) : false))
  return (
    <section className="player-bar" aria-label="播放控制">
      <div className="player-song">
        {track && (
          <>
            <button type="button" className="player-cover" aria-label="打开播放页" title="打开播放页" onClick={openPlaying}><Cover cover={track.cover} size={52} /></button>
            <div className="player-text">
              <div className="ellipsis player-title" title={track.title}>{track.title}</div>
              <div className="ellipsis muted"><Badges track={track} />{known ? <Link to={paths.album(albumKey(track))} title="查看专辑">{artistLine(track)}</Link> : artistLine(track)}</div>
            </div>
            {(known || track.netease) && <HeartButton track={track} size={18} />}
          </>
        )}
      </div>
      <div className="player-middle" inert={!track}>
        <Transport size="bar" />
        <Seek />
      </div>
      <div className="player-extras">
        {track && <span className="tag">{qualityTag(track)}</span>}
        <IconButton icon="lyrics" size={18} label="歌词" disabled={!track} onClick={() => { panels.patch({ playing: 'lyrics' }); openPlaying() }} />
        <IconButton icon="queue" size={18} label="播放队列" active={queueOpen} onClick={() => panels.patch({ queueOpen: !queueOpen })} />
        <SleepButton />
        <Volume />
      </div>
    </section>
  )
}

/** Over the tab bar of a phone. */
export function MiniPlayer() {
  const track = useCurrent()
  const progress = useStore(player.position, (p) => Math.round((p / Math.max(player.state.get().duration, 1)) * 200) / 200)
  if (!track) return null
  return (
    <section className="mini-player" aria-label="播放控制">
      <button type="button" className="mini-song" aria-label={`打开播放页：${track.title}`} onClick={openPlaying}>
        <Cover cover={track.cover} size={44} />
        <span className="player-text">
          <span className="ellipsis player-title">{track.title}</span>
          <span className="ellipsis muted"><Badges track={track} />{artistLine(track)}</span>
        </span>
      </button>
      <PlayPause size={20} className="bare" />
      <IconButton icon="next" size={22} filled label="下一首" onClick={() => player.next()} />
      <div className="mini-progress" style={{ transform: `scaleX(${Math.min(progress, 1)})` }} />
    </section>
  )
}
