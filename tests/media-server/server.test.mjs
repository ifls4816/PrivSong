import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { after, before, test } from 'node:test'
import { signature } from './lib/fnos.mjs'
import { startServer } from './server.mjs'

const fixture = JSON.parse(readFileSync(new URL('../fixtures/fnos-protocol.json', import.meta.url)))
let mock, token
before(async () => { mock = await startServer() })
after(() => mock.close())

async function call(method, path, { query = {}, body, headers = {}, raw = false } = {}) {
  const text = body === undefined ? '' : JSON.stringify(body)
  const nonce = '123456', timestamp = String(Date.now())
  const sign = signature({ method, path: `/music/api/v1${path}`, query, body: text, nonce, timestamp })
  const response = await fetch(`${mock.origin}/music/api/v1${path}?${new URLSearchParams(query)}`, {
    method, body: method === 'GET' ? undefined : text, redirect: 'manual',
    headers: { authx: `nonce=${nonce}&timestamp=${timestamp}&sign=${sign}`, ...(token ? { Cookie: `music-token=${encodeURIComponent(token)}` } : {}), ...headers },
  })
  return raw ? response : { status: response.status, ...(await response.json()) }
}

test('signs as the shared cases say', () => {
  for (const c of fixture.signatures) assert.equal(signature(c), c.sign)
})

test('turns down a request without a token, then a wrong password', async () => {
  assert.equal((await call('GET', '/user/me')).status, 401)
  const wrong = await call('POST', '/user/password-login', { body: { username: 'demo', password: 'x', deviceId: 'a'.repeat(32) } })
  assert.equal(wrong.code, 120001)
})

test('signs in and pages through the library', async () => {
  const password = createHash('sha256').update('demo-pass').digest('hex')
  const login = await call('POST', '/user/password-login', { body: { username: 'demo', password, deviceId: 'a'.repeat(32) } })
  assert.equal(login.code, 0)
  token = login.data.userToken
  const first = await call('GET', '/track/list', { query: { page: '1', size: '10', sort: 'title,asc' } })
  assert.equal(first.data.list.length, 10)
  assert.ok(first.data.total > 30)
})

test('rejects a request signed for something else', async () => {
  const response = await call('GET', '/user/me', { headers: { authx: 'nonce=1&timestamp=1&sign=0' } })
  assert.equal(response.msg, 'INVALID SIGN')
})

test('serves ranges, redirects cloud files and needs a transcode before HLS', async () => {
  const track = (title) => mock.state().tracks.find((t) => t.title === title).guid
  const range = await call('GET', '/track/stream', { query: { guid: track('出发') }, headers: { Range: 'bytes=0-3' }, raw: true })
  assert.equal(range.status, 206)
  assert.equal(await range.text(), 'fLaC')
  assert.equal((await call('GET', '/track/stream', { query: { guid: track('云端') }, raw: true })).status, 302)
  const playlist = `/track/hls/${track('母带')}/preset.m3u8`
  assert.equal((await call('GET', playlist, { raw: true })).status, 404)
  const refused = await call('POST', '/track/transcode', { body: { guid: track('母带'), output: { codec: 'aac' } } })
  assert.equal(refused.data.errno, 8192)
  await call('POST', '/track/transcode', { body: { guid: track('母带'), output: { codec: 'flac', bitrate: 320, channel: 2 } } })
  assert.match(await (await call('GET', playlist, { raw: true })).text(), /^#EXTM3U/)
})
