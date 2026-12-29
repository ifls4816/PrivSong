import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http'
import { createServer as createSocketServer, type AddressInfo } from 'node:net'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { fetchText, mapLimited, openMedia } from '../server/upstream'

const seen: { at: string; path: string; cookie?: string; token?: string; range?: string }[] = []

function listen(at: string, answer: (req: IncomingMessage, res: ServerResponse) => void): Promise<Server> {
  const server = createServer((req, res) => {
    seen.push({ at, path: req.url!, cookie: req.headers.cookie, token: req.headers['x-emby-token'] as string, range: req.headers.range })
    answer(req, res)
  })
  return new Promise((resolve) => { server.listen(0, '127.0.0.1', () => resolve(server)) })
}

const origin = (server: Server) => `http://127.0.0.1:${(server.address() as AddressInfo).port}`

describe('media requests', () => {
  let nas: Server
  let drive: Server
  beforeAll(async () => {
    drive = await listen('drive', (req, res) => {
      if (req.url === '/back') res.writeHead(302, { Location: `${origin(nas)}/file` }).end()
      else res.writeHead(206, { 'Content-Range': 'bytes 0-3/8' }).end('song')
    })
    nas = await listen('nas', (req, res) => {
      const to = { '/cloud': `${origin(drive)}/file`, '/round-trip': `${origin(drive)}/back`, '/moved': '/file', '/loop': '/loop', '/odd': 'file:///etc/passwd', '/inside': 'http://127.0.0.2:1/admin', '/router': 'http://192.168.0.1/' }[req.url!]
      if (to) res.writeHead(302, { Location: to }).end()
      else res.end('song')
    })
  })
  afterAll(() => { for (const server of [nas, drive]) { server.closeAllConnections(); server.close() } })
  beforeEach(() => { seen.length = 0 })

  const open = (path: string) => openMedia(
    { url: `${origin(nas)}${path}`, credentials: { Cookie: 'music-token=t', 'X-Emby-Token': 't' } }, { headers: { Range: 'bytes=0-3' } },
  )

  it('leave the login behind when a redirect goes to another host, and keep the range', async () => {
    const response = await open('/cloud')
    expect(await response.text()).toBe('song')
    expect(seen).toEqual([
      { at: 'nas', path: '/cloud', cookie: 'music-token=t', token: 't', range: 'bytes=0-3' },
      { at: 'drive', path: '/file', cookie: undefined, token: undefined, range: 'bytes=0-3' },
    ])
  })

  it('do not pick the login up again when the other host points back', async () => {
    await (await open('/round-trip')).text()
    expect(seen.map((r) => [r.at, r.cookie])).toEqual([['nas', 'music-token=t'], ['drive', undefined], ['nas', undefined]])
  })

  it('keep the login on the same host', async () => {
    await (await open('/moved')).text()
    expect(seen.map((r) => r.cookie)).toEqual(['music-token=t', 'music-token=t'])
  })

  it('give up on a loop, and on anything but HTTP', async () => {
    await expect(open('/loop')).rejects.toMatchObject({ code: 'upstream' })
    await expect(open('/odd')).rejects.toMatchObject({ code: 'upstream' })
  })

  it('go no further than they are allowed to', async () => {
    const allows = (url: URL) => url.origin === origin(nas)
    await expect(openMedia({ url: `${origin(nas)}/cloud`, credentials: {}, allows })).rejects.toMatchObject({ code: 'upstream' })
    expect(seen.map((r) => r.at)).toEqual(['nas'])
  })

  it('reach no other machine behind the gateway, unless the server is pinned', async () => {
    for (const path of ['/inside', '/router']) await expect(open(path)).rejects.toMatchObject({ code: 'upstream', message: '文件不在允许的地址上' })
    expect(seen.map((r) => r.path)).toEqual(['/inside', '/router'])
    // There the connection is tried, and nothing answers.
    await expect(openMedia({ url: `${origin(nas)}/inside`, credentials: {}, isPinned: true })).rejects.toMatchObject({ code: 'unreachable' })
  })

  it('pass on the status, the headers and an empty reply', async () => {
    const plain = await listen('plain', (req, res) => {
      if (req.url === '/none') res.writeHead(304, { ETag: '"a"' }).end()
      else res.writeHead(416, { 'Content-Range': 'bytes */4', 'Content-Type': 'audio/flac' }).end()
    })
    const get = (path: string, method = 'GET') => openMedia({ url: `${origin(plain)}${path}`, credentials: {} }, { method })
    const none = await get('/none')
    expect([none.status, none.headers.get('etag'), none.body]).toEqual([304, '"a"', null])
    const beyond = await get('/beyond', 'HEAD')
    expect([beyond.status, beyond.headers.get('content-range'), beyond.url]).toEqual([416, 'bytes */4', `${origin(plain)}/beyond`])
    plain.closeAllConnections()
    plain.close()
  })

  it('survive a reply that is none', async () => {
    let line = ''
    const odd = createSocketServer((socket) => { socket.once('data', () => { socket.end(line) }).on('error', () => {}) })
    await new Promise<void>((resolve) => { odd.listen(0, '127.0.0.1', resolve) })
    const url = `http://127.0.0.1:${(odd.address() as AddressInfo).port}/`
    const code = () => openMedia({ url, credentials: {} }).then(() => null, (error: { code: string }) => error.code)
    line = 'HTTP/1.1 999 Odd\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
    expect(await code()).toBe('upstream')
    for (line of ['HTTP/1.1 101 Switching\r\nUpgrade: x\r\nConnection: Upgrade\r\n\r\n', 'nonsense', '']) expect(await code()).toBe('unreachable')
    odd.close()
  })

  it('stop when the listener hangs up, before the reply and during it', async () => {
    let closed = 0
    const slow = await listen('slow', (req, res) => {
      res.on('close', () => { closed++ })
      if (req.url === '/begun') res.write('so')
    })
    const waiting = new AbortController()
    const unanswered = openMedia({ url: `${origin(slow)}/silent`, credentials: {} }, { signal: waiting.signal })
    setTimeout(() => waiting.abort(), 50)
    await expect(unanswered).rejects.toMatchObject({ name: 'AbortError' })
    const during = new AbortController()
    const begun = await openMedia({ url: `${origin(slow)}/begun`, credentials: {} }, { signal: during.signal })
    setTimeout(() => during.abort(), 50)
    await expect(begun.text()).rejects.toThrow()
    await vi.waitFor(() => expect(closed).toBe(2))
    await expect(openMedia({ url: `${origin(slow)}/silent`, credentials: {} }, { timeout: 50 })).rejects.toMatchObject({ code: 'unreachable' })
    slow.closeAllConnections()
    slow.close()
  })

  it('never follow a redirect with an API call', async () => {
    expect((await fetchText(`${origin(nas)}/cloud`)).status).toBe(302)
    expect(seen).toHaveLength(1)
  })

  it('tell a server that is not there from one that refuses', async () => {
    const gone = await listen('gone', (_, res) => res.end())
    const address = origin(gone)
    await new Promise((resolve) => { gone.close(resolve) })
    await expect(openMedia({ url: address, credentials: {} })).rejects.toMatchObject({ code: 'unreachable', message: '无法连接服务器' })
    await expect(fetchText(address)).rejects.toMatchObject({ code: 'unreachable' })
  })
})

describe('mapLimited', () => {
  it('keeps the order and the limit', async () => {
    let running = 0
    let most = 0
    const results = await mapLimited([5, 1, 3, 2, 4], 2, async (n) => {
      most = Math.max(most, ++running)
      await new Promise((resolve) => setTimeout(resolve, n))
      running--
      return n * 10
    })
    expect(results).toEqual([50, 10, 30, 20, 40])
    expect(most).toBe(2)
  })
})
