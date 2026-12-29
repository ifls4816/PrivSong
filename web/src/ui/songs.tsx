import type { MouseEvent, ReactNode } from 'react'
import type { Track } from '../../shared/types'
import { albumKey, artistLine, clockText, qualityTag, subtitle } from '../library/models'
import { currentEntry } from '../player/queue'
import { player } from '../player/player'
import { goTo, paths } from '../router'
import { library } from '../state/library'
import { isLiked, netease, toggleLike, useLiked } from '../state/netease'
import { useStore } from '../state/store'
import { IconButton } from './controls'
import { Cover } from './Cover'
import { openDialog } from './Dialog'
import { usePhone } from './hooks'
import { Icon } from './Icon'
import { openMenu, type MenuItem } from './Menu'
import { AddToPlaylist } from './playlists'
import { VirtualRows } from './VirtualRows'

/** What can be done with a song, the same everywhere it's listed. */
export function songMenu(track: Track, extra: MenuItem[] = []): MenuItem[] {
  const { chapterIds, byId } = library.get()
  const isChapter = chapterIds.has(track.id)
  const items: MenuItem[] = track.unavailable ? [] : [
    { label: '下一首播放', icon: 'playNext', action: () => player.enqueue([track], 'next') },
    { label: '加入播放队列', icon: 'playLast', action: () => player.enqueue([track], 'end') },
  ]
  if (!isChapter) {
    const liked = isLiked(track)
    // The server's playlists only take its own songs.
    if (!track.unavailable && !track.netease) items.push({ label: '加入歌单', icon: 'addTo', action: () => openDialog(<AddToPlaylist tracks={[track]} />) })
    items.push({ label: liked ? '取消喜欢' : '喜欢', icon: 'heart', action: () => void toggleLike(track) })
  }
  const known = byId.get(track.id)
  if (known && !isChapter) {
    items.push('separator', { label: '查看专辑', icon: 'album', action: () => goTo(paths.album(albumKey(known))) })
    for (const name of known.artists.slice(0, 3)) items.push({ label: known.artists.length > 1 ? `查看艺人：${name}` : '查看艺人', icon: 'person', action: () => goTo(paths.artist(name)) })
  }
  return extra.length ? [...items, ...(items.length ? ['separator' as const] : []), ...extra] : items
}

export function HeartButton({ track, size = 20 }: { track: Track; size?: number }) {
  const liked = useLiked(track)
  return (
    <IconButton icon="heart" size={size} filled={liked} active={liked} label={liked ? '取消喜欢' : '喜欢'} className="heart"
      onClick={(event) => { event.stopPropagation(); void toggleLike(track) }} />
  )
}

/** What there is to know of a song from NetEase before playing it, in front of its artist. */
export function Badges({ track, badge }: { track: Track; badge?: string }) {
  const trial = useStore(netease, (n) => n.trials.has(track.id))
  return [track.netease?.vip && 'VIP', trial && '试听', badge].map((text) => text && <span key={text} className="badge">{text}</span>)
}

/** Three bars that move while the song in this row plays. */
export const PlayingBars = ({ moving }: { moving: boolean }) => (
  <span className="bars" data-moving={moving || undefined} aria-hidden="true"><i /><i /><i /></span>
)

interface RowProps {
  track: Track
  onPlay: () => void
  /** Shown in place of the cover, as on an album. */
  number?: number
  detail?: string
  badge?: string
  menu?: MenuItem[]
}

export function SongRow({ track, onPlay, number, detail, badge, menu }: RowProps) {
  const isCurrent = useStore(player.state, (s) => currentEntry(s.queue)?.track.id === track.id)
  const playing = useStore(player.state, (s) => isCurrent && s.playing)
  const phone = usePhone()
  const showMenu = (event: MouseEvent<HTMLElement>) => openMenu(event, track.title, songMenu(track, menu))
  const tag = track.unavailable && !track.netease ? '文件不可用' : qualityTag(track)
  return (
    <div className="song" data-current={isCurrent || undefined} data-unavailable={track.unavailable} onContextMenu={showMenu}>
      <button type="button" className="song-main" onClick={onPlay} disabled={track.unavailable} aria-current={isCurrent || undefined}>
        <span className="song-lead">
          {number === undefined ? <Cover cover={track.cover} size={44} /> : <span className="song-number">{isCurrent ? '' : number}</span>}
          {isCurrent ? <PlayingBars moving={playing} /> : <span className="song-play"><Icon name="play" size={16} filled /></span>}
        </span>
        <span className="song-text">
          <span className="song-title">{track.title}</span>
          <span className="song-detail"><Badges track={track} badge={badge} />{detail ?? (phone ? subtitle(track) : artistLine(track))}</span>
        </span>
        {!phone && number === undefined && <span className="song-album">{track.album}</span>}
      </button>
      {!phone && !library.get().chapterIds.has(track.id) && <HeartButton track={track} size={17} />}
      <span className="song-meta">
        <span>{clockText(track.duration)}</span>
        {tag && <span className="tag">{tag}</span>}
      </span>
      <IconButton icon="more" label={`更多操作：${track.title}`} onClick={showMenu} />
    </div>
  )
}

interface ListProps {
  tracks: Track[]
  label: string
  /** Numbers in place of covers. */
  numbered?: boolean
  onPlay?: (index: number) => void
  detailOf?: (index: number) => string | undefined
  badgeOf?: (track: Track) => string | undefined
  menuOf?: (track: Track, index: number) => MenuItem[]
}

export function SongList({ tracks, label, numbered = false, onPlay = (i) => player.play(tracks, i), detailOf, badgeOf, menuOf }: ListProps) {
  return (
    <VirtualRows count={tracks.length} rowHeight={58} label={label} className="songs"
      render={(i) => {
        const track = tracks[i]!
        return <SongRow track={track} number={numbered ? track.track ?? i + 1 : undefined} detail={detailOf?.(i)} badge={badgeOf?.(track)} menu={menuOf?.(track, i)} onPlay={() => onPlay(i)} />
      }} />
  )
}

/** 播放 and 随机播放 over a list. */
export function PlayButtons({ tracks, children }: { tracks: Track[]; children?: ReactNode }) {
  const none = !tracks.some((track) => !track.unavailable)
  return (
    <div className="play-buttons">
      <button type="button" className="button filled" disabled={none} onClick={() => player.play(tracks.filter((t) => !t.unavailable))}><Icon name="play" size={18} filled />播放</button>
      <button type="button" className="button tonal" disabled={none} onClick={() => player.play(tracks, null, { shuffle: true })}><Icon name="shuffle" size={18} />随机播放</button>
      {children}
    </div>
  )
}
