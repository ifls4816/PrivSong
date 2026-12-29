import type { ReactNode } from 'react'
import { player } from '../player/player'
import { navigate, paths } from '../router'
import { library, refreshLibrary } from '../state/library'
import { useStore } from '../state/store'
import { Button, EmptyState, LoadFailed, Spinner } from '../ui/controls'
import { CardGrid } from '../ui/cards'
import { usePhone } from '../ui/hooks'
import { newPlaylist, playlistMenu } from '../ui/playlists'
import { PlayButtons, SongList } from '../ui/songs'
import { Page } from './Page'

const TABS = [['songs', '歌曲'], ['albums', '专辑'], ['artists', '艺人'], ['playlists', '歌单'], ['audiobooks', '有声书']] as const

export type LibraryTab = (typeof TABS)[number][0]

export const isLibraryTab = (text: string | undefined): text is LibraryTab => TABS.some(([tab]) => tab === text)

export function LibraryPage({ tab }: { tab: LibraryTab }) {
  const l = useStore(library)
  const phone = usePhone()
  const isEmpty = !l.songs.length && !l.chapters.length
  const title = TABS.find(([t]) => t === tab)![1]

  let content: ReactNode
  if (tab === 'playlists') {
    content = l.playlists.length
      ? <CardGrid label="歌单" cards={l.playlists.map((p) => ({ key: p.id, title: p.name, detail: p.count === undefined ? undefined : `${p.count} 首`, cover: p.cover, icon: 'queue', to: paths.playlist(p.id), menu: () => playlistMenu(p) }))} />
      : <EmptyState icon="queue">{l.refreshing ? '正在载入歌单…' : '还没有歌单'}</EmptyState>
  } else if (isEmpty) {
    content = l.refreshing ? <Spinner label="正在载入资料库" />
      : l.error ? <LoadFailed message={`载入失败：${l.error}`} retry={() => void refreshLibrary()} /> : <EmptyState>资料库里还没有歌曲</EmptyState>
  } else if (tab === 'songs') {
    content = <><PlayButtons tracks={l.songs} /><SongList tracks={l.songs} label="歌曲" /></>
  } else if (tab === 'albums') {
    content = <CardGrid label="专辑" cards={l.albums.map((a) => ({ key: a.id, title: a.title, detail: a.artist, cover: a.tracks[0]?.cover, icon: 'album', to: paths.album(a.id), play: () => player.play(a.tracks) }))} />
  } else if (tab === 'artists') {
    content = <CardGrid label="艺人" cards={l.artists.map((a) => ({ key: a.name, title: a.name, detail: `${a.tracks.length} 首`, cover: a.tracks[0]?.cover, icon: 'person', round: true, to: paths.artist(a.name) }))} />
  } else {
    content = <CardGrid label="有声书" cards={l.audiobooks.map((b) => ({ key: b.id, title: b.title, detail: b.author, cover: b.chapters[0]?.cover, icon: 'book', to: paths.audiobook(b.id) }))} />
  }

  const count = { songs: `${l.songs.length} 首`, albums: `${l.albums.length} 张`, artists: `${l.artists.length} 位`, playlists: `${l.playlists.length} 个`, audiobooks: `${l.audiobooks.length} 本` }[tab]
  return (
    <Page title={phone ? '资料库' : title} actions={(
      <>
        {!isEmpty && !phone && <span className="muted small">{count}</span>}
        {phone && l.capabilities.folders && <Button look="plain" icon="folder" onClick={() => navigate('/folders')}>文件夹</Button>}
        {tab === 'playlists' && <Button icon="plus" onClick={() => newPlaylist()}>新建歌单</Button>}
        {phone && tab !== 'playlists' && <Button look="plain" icon="heart" onClick={() => navigate('/favorites')}>我喜欢的</Button>}
      </>
    )}>
      {phone && (
        <div className="tabs" role="group" aria-label="资料库分类">
          {TABS.filter(([t]) => t !== 'audiobooks' || l.audiobooks.length > 0).map(([t, name]) => (
            <button key={t} type="button" aria-pressed={t === tab} onClick={() => navigate(`/library/${t}`, { replace: true })}>{name}</button>
          ))}
        </div>
      )}
      {content}
    </Page>
  )
}
