import type { APIRequestContext } from '@playwright/test'
import { expect, startGateway, test, trackId, type Server } from './fixtures'

const song = trackId('晨光', '海风')

const signIn = (request: APIRequestContext, origin: string, body: object, server?: Server) => request.post('/api/session', {
  headers: { Origin: origin }, data: { kind: 'fnos', server: server?.origin, username: 'demo', password: 'demo-pass', ...body },
})

test.describe('the gateway', () => {
  test('keeps the token to itself', async ({ request, server, baseURL }) => {
    const response = await signIn(request, baseURL!, {}, server)
    expect(response.status()).toBe(200)
    const cookies = response.headersArray().filter((h) => h.name.toLowerCase() === 'set-cookie').map((h) => h.value)
    expect(cookies).toHaveLength(2)
    for (const cookie of cookies) expect(cookie).toMatch(/; Path=\/api; HttpOnly; SameSite=Strict/)
    const library = await (await request.get('/api/library')).text()
    for (const text of [await response.text(), cookies.join(), library]) {
      expect(text).not.toContain('mock+')
      expect(text).not.toContain('mock%2B')
    }
    // Behind a proxy that ends HTTPS the cookie must not travel without it.
    const secure = await request.get('/api/session', { headers: { 'X-Forwarded-Proto': 'https' } })
    expect(secure.headers()['set-cookie']).toContain('; Secure')
  })

  test('takes changes only from its own page', async ({ request, server, baseURL }) => {
    await signIn(request, baseURL!, {}, server)
    const put = (headers: Record<string, string>) => request.put(`/api/favorites/${song}`, { headers })
    expect((await put({ Origin: 'http://elsewhere.example' })).status()).toBe(403)
    expect((await put({ Origin: baseURL!, 'Sec-Fetch-Site': 'cross-site' })).status()).toBe(403)
    expect((await put({ 'Sec-Fetch-Site': 'same-site' })).status()).toBe(403)
    expect((await put({})).status()).toBe(403)
    expect((await put({ Origin: baseURL! })).status()).toBe(200)
  })

  test('serves nothing without a session, and nothing but songs with one', async ({ request, server, baseURL }) => {
    for (const path of ['/library', `/tracks/${song}/stream`, '/cover?id=x&account=y']) {
      const response = await request.get(`/api${path}`)
      expect(response.status(), path).toBe(401)
      expect(await response.json()).toMatchObject({ code: 'signed_out' })
    }
    await signIn(request, baseURL!, {}, server)
    for (const path of [`/tracks/${song}/hls/..%2F..%2Fuser%2Fme`, `/tracks/${song}/hls/x.html`, '/tracks/http:%2F%2Felsewhere.example/stream', '/cover?id=x&account=other']) {
      expect((await request.get(`/api${path}`)).status(), path).toBe(404)
    }
  })

  test('passes ranges through', async ({ request, server, baseURL }) => {
    await signIn(request, baseURL!, {}, server)
    const get = (Range?: string) => request.get(`/api/tracks/${song}/stream`, { headers: Range ? { Range } : {} })
    const whole = await get()
    expect([whole.status(), whole.headers()['accept-ranges'], whole.headers()['content-type']]).toEqual([200, 'bytes', 'audio/mpeg'])
    const size = (await whole.body()).length
    const part = await get('bytes=100-199')
    expect([part.status(), part.headers()['content-range'], (await part.body()).length]).toEqual([206, `bytes 100-199/${size}`, 100])
    const beyond = await get(`bytes=${size}-`)
    expect([beyond.status(), beyond.headers()['content-range']]).toEqual([416, `bytes */${size}`])
  })

  test('says what is wrong with an address', async ({ request, baseURL }) => {
    const answer = async (server: string) => (await signIn(request, baseURL!, { server })).json()
    expect(await answer('http://')).toEqual({ code: 'invalid', message: '服务器地址无效' })
    expect(await answer('127.0.0.1:1')).toEqual({ code: 'unreachable', message: '无法连接服务器' })
    // An Emby where fnOS was expected, or any other site.
    expect(await answer(`${baseURL}/nas`)).toMatchObject({ code: 'upstream' })
  })

  test('can be pinned to one server', async ({ page, server }) => {
    const pinned = await startGateway({ PRIVSONG_SERVER: `${server.origin}/music/`, PRIVSONG_SERVER_KIND: 'fnos' })
    try {
      await page.goto(pinned.url)
      await expect(page.getByRole('heading', { name: '连接飞牛音乐' })).toBeVisible()
      await expect(page.getByLabel('服务器', { exact: true })).toHaveCount(0)
      await page.getByLabel('用户').fill('demo')
      await page.getByLabel('密码').fill('demo-pass')
      await page.getByRole('button', { name: '登录' }).click()
      await expect(page.getByRole('heading', { name: '每日推荐' })).toBeVisible()
    } finally {
      pinned.stop()
    }
  })
})
