import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { encode } from 'uqr'
import type { NeteaseSignIn, NeteaseSource } from '../../shared/types'
import { ApiError, errorText, neteaseApi } from '../api'
import { greeting, NETEASE_LISTS, NETEASE_SOURCES } from '../library/netease'
import { player } from '../player/player'
import { navigate } from '../router'
import { completeSignIn, netease, openNetease, refreshList, refreshNetease, useNeteaseSongs } from '../state/netease'
import { useStore } from '../state/store'
import { Button, EmptyState, IconButton, Link, LoadFailed, Spinner } from '../ui/controls'
import { Cover } from '../ui/Cover'
import { Dialog, openDialog } from '../ui/Dialog'
import { usePhone } from '../ui/hooks'
import { Icon } from '../ui/Icon'
import { PlayButtons, SongList, SongRow } from '../ui/songs'
import { Page } from './Page'
import { NeteaseSettings } from './Settings'

const FIRST_LIKES = 10
const ASK_EVERY = 2_000

export const isNeteaseSource = (text: string | undefined): text is NeteaseSource => NETEASE_SOURCES.some((source) => source === text)

/** The overview, or one of its lists. */
export function NeteasePage({ source }: { source: NeteaseSource | null }) {
  const signedIn = useStore(netease, (n) => n.signedIn)
  useEffect(() => { if (signedIn) openNetease() }, [signedIn])
  if (!signedIn) return <SignIn />
  return source ? <Songs source={source} /> : <Overview />
}

// ---- Signed in ----

const useList = (source: NeteaseSource) => useStore(netease, (n) => n.lists[source])

/** In place of a list without songs: that it's on its way, or why it isn't there. */
function Nothing({ source }: { source: NeteaseSource }) {
  const { loading, error, period } = useList(source)
  if (loading || (period === null && !error)) return <Spinner label={`正在载入${NETEASE_LISTS[source].title}`} />
  return error ? <LoadFailed message={error} retry={() => void refreshList(source)} />
    : <EmptyState icon="heart" action={<Button onClick={() => void refreshList(source)}>重新加载</Button>}>{NETEASE_LISTS[source].empty}</EmptyState>
}

const libraryBadge = (fromLibrary: Set<string>) => ({ id }: { id: string }) => (fromLibrary.has(id) ? '资料库' : undefined)

function Overview() {
  const profile = useStore(netease, (n) => n.profile)
  const loading = useStore(netease, (n) => NETEASE_SOURCES.some((source) => n.lists[source].loading))
  const daily = useList('daily').songs
  const radar = useList('radar').songs
  const { tracks: likes, fromLibrary } = useNeteaseSongs('likes')
  const badgeOf = libraryBadge(fromLibrary)
  const now = new Date()
  return (
    <Page title="云音乐" actions={<IconButton icon="refresh" label="刷新" disabled={loading} className={loading ? 'turning' : ''} onClick={refreshNetease} />}>
      <button type="button" className="greeting" title="云音乐账号" onClick={() => openDialog(<Dialog title="云音乐账号" wide><NeteaseSettings /></Dialog>)}>
        <Cover cover={profile?.avatar} size={48} icon="person" round />
        <span>
          <span className="greeting-name ellipsis">{greeting(now.getHours())}，{profile?.nickname ?? '云音乐用户'}</span>
          <span className="muted small">账号与设置</span>
        </span>
        <Icon name="right" size={18} />
      </button>
      <div className="features">
        <Feature source="daily" big={String(now.getDate()).padStart(2, '0')} about={`${now.getMonth() + 1} 月 · ${daily.length} 首`}>
          <span className="feature-covers">{daily.slice(0, 3).map((track) => <Cover key={track.id} cover={track.cover} size={34} />)}</span>
        </Feature>
        <Feature source="radar" big="为你探测" about={`${radar.length} 首${NETEASE_LISTS.radar.about}`} />
      </div>
      <section aria-label="我喜欢的">
        <div className="section-row">
          <h2 className="section">我喜欢的</h2>
          {likes.length > 0 && <button type="button" className="text-button" onClick={() => navigate('/netease/likes')}>查看全部 {likes.length} 首</button>}
        </div>
        {likes.length ? (
          <div className="songs" role="list" aria-label="我喜欢的">
            {likes.slice(0, FIRST_LIKES).map((track, i) => <div key={track.id} role="listitem"><SongRow track={track} badge={badgeOf(track)} onPlay={() => player.play(likes, i)} /></div>)}
          </div>
        ) : <Nothing source="likes" />}
      </section>
    </Page>
  )
}

/** 每日推荐 or 私人雷达 as a card, which opens the list; its button plays it from the first song. */
function Feature({ source, big, about, children }: { source: NeteaseSource; big: string; about: string; children?: ReactNode }) {
  const { songs } = useList(source)
  const { title } = NETEASE_LISTS[source]
  return (
    <section className="feature" data-source={source} aria-label={title}>
      {songs.length ? (
        <>
          <Link to={`/netease/${source}`} className="feature-main">
            <span className="feature-title">{title}</span>
            <span className="feature-big">{big}</span>
            <span className="feature-about">{about}</span>
            {children}
          </Link>
          <button type="button" className="feature-play" aria-label={`播放${title}`} title={`播放${title}`} onClick={() => player.play(songs)}><Icon name="play" size={18} filled /></button>
        </>
      ) : <><span className="feature-title">{title}</span><Nothing source={source} /></>}
    </section>
  )
}

function Songs({ source }: { source: NeteaseSource }) {
  const { title, about } = NETEASE_LISTS[source]
  const { loading, error } = useList(source)
  const { tracks, fromLibrary } = useNeteaseSongs(source)
  return (
    <Page title={title} back actions={(
      <>
        {tracks.length > 0 && <span className="muted small">{tracks.length} 首{about}</span>}
        <IconButton icon="refresh" label="刷新" disabled={loading} className={loading ? 'turning' : ''} onClick={() => void refreshList(source)} />
      </>
    )}>
      {tracks.length ? (
        <>
          {error && <p className="error banner" role="alert">刷新失败：{error}</p>}
          <PlayButtons tracks={tracks} />
          <SongList tracks={tracks} label={title} badgeOf={libraryBadge(fromLibrary)} />
        </>
      ) : <Nothing source={source} />}
    </Page>
  )
}

// ---- Signing in ----

function SignIn() {
  const [attempt, setAttempt] = useState(0)
  return <Page title="云音乐"><QrSignIn key={attempt} again={() => setAttempt((n) => n + 1)} /></Page>
}

/** Shows one code and asks every two seconds what has become of it. */
function QrSignIn({ again }: { again: () => void }) {
  const phone = usePhone()
  const [url, setUrl] = useState<string | null>(null)
  const [answer, setAnswer] = useState<NeteaseSignIn>({ status: 'waiting' })
  const [offline, setOffline] = useState(false)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    let current = true
    const run = async () => {
      const code = await neteaseApi.startSignIn()
      if (current) setUrl(code.url)
      while (current) {
        await new Promise((resolve) => setTimeout(resolve, ASK_EVERY))
        if (!current) return
        try {
          const next = await neteaseApi.checkSignIn(code.key)
          // Even if the page has been left meanwhile: the gateway has set the cookie by now.
          if (next.status === 'signed_in') return completeSignIn(next.profile)
          setOffline(false)
          setAnswer(next)
          if (next.status === 'expired') return
        } catch (failure) {
          // The code is still good when the connection comes back.
          if (!(failure instanceof ApiError && failure.code === 'unreachable')) throw failure
          setOffline(true)
        }
      }
    }
    run().catch((failure: unknown) => setError(errorText(failure)))
    return () => { current = false }
  }, [])

  const over = error !== null || answer.status === 'expired'
  const message = error ?? (!url ? '正在生成二维码' : answer.status === 'expired' ? '二维码已过期，请刷新'
    : answer.status === 'scanned' ? `${answer.nickname ? `${answer.nickname} ` : ''}已扫码，请在手机上确认登录` : '等待扫码')
  return (
    <div className="qr-sign-in">
      <h2>登录云音乐</h2>
      <p className="muted">用手机上的网易云音乐「扫一扫」扫描二维码，登录后这里会显示你的每日推荐、私人雷达和「我喜欢的」。</p>
      <div className="qr-code">{over ? <Icon name="alert" size={44} /> : url ? <QrCode text={url} /> : <Spinner label="正在生成二维码" />}</div>
      <p className={error ? 'qr-status error' : 'qr-status'} role="status">{message}</p>
      {offline && !over && <p className="muted small">网络连接中断，正在重试…</p>}
      <Button icon="refresh" look={over ? 'filled' : 'tonal'} onClick={again}>刷新二维码</Button>
      {phone && <p className="muted small">就在这台手机上听歌？把二维码截图，在云音乐的「扫一扫」里从相册选取。</p>}
    </div>
  )
}

function QrCode({ text }: { text: string }) {
  const { size, data } = useMemo(() => encode(text, { ecc: 'M', border: 0 }), [text])
  const squares = data.flatMap((row, y) => row.flatMap((dark, x) => (dark ? `M${x} ${y}h1v1h-1z` : [])))
  return <svg role="img" aria-label="云音乐登录二维码" viewBox={`0 0 ${size} ${size}`} shapeRendering="crispEdges"><path d={squares.join('')} /></svg>
}
