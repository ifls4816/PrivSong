import type { ReactNode } from 'react'
import type { Folder, Track } from '../../shared/types'
import { api } from '../api'
import { navigate, paths, useRoute } from '../router'
import { useStore } from '../state/store'
import { library } from '../state/library'
import { EmptyState, IconButton, Link, LoadFailed, Spinner } from '../ui/controls'
import { useLoaded, usePhone } from '../ui/hooks'
import { Icon } from '../ui/Icon'
import { PlayButtons, SongList } from '../ui/songs'
import { Page } from './Page'

type Step = Pick<Folder, 'id' | 'name'>

/** The way down to a folder, as the address holds it. */
function readPath(text: string | null): Step[] {
  try {
    const steps: unknown = JSON.parse(text ?? '[]')
    return Array.isArray(steps) ? steps.map(([id, name]: [unknown, unknown]) => ({ id: String(id), name: String(name) })) : []
  } catch {
    return []
  }
}

export function Folders() {
  const { query } = useRoute()
  const path = readPath(query.get('path'))
  const here = path.at(-1)
  const phone = usePhone()
  const available = useStore(library, (l) => l.capabilities.folders || l.refreshing)
  const content = useLoaded(`folder ${here?.id ?? ''}`, () => api.folder(here?.id ?? null))
  if (!available) return <Page title="文件夹" back={phone}><EmptyState icon="folder">服务器不支持按文件夹浏览</EmptyState></Page>
  const { folders = [], tracks = [] } = content.value ?? {}
  return (
    <Page title={here?.name ?? '文件夹'} back={phone || here !== undefined}>
      {here && (
        <nav className="crumbs" aria-label="所在位置">
          <Link to="/folders">文件夹</Link>
          {path.map((step, i) => (
            <span key={step.id}>
              <Icon name="right" size={14} />
              {i === path.length - 1 ? <b aria-current="page">{step.name}</b> : <Link to={paths.folder(path.slice(0, i + 1))}>{step.name}</Link>}
            </span>
          ))}
        </nav>
      )}
      {tracks.length > 0 && <PlayButtons tracks={tracks} />}
      {folders.length > 0 && (
        <ul className="plain-list folders" aria-label="子文件夹">
          {folders.map((folder) => (
            <li key={folder.id}>
              <button type="button" onClick={() => navigate(paths.folder([...path, folder]))}>
                <Icon name="folder" size={22} /><span className="ellipsis">{folder.name}</span>
                {folder.count !== undefined && <span className="muted small">{folder.count} 首</span>}
                <Icon name="right" size={16} />
              </button>
            </li>
          ))}
        </ul>
      )}
      {tracks.length > 0 && <SongList tracks={tracks} label="歌曲" />}
      {!content.value ? content.error ? <LoadFailed message={content.error} retry={content.reload} /> : <Spinner label="正在载入文件夹" />
        : !folders.length && !tracks.length && <EmptyState icon="folder">这个目录里没有歌曲或子文件夹</EmptyState>}
    </Page>
  )
}

/** The same folders inside the playlist editor, where stepping down shouldn't leave the page. */
export function FolderPicker({ path, onPath, render }: { path: Step[]; onPath: (path: Step[]) => void; render: (tracks: Track[]) => ReactNode }) {
  const here = path.at(-1)
  const content = useLoaded(`folder ${here?.id ?? ''}`, () => api.folder(here?.id ?? null))
  if (!content.value) return content.error ? <LoadFailed message={content.error} retry={content.reload} /> : <Spinner label="正在载入文件夹" />
  const { folders, tracks } = content.value
  return (
    <>
      {here && <div className="section-row"><IconButton icon="left" label="上一级文件夹" onClick={() => onPath(path.slice(0, -1))} /><h2 className="section ellipsis">{here.name}</h2></div>}
      <ul className="plain-list folders" aria-label="子文件夹">
        {folders.map((folder) => (
          <li key={folder.id}>
            <button type="button" onClick={() => onPath([...path, folder])}><Icon name="folder" size={22} /><span className="ellipsis">{folder.name}</span><Icon name="right" size={16} /></button>
          </li>
        ))}
      </ul>
      {tracks.length > 0 && render(tracks)}
      {!folders.length && !tracks.length && <EmptyState icon="folder">这个目录里没有歌曲或子文件夹</EmptyState>}
    </>
  )
}
