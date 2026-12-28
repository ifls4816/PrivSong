import { useState } from 'react'
import type { Playlist, Track } from '../../shared/types'
import { errorText } from '../api'
import { navigate, paths, route } from '../router'
import { addToPlaylist, createPlaylist, deletePlaylist, library, renamePlaylist } from '../state/library'
import { useStore } from '../state/store'
import { showToast } from '../state/ui'
import { Button } from './controls'
import { Cover } from './Cover'
import { closeDialog, ConfirmDialog, Dialog, NameDialog, openDialog } from './Dialog'
import type { MenuItem } from './Menu'

const nameLimit = (): number => library.get().capabilities.playlistNameLimit

/** Asks for a name and opens the new playlist, or hands it to `then`. */
export function newPlaylist(then: (playlist: Playlist) => unknown = (playlist) => navigate(paths.editPlaylist(playlist.id))): void {
  openDialog(<NameDialog title="新建歌单" limit={nameLimit()} onSave={async (name) => {
    const playlist = await createPlaylist(name)
    closeDialog()
    await then(playlist)
  }} />)
}

export function playlistMenu(playlist: Playlist): MenuItem[] {
  return [
    { label: '编辑曲目', icon: 'pencil', action: () => navigate(paths.editPlaylist(playlist.id)) },
    {
      label: '重命名', icon: 'pencil',
      action: () => openDialog(<NameDialog title="重命名歌单" initial={playlist.name} limit={nameLimit()} onSave={async (name) => {
        await renamePlaylist(playlist.id, name)
        closeDialog()
      }} />),
    },
    {
      label: '删除歌单', icon: 'trash', danger: true,
      action: () => openDialog(
        <ConfirmDialog title="删除歌单？" confirm="删除" working="删除中…" danger onConfirm={async () => {
          await deletePlaylist(playlist.id)
          if (route.get().path.startsWith(paths.playlist(playlist.id))) navigate('/library/playlists', { replace: true })
        }}>
          将从服务器删除「{playlist.name}」。歌单中的音频文件会保留。
        </ConfirmDialog>),
    },
  ]
}

export function AddToPlaylist({ tracks }: { tracks: Track[] }) {
  const playlists = useStore(library, (l) => l.playlists)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const add = async (playlist: Playlist) => {
    const added = await addToPlaylist(playlist.id, tracks)
    showToast(added ? `已加入「${playlist.name}」` : `「${playlist.name}」里已经有了`)
  }
  const choose = async (playlist: Playlist) => {
    setBusy(true)
    try {
      await add(playlist)
      closeDialog()
    } catch (failure) {
      setError(errorText(failure))
      setBusy(false)
    }
  }
  return (
    <Dialog title="加入歌单" wide>
      <p className="muted ellipsis">{tracks.length === 1 ? tracks[0]!.title : `${tracks.length} 首歌曲`}</p>
      {error && <p className="error" role="alert">{error}</p>}
      <ul className="pick-list">
        {playlists.map((playlist) => (
          <li key={playlist.id}>
            <button type="button" disabled={busy} onClick={() => void choose(playlist)}>
              <Cover cover={playlist.cover} size={40} icon="queue" />
              <span className="ellipsis">{playlist.name}</span>
              {playlist.count !== undefined && <span className="muted">{playlist.count} 首</span>}
            </button>
          </li>
        ))}
      </ul>
      {!playlists.length && <p className="muted">还没有歌单</p>}
      <footer>
        <Button icon="plus" disabled={busy} onClick={() => newPlaylist((playlist) => add(playlist).catch((failure: unknown) => showToast(errorText(failure))))}>新建歌单</Button>
      </footer>
    </Dialog>
  )
}
