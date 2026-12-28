import { useEffect, useMemo, useState, type ReactNode } from 'react'
import type { Folder, Playlist, Track } from '../../shared/types'
import { api, errorText } from '../api'
import { artistLine } from '../library/models'
import { goBack } from '../router'
import { library, replacePlaylist } from '../state/library'
import { useStore } from '../state/store'
import { Button, EmptyState, IconButton, LoadFailed, Spinner } from '../ui/controls'
import { Cover } from '../ui/Cover'
import { ConfirmDialog, openDialog } from '../ui/Dialog'
import { useLoaded } from '../ui/hooks'
import { VirtualRows } from '../ui/VirtualRows'
import { FolderPicker } from './Folders'
import { Page } from './Page'

const TABS = [['tracks', '歌单曲目'], ['library', '从曲库添加'], ['folders', '从文件夹添加']] as const
type Tab = (typeof TABS)[number][0]

/** A place in the draft; its key lets a song be in there twice. */
interface Draft { key: number; track: Track }
let nextKey = 1
const toDraft = (track: Track): Draft => ({ key: nextKey++, track })

export function PlaylistEditor({ id }: { id: string }) {
  const playlist = useStore(library, (l) => l.playlists.find((p) => p.id === id))
  const loaded = useLoaded(`edit ${id}`, () => api.playlistTracks(id))
  if (!playlist) return <Page title="" back quiet><EmptyState>找不到这个歌单</EmptyState></Page>
  if (loaded.value) return <Editor key={id} playlist={playlist} original={loaded.value} />
  return <Page title={playlist.name} back>{loaded.error ? <LoadFailed message={loaded.error} retry={loaded.reload} /> : <Spinner />}</Page>
}

function Editor({ playlist, original }: { playlist: Playlist; original: Track[] }) {
  const canOrder = useStore(library, (l) => l.capabilities.orderedPlaylists)
  const hasFolders = useStore(library, (l) => l.capabilities.folders)
  const [draft, setDraft] = useState(() => original.map(toDraft))
  const [tab, setTab] = useState<Tab>(original.length ? 'tracks' : 'library')
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const present = useMemo(() => new Set(draft.map((d) => d.track.id)), [draft])
  const changed = draft.length !== original.length || draft.some((d, i) => d.track.id !== original[i]!.id)

  // Closing or reloading the page would lose the changes without a word.
  useEffect(() => {
    if (!changed) return
    const warn = (event: BeforeUnloadEvent) => event.preventDefault()
    window.addEventListener('beforeunload', warn)
    return () => window.removeEventListener('beforeunload', warn)
  }, [changed])

  const add = (tracks: Track[]) => setDraft([...draft, ...tracks.filter((track) => !present.has(track.id) && !track.unavailable).map(toDraft)])
  const move = (from: number, to: number) => setDraft(draft.toSpliced(from, 1).toSpliced(to, 0, draft[from]!))
  const save = async () => {
    setSaving(true)
    setError(null)
    try {
      await replacePlaylist(playlist.id, original.map((track) => track.id), draft.map((d) => d.track.id))
      goBack()
    } catch (failure) {
      setError(errorText(failure))
      setSaving(false)
    }
  }
  const leave = () => {
    if (!changed) goBack()
    else openDialog(<ConfirmDialog title="放弃未保存的曲目更改？" confirm="放弃" cancel="继续编辑" danger onConfirm={goBack} />)
  }

  return (
    <div className="page">
      <header className="page-header">
        <IconButton icon="left" size={22} label="返回" disabled={saving} onClick={leave} />
        <h1 className="ellipsis">{playlist.name}</h1>
        <div className="page-actions">
          <span className="muted small">{draft.length} 首</span>
          <Button look="filled" disabled={!changed || saving} onClick={() => void save()}>{saving ? '保存中…' : '保存曲目'}</Button>
        </div>
      </header>
      {error && <p className="error banner" role="alert">{error}</p>}
      <div className="tabs" role="group" aria-label="编辑方式">
        {TABS.filter(([t]) => t !== 'folders' || hasFolders).map(([t, name]) => (
          <button key={t} type="button" aria-pressed={t === tab} disabled={saving} onClick={() => setTab(t)}>{name}</button>
        ))}
      </div>
      {tab === 'tracks' && (draft.length ? (
        <VirtualRows count={draft.length} rowHeight={56} label="歌单曲目" keyOf={(i) => draft[i]!.key} render={(i) => (
          <EditRow track={draft[i]!.track}>
            {canOrder && <IconButton icon="up" size={18} label={`上移：${draft[i]!.track.title}`} disabled={saving || i === 0} onClick={() => move(i, i - 1)} />}
            {canOrder && <IconButton icon="downArrow" size={18} label={`下移：${draft[i]!.track.title}`} disabled={saving || i === draft.length - 1} onClick={() => move(i, i + 1)} />}
            <IconButton icon="close" size={18} label={`移除曲目：${draft[i]!.track.title}`} disabled={saving} onClick={() => setDraft(draft.toSpliced(i, 1))} />
          </EditRow>
        )} />
      ) : <EmptyState icon="queue">歌单还没有曲目</EmptyState>)}
      {tab === 'library' && <LibraryPicker present={present} disabled={saving} add={add} />}
      {tab === 'folders' && <Folders present={present} disabled={saving} add={add} />}
    </div>
  )
}

function EditRow({ track, children }: { track: Track; children: ReactNode }) {
  return (
    <div className="edit-row">
      <Cover cover={track.cover} size={40} />
      <span className="song-text"><span className="song-title">{track.title}</span><span className="song-detail">{artistLine(track)}</span></span>
      {children}
    </div>
  )
}

interface PickerProps { present: Set<string>; disabled: boolean; add: (tracks: Track[]) => void }

function PickList({ tracks, present, disabled, add }: PickerProps & { tracks: Track[] }) {
  return (
    <VirtualRows count={tracks.length} rowHeight={56} label="可加入的歌曲" render={(i) => {
      const track = tracks[i]!
      const added = present.has(track.id)
      return (
        <EditRow track={track}>
          <IconButton icon={added ? 'check' : 'plus'} label={added ? `已加入：${track.title}` : `加入曲目：${track.title}`} className={added ? '' : 'accent'}
            disabled={disabled || added} onClick={() => add([track])} />
        </EditRow>
      )
    }} />
  )
}

function LibraryPicker(props: PickerProps) {
  const songs = useStore(library, (l) => l.songs)
  const [filter, setFilter] = useState('')
  const term = filter.trim().toLowerCase()
  const shown = useMemo(() => (term ? songs.filter((s) => [s.title, s.album ?? '', artistLine(s)].some((text) => text.toLowerCase().includes(term))) : songs), [songs, term])
  return (
    <>
      <input className="filter" type="search" value={filter} onChange={(event) => setFilter(event.target.value)} placeholder="筛选歌曲" aria-label="筛选歌曲" />
      {shown.length ? <PickList {...props} tracks={shown} /> : <EmptyState icon="search">没有匹配的歌曲</EmptyState>}
    </>
  )
}

function Folders(props: PickerProps) {
  const [path, setPath] = useState<Pick<Folder, 'id' | 'name'>[]>([])
  return (
    <FolderPicker path={path} onPath={setPath} render={(tracks) => {
      const fresh = tracks.filter((track) => !props.present.has(track.id))
      return (
        <>
          {fresh.length > 0 && <Button icon="plus" className="add-all" disabled={props.disabled} onClick={() => props.add(fresh)}>加入本目录 {fresh.length} 首</Button>}
          <PickList {...props} tracks={tracks} />
        </>
      )
    }} />
  )
}
