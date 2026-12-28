import { useState, type FormEvent } from 'react'
import type { SourceKind } from '../../shared/types'
import { errorText } from '../api'
import { lastSignIn, session, signIn } from '../state/session'
import { useStore } from '../state/store'
import { Button } from '../ui/controls'

const KINDS: { kind: SourceKind; name: string; example: string; hint: string }[] = [
  { kind: 'fnos', name: '飞牛音乐', example: '192.168.1.5', hint: '填飞牛 fnOS 的地址就行，内网默认使用 5666 端口。用户名和密码是飞牛音乐的账号。' },
  { kind: 'emby', name: 'Emby', example: 'https://music.example.com', hint: '地址默认使用 HTTPS。局域网内只支持 HTTP 的服务器请输入完整的 http:// 地址。' },
]

export function SignIn() {
  const fixedKind = useStore(session, (s) => s.fixedKind)
  const [last] = useState(lastSignIn)
  const [chosen, setKind] = useState(last.kind)
  const [server, setServer] = useState(last.server)
  const [username, setUsername] = useState(last.username)
  const [password, setPassword] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const { kind, example, hint } = KINDS.find((k) => k.kind === (fixedKind ?? chosen))!
  const ready = !busy && username.trim() !== '' && (fixedKind !== null || server.trim() !== '')

  const submit = async (event: FormEvent) => {
    event.preventDefault()
    if (!ready) return
    setBusy(true)
    setError(null)
    try {
      await signIn({ kind, server, username: username.trim(), password })
    } catch (failure) {
      setError(errorText(failure))
      setBusy(false)
    }
  }

  return (
    <main className="sign-in">
      <form onSubmit={submit} aria-label="登录">
        <img src="/icons/icon-192.png" alt="" width={72} height={72} />
        <h1>{!fixedKind ? '连接音乐服务器' : kind === 'emby' ? '连接 Emby' : '连接飞牛音乐'}</h1>
        <p className="muted">登录后即可浏览和播放你的音乐</p>
        {!fixedKind && (
          <div className="segments" role="radiogroup" aria-label="服务器类型">
            {KINDS.map((k) => (
              <button key={k.kind} type="button" role="radio" aria-checked={k.kind === kind} disabled={busy} onClick={() => { setKind(k.kind); setError(null) }}>{k.name}</button>
            ))}
          </div>
        )}
        {!fixedKind && (
          <label className="field">
            <span>服务器</span>
            <input name="server" value={server} onChange={(e) => setServer(e.target.value)} placeholder={example} inputMode="url" autoCapitalize="none" autoCorrect="off" spellCheck={false} required />
          </label>
        )}
        <label className="field">
          <span>用户</span>
          <input name="username" autoComplete="username" value={username} onChange={(e) => setUsername(e.target.value)} autoCapitalize="none" autoCorrect="off" spellCheck={false} required />
        </label>
        <label className="field">
          <span>密码</span>
          <input name="password" type="password" autoComplete="current-password" value={password} onChange={(e) => setPassword(e.target.value)} />
        </label>
        {error && <p className="error" role="alert">{error}</p>}
        <Button look="filled" type="submit" disabled={!ready}>{busy ? '正在登录…' : '登录'}</Button>
        {!fixedKind && <p className="hint">{hint}</p>}
      </form>
    </main>
  )
}
