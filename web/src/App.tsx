import { useEffect, useRef, type ReactNode } from 'react'
import { leave, player } from './player/player'
import { AddedPage, AlbumPage, ArtistPage, AudiobookPage, FavoritesPage, forgetPages, PlaylistPage, RecentPage } from './pages/collections'
import { Folders } from './pages/Folders'
import { Home } from './pages/Home'
import { isLibraryTab, LibraryPage } from './pages/LibraryPage'
import { isNeteaseSource, NeteasePage } from './pages/Netease'
import { PlaylistEditor } from './pages/PlaylistEditor'
import { SearchPage } from './pages/Search'
import { Settings } from './pages/Settings'
import { SignIn } from './pages/SignIn'
import { goTo, useRoute, useScrollMemory } from './router'
import { MiniPlayer, PlayerBar } from './shell/PlayerBar'
import { Sidebar, TabBar } from './shell/Navigation'
import { NowPlaying } from './shell/NowPlaying'
import { QueueDrawer } from './shell/QueuePanel'
import { openActivity } from './state/activity'
import { openLibrary } from './state/library'
import { netease, signOutOfNetease } from './state/netease'
import { session } from './state/session'
import { useStore } from './state/store'
import { outdated, panels } from './state/ui'
import { EmptyState, Spinner } from './ui/controls'
import { ConfirmDialog, DialogHost } from './ui/Dialog'
import { usePhone } from './ui/hooks'
import { MenuHost } from './ui/Menu'
import { Toasts } from './ui/Toasts'
import { ScrollContext } from './ui/VirtualRows'

function page(path: string): ReactNode {
  const [first, second, third] = path.split('/').filter(Boolean).map((part) => {
    try { return decodeURIComponent(part) } catch { return part }
  })
  switch (first) {
    case undefined: return <Home />
    case 'library': return <LibraryPage tab={isLibraryTab(second) ? second : 'songs'} />
    case 'album': return <AlbumPage id={second ?? ''} />
    case 'artist': return <ArtistPage name={second ?? ''} />
    case 'playlist': return third === 'edit' ? <PlaylistEditor id={second ?? ''} /> : <PlaylistPage id={second ?? ''} />
    case 'audiobook': return <AudiobookPage id={second ?? ''} />
    case 'favorites': return <FavoritesPage />
    case 'recent': return <RecentPage />
    case 'added': return <AddedPage />
    case 'netease': return <NeteasePage source={isNeteaseSource(second) ? second : null} />
    case 'search': return <SearchPage />
    case 'folders': return <Folders />
    case 'settings': return <Settings />
    default: return <EmptyState>没有这个页面</EmptyState>
  }
}

export function App() {
  const account = useStore(session, (s) => s.account?.id ?? null)
  const checking = useStore(session, (s) => s.checking)

  useEffect(() => {
    openActivity(account)
    forgetPages()
    void openLibrary(account)
    void player.open(account)
    return () => player.close()
  }, [account])

  return (
    <>
      {account ? <Shell /> : checking ? <main className="starting"><Spinner label="正在启动" /></main> : <SignIn />}
      <Expired />
      <Outdated />
      {account && <NeteaseNotice />}
      <DialogHost />
      <MenuHost />
      <Toasts />
    </>
  )
}

function Shell() {
  const { path, playing } = useRoute()
  const phone = usePhone()
  const queueOpen = useStore(panels, (p) => p.queueOpen)
  const scroller = useRef<HTMLElement>(null)
  useScrollMemory(scroller)
  return (
    <>
      {/* Behind the player page nothing can be reached, by Tab or by a screen reader. */}
      <div className="app" inert={playing && player.current !== undefined}>
        {!phone && <Sidebar />}
        <main ref={scroller} className="content" tabIndex={-1}>
          <ScrollContext value={scroller}><div key={path} className="content-page">{page(path)}</div></ScrollContext>
        </main>
        {!phone && queueOpen && <QueueDrawer />}
        {phone ? <div className="bottom"><MiniPlayer /><TabBar /></div> : <PlayerBar />}
      </div>
      <NowPlaying />
    </>
  )
}

function Expired() {
  const expired = useStore(session, (s) => s.expired && s.account !== null)
  if (!expired) return null
  return (
    <ConfirmDialog title="登录已过期" confirm="重新登录" cancel="稍后" onClose={() => session.patch({ expired: false })} onConfirm={leave}>
      服务器不再接受当前的登录，需要重新登录才能播放和同步。已缓存的资料库仍可浏览。
    </ConfirmDialog>
  )
}

function Outdated() {
  if (!useStore(outdated)) return null
  return (
    <ConfirmDialog title="私音已更新" confirm="刷新页面" cancel="稍后" onClose={() => outdated.set(false)} onConfirm={() => window.location.reload()}>
      这个页面还是旧版本，放不了需要转码的歌曲。刷新后可以从现在的位置继续播放。
    </ConfirmDialog>
  )
}

function NeteaseNotice() {
  const notice = useStore(netease, (n) => n.notice)
  if (notice === null) return null
  const signIn = async () => {
    if (netease.get().signedIn) await signOutOfNetease()
    goTo('/netease')
  }
  return (
    <ConfirmDialog title="云音乐登录提示" confirm="扫码登录" cancel="稍后" onClose={() => netease.patch({ notice: null })} onConfirm={signIn}>{notice}</ConfirmDialog>
  )
}
