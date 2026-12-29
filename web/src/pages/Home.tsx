import { useMemo } from 'react'
import type { Track } from '../../shared/types'
import { groupAlbums, artistLine } from '../library/models'
import { player } from '../player/player'
import { currentEntry } from '../player/queue'
import { navigate, paths } from '../router'
import { useRecentIds } from '../state/activity'
import { library, refreshLibrary, type Library } from '../state/library'
import { useStore } from '../state/store'
import { Button, EmptyState, IconButton } from '../ui/controls'
import { Card, Shelf } from '../ui/cards'
import { Cover } from '../ui/Cover'
import { usePhone } from '../ui/hooks'
import { openMenu } from '../ui/Menu'
import { newPlaylist, playlistMenu } from '../ui/playlists'
import { PlayingBars, songMenu } from '../ui/songs'
import { Page } from './Page'

const RECENTLY_ADDED = 50

const pick = (l: Library, ids: string[]): Track[] => ids.flatMap((id) => (l.chapterIds.has(id) ? [] : l.byId.get(id) ?? []))

export function useRecentlyPlayed(): Track[] {
  const l = useStore(library)
  const ids = useRecentIds(l.recentlyPlayed)
  return useMemo(() => pick(l, ids), [l, ids])
}

export const newest = (songs: Track[]): Track[] => songs.toSorted((a, b) => (b.addedAt ?? 0) - (a.addedAt ?? 0)).slice(0, RECENTLY_ADDED)

export function Home() {
  const l = useStore(library)
  const recent = useRecentlyPlayed()
  const phone = usePhone()
  const daily = useMemo(() => pick(l, l.daily?.ids ?? []), [l])
  const albums = useMemo(() => {
    // The new songs only say which albums; the cards show and open the whole ones.
    const order = new Map(newest(l.songs).map((song, i) => [song.id, i]))
    const place = (tracks: Track[]) => Math.min(...tracks.map((track) => order.get(track.id) ?? Infinity))
    return groupAlbums(newest(l.songs)).sort((a, b) => place(a.tracks) - place(b.tracks)).slice(0, 20)
  }, [l.songs])
  const isEmpty = !l.songs.length && !l.chapters.length

  return (
    <Page title="首页" actions={(
      <>
        {l.refreshing && !isEmpty && <span className="muted small">刷新中</span>}
        <IconButton icon="refresh" label="刷新" disabled={l.refreshing} className={l.refreshing ? 'turning' : ''} onClick={() => void refreshLibrary()} />
        {phone && <IconButton icon="settings" size={22} label="设置" onClick={() => navigate('/settings')} />}
      </>
    )}>
      {l.error && <p className="error banner" role="alert">刷新失败：{l.error}</p>}
      {isEmpty && (l.refreshing ? <HomeSkeleton /> : <EmptyState action={<Button onClick={() => void refreshLibrary()}>刷新</Button>}>资料库里还没有歌曲</EmptyState>)}

      {recent.length > 0 && (
        <Shelf title="最近播放" action="查看全部" to="/recent" rows={2}>
          {recent.slice(0, 12).map((track, i) => <RecentTile key={track.id} track={track} play={() => player.play(recent, i)} />)}
        </Shelf>
      )}
      {daily.length > 0 && (
        <Shelf title="每日推荐" action="全部播放" onAction={() => player.play(daily)}>
          {daily.slice(0, 30).map((track, i) => (
            <Card key={track.id} title={track.title} detail={artistLine(track)} cover={track.cover} play={() => player.play(daily, i)} menu={() => songMenu(track)} />
          ))}
        </Shelf>
      )}
      {albums.length > 0 && (
        <Shelf title="最近添加" action="查看全部" to="/added">
          {albums.map((album) => (
            <Card key={album.id} title={album.title} detail={album.artist} cover={album.tracks[0]?.cover} to={paths.album(album.id)}
              play={() => player.play(l.albums.find((a) => a.id === album.id)?.tracks ?? album.tracks)} />
          ))}
        </Shelf>
      )}
      {!isEmpty && (
        <Shelf title="我的歌单" action={l.playlists.length ? '管理' : undefined} to="/library/playlists">
          {l.playlists.map((playlist) => (
            <Card key={playlist.id} title={playlist.name} detail={playlist.count === undefined ? undefined : `${playlist.count} 首`} cover={playlist.cover} icon="queue"
              to={paths.playlist(playlist.id)} menu={() => playlistMenu(playlist)} />
          ))}
          {!l.playlists.length && <Button icon="plus" onClick={() => newPlaylist()}>新建歌单</Button>}
        </Shelf>
      )}
      {l.audiobooks.length > 0 && (
        <Shelf title="有声书" action={l.audiobooks.length > 6 ? '查看全部' : undefined} to="/library/audiobooks">
          {l.audiobooks.slice(0, 30).map((book) => (
            <Card key={book.id} title={book.title} detail={book.author} cover={book.chapters[0]?.cover} icon="book" to={paths.audiobook(book.id)} />
          ))}
        </Shelf>
      )}
    </Page>
  )
}

function RecentTile({ track, play }: { track: Track; play: () => void }) {
  const isCurrent = useStore(player.state, (s) => currentEntry(s.queue)?.track.id === track.id)
  const playing = useStore(player.state, (s) => isCurrent && s.playing)
  return (
    <button type="button" className="tile" onClick={isCurrent ? () => player.toggle() : play} onContextMenu={(event) => openMenu(event, track.title, songMenu(track))}>
      <Cover cover={track.cover} size={52} />
      <span className="song-text">
        <span className="song-title">{track.title}</span>
        <span className="song-detail">{artistLine(track)}</span>
      </span>
      {isCurrent && <PlayingBars moving={playing} />}
    </button>
  )
}

const HomeSkeleton = () => (
  <div className="skeleton" role="status" aria-label="正在加载首页">
    {[0, 1].map((row) => (
      <div key={row}>
        <i className="line" />
        <div>{Array.from({ length: 7 }, (_, i) => <i key={i} />)}</div>
      </div>
    ))}
  </div>
)
