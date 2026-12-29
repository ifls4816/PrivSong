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
    const path = req.url!.replace('/music/api/v1', '')
    seen.push(path)
    const reply = (value: unknown) => res.setHeader('Content-Type', 'application/json').end(JSON.stringify({ code: 0, data: value }))
    if (path === '/user/password-login') reply({ userToken: 'token', user: { guid: 'u', name: 'u' } })
    else if (path === '/track/transcode') setTimeout(() => reply({ status: 'ready' }), 150)
    else if (path.endsWith('.m3u8')) res.end('#EXTM3U\n#EXTINF:5,\nseg0.m4s\n')
    else reply(null)
  }))
  const app = createApp({ port: 0, host: '', dataDir: data, fixedServer: { kind: 'fnos', url: `${origin(nas)}/` }, neteaseServer: null })
  gateway = await listen(createServer((req, res) => void app(req, res)))
  const response = await fetch(`${origin(gateway)}/api/session`, {
    method: 'POST', headers: { 'Content-Type': 'application/json', Origin: origin(gateway) }, body: JSON.stringify({ username: 'u', password: 'p' }),
  })
  cookie = response.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ')
})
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
