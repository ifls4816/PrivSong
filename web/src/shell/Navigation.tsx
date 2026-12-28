import { useRoute } from '../router'
import { library } from '../state/library'
import { useStore } from '../state/store'
import { IconButton, Link } from '../ui/controls'
import { Icon, type IconName } from '../ui/Icon'
import { newPlaylist } from '../ui/playlists'
import { paths } from '../router'

interface Place { to: string; label: string; icon: IconName; /** Other addresses that belong to it. */ also?: RegExp }

const HOME: Place = { to: '/', label: '首页', icon: 'home', also: /^\/(recent|added|daily)$/ }
const SEARCH: Place = { to: '/search', label: '搜索', icon: 'search' }
const FOLDERS: Place = { to: '/folders', label: '文件夹', icon: 'folder' }
const SETTINGS: Place = { to: '/settings', label: '设置', icon: 'settings' }
const LIBRARY: Place = { to: '/library/songs', label: '资料库', icon: 'library', also: /^\/(library|album|artist|playlist|audiobook|favorites)/ }

function Item({ place, path, size = 18 }: { place: Place; path: string; size?: number }) {
  const current = path === place.to || place.also?.test(path)
  return (
    <Link to={place.to} className="nav-item" aria-current={current ? 'page' : undefined} title={place.label}>
      <Icon name={place.icon} size={size} />
      <span>{place.label}</span>
    </Link>
  )
}

export function Sidebar() {
  const { path } = useRoute()
  const playlists = useStore(library, (l) => l.playlists)
  const hasBooks = useStore(library, (l) => l.audiobooks.length > 0)
  const hasFolders = useStore(library, (l) => l.capabilities.folders)
  const inLibrary: Place[] = [
    { to: '/library/songs', label: '歌曲', icon: 'music' },
    { to: '/library/albums', label: '专辑', icon: 'album', also: /^\/album\// },
    { to: '/library/artists', label: '艺人', icon: 'person', also: /^\/artist\// },
    { to: '/library/playlists', label: '歌单', icon: 'queue' },
    ...(hasBooks ? [{ to: '/library/audiobooks', label: '有声书', icon: 'book', also: /^\/audiobook\// } as const] : []),
    { to: '/favorites', label: '我喜欢的', icon: 'heart' },
  ]
  return (
    <nav className="sidebar" aria-label="主导航">
      <div className="brand"><img src="/icons/icon-192.png" alt="" width={30} height={30} /><span>私音</span></div>
      <Item place={HOME} path={path} />
      <Item place={SEARCH} path={path} />
      <h2>资料库</h2>
      {inLibrary.map((place) => <Item key={place.to} place={place} path={path} />)}
      {hasFolders && <Item place={FOLDERS} path={path} />}
      <div className="nav-playlists">
        <h2>我的歌单<IconButton icon="plus" size={16} label="新建歌单" onClick={() => newPlaylist()} /></h2>
        <div className="nav-scroll">
          {playlists.map((playlist) => (
            <Link key={playlist.id} to={paths.playlist(playlist.id)} className="nav-item" title={playlist.name}
              aria-current={path.startsWith(paths.playlist(playlist.id)) ? 'page' : undefined}><span>{playlist.name}</span></Link>
          ))}
        </div>
      </div>
      <Item place={SETTINGS} path={path} />
    </nav>
  )
}

export function TabBar() {
  const { path } = useRoute()
  const hasFolders = useStore(library, (l) => l.capabilities.folders)
  return (
    <nav className="tab-bar" aria-label="主导航">
      {[HOME, LIBRARY, SEARCH, ...(hasFolders ? [FOLDERS] : []), SETTINGS].map((place) => <Item key={place.to} place={place} path={path} size={22} />)}
    </nav>
  )
}
