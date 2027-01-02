import { useState, type ReactNode } from 'react'
import { leave, player } from '../player/player'
import { QUALITIES } from '../player/streams'
import { navigate } from '../router'
import { minutesLeft, sleepMenu } from '../shell/controls'
import { cacheSize, clearCache, keepsCovers, sizeText } from '../state/cache'
import { library, refreshLibrary } from '../state/library'
import { netease, signOutOfNetease } from '../state/netease'
import { session } from '../state/session'
import { settings, type Theme } from '../state/settings'
import { useStore } from '../state/store'
import { ConfirmDialog, openDialog } from '../ui/Dialog'
import { useLoaded, usePhone } from '../ui/hooks'
import { Icon } from '../ui/Icon'
import { openMenu } from '../ui/Menu'
import { Page } from './Page'

const THEMES: [Theme, string][] = [['system', '跟随系统'], ['light', '浅色'], ['dark', '深色']]

/** 1.1.23 is version 1.1, build 22, as in every other client. */
const versionText = __APP_VERSION__.replace(/\.(\d+)$/, ' ($1)')

const SHORTCUTS: [string, string][] = [
  ['空格', '播放 / 暂停'], ['← →', '后退 / 前进 10 秒'], ['Ctrl + ← →', '上一首 / 下一首'], ['Ctrl + ↑ ↓', '音量'], ['M', '静音'],
  ['S', '随机播放'], ['R', '循环'], ['L', '歌词'], ['Q', '播放队列'], ['/', '搜索'], ['Esc', '收起播放页'],
]

export function Settings() {
  const account = useStore(session, (s) => s.account)
  const { songs, albums, playlists, savedAt, refreshing } = useStore(library)
  const { quality, theme } = useStore(settings)
  const sleep = useStore(player.state, (s) => s.sleep)
  const phone = usePhone()
  return (
    <Page title="设置" back={phone}>
      <div className="settings">
        <Group title="连接信息">
          <Row label="类型">{account?.kind === 'emby' ? 'Emby' : '飞牛音乐'}</Row>
          <Row label="服务器">{account?.serverUrl}</Row>
          <Row label="用户">{account?.username}</Row>
          <Row label="资料库">{songs.length} 首歌曲 · {albums.length} 张专辑 · {playlists.length} 个歌单</Row>
          {savedAt > 0 && <Row label="上次刷新">{new Date(savedAt).toLocaleString('zh-CN', { dateStyle: 'short', timeStyle: 'short' })}</Row>}
          <button type="button" className="row action" disabled={refreshing} onClick={() => void refreshLibrary()}>{refreshing ? '正在刷新资料库…' : '刷新资料库'}</button>
        </Group>
        <Group title="播放音质" note="「无损」直接播放原始文件；浏览器不支持的格式和整轨分曲会自动转码。新音质从下一首开始生效。">
          <div role="radiogroup" aria-label="播放音质">
            {QUALITIES.map((q) => (
              <button key={q.id} type="button" role="radio" aria-checked={q.id === quality} className="row choice" onClick={() => settings.patch({ quality: q.id })}>
                <span>{q.title}</span>{q.id === quality && <Icon name="check" size={18} />}
              </button>
            ))}
          </div>
        </Group>
        <Group title="播放">
          <button type="button" className="row choice" onClick={(event) => openMenu(event, '睡眠定时', sleepMenu())}>
            <span>睡眠定时</span><span className="muted">{sleep ? `剩余 ${minutesLeft(sleep.at)} 分钟` : '关'}</span>
          </button>
        </Group>
        <NeteaseSettings title="云音乐" />
        {account && <Storage key={account.id} accountId={account.id} />}
        <Group title="外观">
          <div className="row">
            <span>主题</span>
            <div className="segments small" role="radiogroup" aria-label="主题">
              {THEMES.map(([id, name]) => <button key={id} type="button" role="radio" aria-checked={id === theme} onClick={() => settings.patch({ theme: id })}>{name}</button>)}
            </div>
          </div>
        </Group>
        {!phone && (
          <Group title="键盘快捷键">
            <dl className="shortcuts">{SHORTCUTS.map(([keys, what]) => <div key={keys}><dt><kbd>{keys}</kbd></dt><dd>{what}</dd></div>)}</dl>
          </Group>
        )}
        <Group title="账号">
          <button type="button" className="row action danger" onClick={() => openDialog(
            <ConfirmDialog title="断开连接？" confirm="断开连接" danger onConfirm={leave}>将退出当前账号并停止播放。播放队列会保留到下次登录。</ConfirmDialog>,
          )}>断开连接</button>
        </Group>
        <p className="version">私音 Web {versionText}</p>
      </div>
    </Page>
  )
}

/** The NetEase account; also in a dialog over its own page, which names it already. */
export function NeteaseSettings({ title }: { title?: string }) {
  const { signedIn, profile } = useStore(netease)
  const fromLibrary = useStore(settings, (s) => s.vipFromLibrary)
  if (!signedIn) return <Group title={title}><button type="button" className="row action" onClick={() => navigate('/netease')}>扫码登录</button></Group>
  return (
    <Group title={title} note="打开后，「我喜欢的」里的 VIP 歌曲改为播放资料库中歌名和歌手相同的歌曲，并标上「资料库」；资料库里没有的会置灰，不能播放。非 VIP 歌曲不受影响。">
      <Row label="账号">{profile ? `${profile.nickname}（ID ${profile.userId}）` : '云音乐用户'}</Row>
      <button type="button" role="switch" aria-checked={fromLibrary} className="row choice" onClick={() => settings.patch({ vipFromLibrary: !fromLibrary })}>
        <span>VIP 歌曲用资料库音源</span><span className="switch" />
      </button>
      <button type="button" className="row action danger" onClick={() => openDialog(
        <ConfirmDialog title="退出云音乐账号？" confirm="退出登录" danger onConfirm={signOutOfNetease}>会删除这个浏览器保存的云音乐登录信息。音乐服务器的登录不受影响。</ConfirmDialog>,
      )}>退出云音乐</button>
    </Group>
  )
}

function Storage({ accountId }: { accountId: string }) {
  const savedAt = useStore(library, (l) => l.savedAt)
  const [cleared, setCleared] = useState(0)
  const size = useLoaded(`${accountId} ${savedAt} ${cleared}`, () => cacheSize(accountId))
  const ask = () => openDialog(
    <ConfirmDialog title="清理缓存？" confirm="清理" working="处理中…" onConfirm={async () => {
      await clearCache(accountId)
      setCleared((n) => n + 1)
    }}>
      {keepsCovers ? '封面和资料库缓存会按需重新下载。' : '资料库缓存会按需重新下载，封面由浏览器自己管理。'}播放队列、历史记录和有声书进度会保留。
    </ConfirmDialog>,
  )
  return (
    <Group title="存储空间">
      <button type="button" className="row choice" disabled={!size.value} onClick={ask}>
        <span>清理缓存</span><span className="muted">{size.value === null ? '—' : sizeText(size.value)}</span>
      </button>
    </Group>
  )
}

function Group({ title, note, children }: { title?: string; note?: string; children: ReactNode }) {
  return (
    <section className="group">
      {title && <h2>{title}</h2>}
      <div>{children}</div>
      {note && <p className="muted small">{note}</p>}
    </section>
  )
}

const Row = ({ label, children }: { label: string; children: ReactNode }) => <div className="row"><span>{label}</span><span className="muted">{children}</span></div>
