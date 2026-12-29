import { mkdtempSync, rmSync } from 'node:fs'
import { createServer, type Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, beforeAll, beforeEach, expect, it, vi } from 'vitest'
import { createApp } from '../server/app'

const seen: string[] = []
const data = mkdtempSync(join(tmpdir(), 'privsong-'))
let nas: Server
let gateway: Server
let cookie = ''

const listen = (server: Server) => new Promise<Server>((resolve) => { server.listen(0, '127.0.0.1', () => resolve(server)) })
const origin = (server: Server) => `http://127.0.0.1:${(server.address() as AddressInfo).port}`

beforeAll(async () => {
  // An fnOS that takes a moment to get a transcode going.
  nas = await listen(createServer((req, res) => {
    const path = req.url!.replace('/music/api/v1', '').replace(/\?.*/, '')
    seen.push(path)
    const reply = (value: unknown) => res.setHeader('Content-Type', 'application/json').end(JSON.stringify({ code: 0, data: value }))
    if (path === '/user/password-login') reply({ userToken: 'token', user: { guid: 'u', name: 'u' } })
    else if (path === '/track/transcode') setTimeout(() => reply({ status: 'ready' }), 150)
    else if (path.startsWith('/track/stream')) res.writeHead(302, { Location: 'http://127.0.0.2:1/admin' }).end()
    else if (path === '/lyric/list') reply({ list: [{ guid: 'l', content: ' ' }], preferred: 'l' })
    else if (path === '/track/playlist-detail/list') reply({ list: [{ guid: 'a' }, { guid: 'b' }], total: 2 })
    else if (path.endsWith('.m3u8')) res.end('#EXTM3U\n#EXTINF:5,\nseg0.m4s\n')
    else reply(null)
  }))
  gateway = await startGateway(true)
  cookie = await signIn(gateway)
})

/** Pinned to the server above, or open to any. */
function startGateway(pinned: boolean): Promise<Server> {
  const app = createApp({ port: 0, host: '', dataDir: data, fixedServer: pinned ? { kind: 'fnos', url: `${origin(nas)}/` } : null, neteaseServer: null })
  return listen(createServer((req, res) => void app(req, res)))
}

async function signIn(to: Server): Promise<string> {
  const response = await fetch(`${origin(to)}/api/session`, {
    method: 'POST', headers: { 'Content-Type': 'application/json', Origin: origin(to) },
    body: JSON.stringify({ kind: 'fnos', server: origin(nas), username: 'u', password: 'p' }),
  })
  return response.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ')
}

beforeEach(() => { seen.length = 0 })
afterAll(() => {
  for (const server of [nas, gateway]) { server.closeAllConnections(); server.close() }
  rmSync(data, { recursive: true })
})

const start = (signal?: AbortSignal) => fetch(`${origin(gateway)}/api/tracks/song/hls/start.m3u8?codec=flac&bitrate=320&play=p1`, { headers: { Cookie: cookie }, signal })

it('starts a transcode before handing out its playlist', async () => {
  expect(await (await start()).text()).toContain('/api/tracks/song/hls/seg0.m4s')
  expect(seen).toEqual(['/track/transcode', '/track/hls/song/preset.m3u8'])
})

it('ends a transcode that was skipped while it was starting', async () => {
  const skipped = new AbortController()
  const request = start(skipped.signal)
  await vi.waitFor(() => expect(seen).toEqual(['/track/transcode']))
  skipped.abort()
  await expect(request).rejects.toThrow()
  await vi.waitFor(() => expect(seen).toEqual(['/track/transcode', '/track/transcode/quit']))
})

it('takes no other server than the one it is pinned to', async () => {
  const response = await fetch(`${origin(gateway)}/api/session`, {
    method: 'POST', headers: { 'Content-Type': 'application/json', Origin: origin(gateway) },
    body: JSON.stringify({ kind: 'emby', server: 'http://127.0.0.1:1', username: 'u', password: 'p' }),
  })
  expect(await response.json()).toMatchObject({ account: { kind: 'fnos' }, fixedKind: 'fnos' })
  expect(seen).toEqual(['/user/password-login'])
})

it('fetches nothing from inside the network for a server that anyone could have named', async () => {
  const open = await startGateway(false)
  const stream = async (from: Server, Cookie: string) => (await fetch(`${origin(from)}/api/tracks/song/stream`, { headers: { Cookie } })).json()
  expect(await stream(open, await signIn(open))).toEqual({ code: 'upstream', message: '文件不在允许的地址上' })
  // One its owner has named may send it there; nothing listens, which is how the two are told apart.
  expect(await stream(gateway, cookie)).toMatchObject({ code: 'unreachable' })
  open.closeAllConnections()
  open.close()
})

it('leaves the tags of a whole-disc file alone when asked for one track of it', async () => {
  const lyrics = async (path: string) => (await fetch(`${origin(gateway)}/api/tracks/song/lyrics${path}`, { headers: { Cookie: cookie } })).json()
  expect(await lyrics('?cue')).toBeNull()
  expect(seen).toEqual(['/lyric/list'])
  await lyrics('')
  expect(seen).toContain('/track/stream')
})

it('changes a playlist only as long as it is the one that was opened', async () => {
  const replace = async (expected: string[], next: string[]) => {
    seen.length = 0
    const response = await fetch(`${origin(gateway)}/api/playlists/p/tracks`, {
      method: 'PUT', headers: { 'Content-Type': 'application/json', Origin: origin(gateway), Cookie: cookie }, body: JSON.stringify({ expected, next }),
    })
    return [response.status, ...seen.filter((path) => path.startsWith('/playlist'))]
  }
  expect(await replace(['a', 'b'], ['b', 'c'])).toEqual([200, '/playlist/remove-track', '/playlist/add-track'])
  // A song was added on another device, or taken out there.
  expect(await replace(['a'], [])).toEqual([409])
  expect(await replace(['a', 'c'], [])).toEqual([409])
})
