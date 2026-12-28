import { useMemo } from 'react'
import type { Playlist, Track } from '../../shared/types'
import { api, errorText } from '../api'
import { listeningState, progressLabel, resumePosition } from '../library/audiobook'
import { albumKey, durationText } from '../library/models'
import { player } from '../player/player'
import { currentEntry } from '../player/queue'
import { navigate, paths } from '../router'
import { activity } from '../state/activity'
import { hearts, isFavorite, library, replacePlaylist } from '../state/library'
import { useStore } from '../state/store'
import { showToast } from '../state/ui'
import { Button, EmptyState, IconButton, Link, LoadFailed, Spinner } from '../ui/controls'
import { CardGrid } from '../ui/cards'
import { useLoaded } from '../ui/hooks'
import { openMenu } from '../ui/Menu'
import { playlistMenu } from '../ui/playlists'
import { PlayButtons, SongList } from '../ui/songs'
import { Detail } from './Detail'
import { newest, useRecentlyPlayed } from './Home'
import { Page } from './Page'

const Missing = ({ children }: { children: string }) => {
  const loading = useStore(library, (l) => l.refreshing && !l.songs.length)
  return <Page title="" back quiet>{loading ? <Spinner /> : <EmptyState>{children}</EmptyState>}</Page>
}

export function AlbumPage({ id }: { id: string }) {
  const l = useStore(library)
  const album = l.albums.find((a) => a.id === id)
  if (!album) return <Missing>找不到这张专辑</Missing>
  const { tracks, title, artist, year } = album
  // Songs say whose they are where that isn't just the album's artist all the way down.
  const mixed = tracks.some((track) => track.artists.length > 0 && track.artists.join() !== artist)
  const isArtist = l.artists.some((a) => a.name === artist)
  return (
    <Detail title={title} kind="专辑" cover={tracks[0]?.cover} icon="album" detail={isArtist ? <Link to={paths.artist(artist)}>{artist}</Link> : artist}
      meta={[year, `${tracks.length} 首`, durationText(tracks)].filter(Boolean).join(' · ')} buttons={<PlayButtons tracks={tracks} />}>
      <SongList tracks={tracks} label={title} numbered detailOf={mixed ? undefined : () => ''} />
    </Detail>
  )
}

export function ArtistPage({ name }: { name: string }) {
  const artist = useStore(library, (l) => l.artists.find((a) => a.name === name))
  const albums = useMemo(() => {
    const own = new Set(artist?.tracks.map(albumKey))
    return library.get().albums.filter((album) => own.has(album.id)).sort((a, b) => (b.year ?? 0) - (a.year ?? 0))
  }, [artist])
  if (!artist) return <Missing>找不到这位艺人</Missing>
  return (
    <Detail title={artist.name} kind="艺人" cover={artist.tracks[0]?.cover} icon="person" round meta={`${albums.length} 张专辑 · ${artist.tracks.length} 首歌曲`} buttons={<PlayButtons tracks={artist.tracks} />}>
      <h2 className="section">专辑</h2>
      <CardGrid label="专辑" cards={albums.map((a) => ({ key: a.id, title: a.title, detail: a.year ? String(a.year) : undefined, cover: a.tracks[0]?.cover, icon: 'album', to: paths.album(a.id), play: () => player.play(a.tracks) }))} />
      <h2 className="section">歌曲</h2>
      <SongList tracks={artist.tracks} label="歌曲" />
    </Detail>
  )
}

/** What playlists held when last opened, so that going back to one shows it at once. */
const opened = new Map<string, Track[]>()

export function PlaylistPage({ id }: { id: string }) {
  const playlist = useStore(library, (l) => l.playlists.find((p) => p.id === id))
  if (!playlist) return <Missing>找不到这个歌单</Missing>
  return <PlaylistTracks playlist={playlist} />
}

function PlaylistTracks({ playlist }: { playlist: Playlist }) {
  const { id, name, cover } = playlist
  const account = useStore(library, (l) => l.savedAt)
  // The count is part of the key: a song added from elsewhere brings the list up to date.
  const loaded = useLoaded(`${id} ${playlist.count} ${account}`, async () => {
    const tracks = await api.playlistTracks(id)
    opened.set(id, tracks)
    return tracks
  }, opened.get(id))
  const tracks = loaded.value ?? []
  const takeOut = async (at: number) => {
    const before = tracks.map((track) => track.id)
    const left = tracks.toSpliced(at, 1)
    opened.set(id, left)
    try {
      await replacePlaylist(id, before, left.map((track) => track.id))
    } catch (error) {
      opened.set(id, tracks)
      showToast(errorText(error))
    }
  }
  return (
    <Detail title={name} kind="歌单" cover={cover ?? tracks[0]?.cover} icon="queue"
      meta={[`${loaded.value ? tracks.length : playlist.count ?? 0} 首`, tracks.length ? durationText(tracks) : ''].filter(Boolean).join(' · ')}
      actions={<IconButton icon="more" label={`歌单操作：${name}`} onClick={(event) => openMenu(event, name, playlistMenu(playlist))} />}
      buttons={<PlayButtons tracks={tracks}><Button icon="pencil" onClick={() => navigate(paths.editPlaylist(id))}>编辑曲目</Button></PlayButtons>}>
      {loaded.value ? tracks.length
        ? <SongList tracks={tracks} label={name} menuOf={(_, i) => [{ label: '从歌单中移除', icon: 'trash', danger: true, action: () => void takeOut(i) }]} />
        : <EmptyState icon="queue" action={<Button look="filled" onClick={() => navigate(paths.editPlaylist(id))}>添加歌曲</Button>}>歌单还没有曲目</EmptyState>
        : loaded.error ? <LoadFailed message={`载入失败：${loaded.error}`} retry={loaded.reload} /> : <Spinner />}
    </Detail>
  )
}

export function AudiobookPage({ id }: { id: string }) {
  const book = useStore(library, (l) => l.audiobooks.find((b) => b.id === id))
  const local = useStore(activity, (a) => a.progress)
  const playingId = useStore(player.state, (s) => (s.playing ? currentEntry(s.queue)?.track.id : undefined))
  const hasServerProgress = useStore(library, (l) => l.capabilities.progressReports)
  const server = useLoaded(`${id} ${hasServerProgress}`, async () => (book && hasServerProgress ? api.progress(book.chapters.map((c) => c.id)) : {}))
  if (!book) return <Missing>找不到这本有声书</Missing>
  const { chapters, title, author } = book
  const listening = listeningState(chapters, local, server.value ?? {}, playingId)
  const count = chapters.length
  const play = (at: number, restart = false) => {
    if (!restart && chapters[at]!.id === playingId) return
    player.play(chapters, at, { position: restart ? 0 : resumePosition(listening.chapters[at], chapters[at]!) })
  }
  const heard = listening.finished ? `已听完 · ${count} 集` : listening.index === null ? `${count} 集` : `听到第 ${listening.index + 1}/${count} 集`
  return (
    <Detail title={title} kind="有声书" detail={author} cover={chapters[0]?.cover} icon="book" meta={`${heard} · ${durationText(chapters)}`} buttons={(
      <div className="play-buttons"><Button look="filled" icon="play" iconFilled onClick={() => play(listening.finished ? 0 : listening.index ?? 0, listening.finished)}>{listening.action}</Button></div>
    )}>
      <SongList tracks={chapters} label={title} numbered onPlay={play} detailOf={(i) => progressLabel(listening.chapters[i]) ?? ''} />
    </Detail>
  )
}

function Songs({ title, tracks, empty }: { title: string; tracks: Track[]; empty: string }) {
  return (
    <Page title={title} back actions={<span className="muted small">{tracks.length} 首</span>}>
      {tracks.length ? <><PlayButtons tracks={tracks} /><SongList tracks={tracks} label={title} /></> : <EmptyState>{empty}</EmptyState>}
    </Page>
  )
}

export const RecentPage = () => <Songs title="最近播放" tracks={useRecentlyPlayed()} empty="还没有播放过歌曲" />

export function AddedPage() {
  const songs = useStore(library, (l) => l.songs)
  return <Songs title="最近添加" tracks={useMemo(() => newest(songs), [songs])} empty="资料库里还没有歌曲" />
}

let favoritesSeen: Track[] | undefined

export function FavoritesPage() {
  const savedAt = useStore(library, (l) => l.savedAt)
  const changed = useStore(hearts)
  const loaded = useLoaded(`favorites ${savedAt}`, async () => (favoritesSeen = await api.favorites()), favoritesSeen)
  // Without an answer the library still knows most of them.
  const known = loaded.value ?? (loaded.error ? library.get().songs.filter((track) => track.favorite) : null)
  const tracks = useMemo(() => {
    if (!known) return []
    const present = new Set(known.map((track) => track.id))
    const added = Object.entries(changed).filter(([id, heart]) => heart.on && !present.has(id)).sort((a, b) => b[1].at - a[1].at)
    return [...added.flatMap(([id]) => library.get().byId.get(id) ?? []), ...known].filter(isFavorite)
  }, [known, changed])
  return (
    <Page title="我喜欢的" actions={known && <span className="muted small">{tracks.length} 首</span>}>
      {!known ? <Spinner /> : tracks.length ? <><PlayButtons tracks={tracks} /><SongList tracks={tracks} label="我喜欢的" /></>
        : <EmptyState icon="heart">点歌曲旁的心形，喜欢的歌会出现在这里</EmptyState>}
    </Page>
  )
}

/** Nothing kept from one account may show in another. */
export function forgetPages(): void {
  opened.clear()
  favoritesSeen = undefined
}

