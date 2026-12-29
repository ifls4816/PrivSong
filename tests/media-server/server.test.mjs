import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createCipheriv, createHash } from 'node:crypto'
import { after, before, test } from 'node:test'
import { signature } from './lib/fnos.mjs'
import { sealEapi } from './lib/netease.mjs'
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
  const ask = async () => (await call('POST', '/track/transcode', { body: { guid: track('母带'), output: { codec: 'flac', bitrate: 320, channel: 2 } } })).data.status
  assert.equal(await ask(), 'processing')
  assert.equal((await call('GET', playlist, { raw: true })).status, 404)
  assert.equal(await ask(), 'ready')
  assert.match(await (await call('GET', playlist, { raw: true })).text(), /^#EXTM3U/)
})

let neteaseCookie = ''
const post = async (path, body) => (await fetch(`${mock.origin}/netease${path}`, { method: 'POST', body: new URLSearchParams(body), headers: { Cookie: neteaseCookie } }))
const eapi = (path, values) => post(`/eapi${path}`, { params: sealEapi(`/api${path}`, JSON.stringify(values)) })
async function weapi(path, values) {
  const seal = (text, key) => {
    const cipher = createCipheriv('aes-128-cbc', key, '0102030405060708')
    return cipher.update(text, 'utf8', 'base64') + cipher.final('base64')
  }
  const text = JSON.stringify({ ...values, e_r: false, csrf_token: /__csrf=([^;]*)/.exec(neteaseCookie)?.[1] ?? '' })
  const params = seal(seal(text, '0CoJUm6Qyw8W8jud'), '0123456789abcdef')
  return (await post(`/weapi${path}`, { params, encSecKey: '0'.repeat(256) })).json()
}
const netease = async () => (await (await fetch(`${mock.origin}/__mock__/state`)).json()).netease

test('signs in to NetEase as the code is asked about', async () => {
  assert.equal((await weapi('/nuser/account/get', {})).code, 301)
  assert.equal((await (await post('/eapi/login/qrcode/unikey', { params: 'ABCD' })).json()).code, 400)
  const { unikey } = await (await eapi('/login/qrcode/unikey', { type: 3 })).json()
  const check = () => eapi('/login/qrcode/client/login', { key: unikey, type: 3 })
  assert.equal((await (await check()).json()).code, 801)
  const scanned = await (await check()).json()
  assert.deepEqual([scanned.code, scanned.nickname], [802, '测试用户'])
  const confirmed = await check()
  assert.equal((await confirmed.json()).code, 803)
  neteaseCookie = confirmed.headers.getSetCookie().map((cookie) => cookie.split(';')[0]).join('; ')
  assert.equal((await (await check()).json()).code, 800)
  assert.equal((await weapi('/nuser/account/get', {})).profile.nickname, '测试用户')
})

test('serves the NetEase lists, telling the radar from the likes', async () => {
  const daily = await (await eapi('/v3/discovery/recommend/songs', { ispush: false })).json()
  assert.equal(daily.data.dailySongs.length, 6)
  const radar = await weapi('/v6/playlist/detail', { id: 3136952023, n: 100, s: 0, newStyle: true, trialMode: 37 })
  assert.equal(radar.playlist.tracks[0].name, '回形针')
  const [{ id }] = (await weapi('/user/playlist', { uid: 90000001, limit: 50, offset: 0, includeVideo: true })).playlist
  const { playlist } = await weapi('/v6/playlist/detail', { id, n: 1000, s: 0, newStyle: true })
  assert.deepEqual([playlist.tracks[0].name, playlist.tracks.length, playlist.trackIds.length], ['星光邮局', 6, 8])
})

test('streams NetEase songs, and likes the one last heard', async () => {
  const { data } = await weapi('/song/enhance/player/url/v1', { ids: '[2000001]', level: 'exhigh', encodeType: 'mp3', trialMode: 35 })
  const stream = await fetch(data.find((song) => song.id === 2000001).url, { headers: { Range: 'bytes=0-2' } })
  assert.equal(stream.status, 206)
  await stream.arrayBuffer()
  assert.match((await (await eapi('/song/lyric', { id: '2000001', lv: -1 })).json()).lrc.lyric, /第一句/)
  const like = (liked) => weapi('/song/like', { userId: 90000001, trackId: '2000001', like: liked })
  assert.equal((await like(true)).code, 200)
  assert.equal((await netease()).liked[0], 2000001)
  assert.equal((await like(false)).code, 200)
  const state = await netease()
  assert.ok(!state.liked.includes(2000001))
  assert.deepEqual(state.likes, [{ id: 2000001, liked: true }, { id: 2000001, liked: false }])
})

test('forgets the NetEase logins alone, then everything', async () => {
  await fetch(`${mock.origin}/__mock__/expire-netease`)
  assert.equal((await weapi('/nuser/account/get', {})).code, 301)
  assert.equal((await call('GET', '/user/me')).status, 200)
  await fetch(`${mock.origin}/__mock__/slow?path=/sys/config&ms=300`)
  const before = performance.now()
  assert.equal((await call('GET', '/sys/config')).status, 200)
  assert.ok(performance.now() - before >= 290)
  await fetch(`${mock.origin}/__mock__/reset`)
  assert.equal((await netease()).logins, 0)
  assert.equal((await call('GET', '/user/me')).status, 401)
})
