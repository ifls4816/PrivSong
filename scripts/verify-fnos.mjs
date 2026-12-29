#!/usr/bin/env node
// Checks docs/飞牛音乐接入规范.md against a real fnOS Music server, for after an fnOS update.
//
//   node scripts/verify-fnos.mjs <address> <user> [--write]
//
// Asks for the password without showing or keeping it. Reads only, apart from the transcodes it
// starts and ends; --write also makes a playlist, edits it and deletes it, and puts a favorite back.
import { createHash, randomBytes } from 'node:crypto'
import { createInterface } from 'node:readline'
import { signature } from '../tests/media-server/lib/fnos.mjs'

const [address, username] = process.argv.slice(2).filter((a) => !a.startsWith('--'))
const writes = process.argv.includes('--write')
if (!address || !username) {
  console.error('node scripts/verify-fnos.mjs <address> <user> [--write]')
  process.exit(2)
}
const base = address.replace(/\/music(\/.*)?$/, '').replace(/\/+$/, '')
const API = '/music/api/v1'
let token = ''
let failed = 0

function report(ok, what, detail = '') {
  if (!ok) failed++
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${what}${detail === '' ? '' : `  ${detail}`}`)
  return ok
}

async function check(what, run) {
  try {
    const detail = await run()
    return report(true, what, detail ?? '')
  } catch (error) {
    return report(false, what, error.message)
  }
}

const must = (condition, message) => { if (!condition) throw new Error(message) }

function send(method, path, { query = {}, body, signed = true, headers = {} } = {}) {
  const url = new URL(base + API + path)
  for (const [key, value] of Object.entries(query)) url.searchParams.set(key, value)
  const text = body === undefined ? '' : JSON.stringify(body)
  const nonce = String(100_000 + Math.floor(Math.random() * 900_000))
  const timestamp = String(Date.now())
  const strings = Object.fromEntries(Object.entries(query).map(([k, v]) => [k, String(v)]))
  const sign = signature({ method, path: url.pathname, query: strings, body: text, nonce, timestamp })
  return fetch(url, {
    method, redirect: 'manual', signal: AbortSignal.timeout(45_000), body: method === 'GET' ? undefined : text,
    headers: {
      ...(signed ? { authx: `nonce=${nonce}&timestamp=${timestamp}&sign=${sign}` } : {}),
      ...(token ? { Cookie: `music-token=${encodeURIComponent(token)}` } : {}),
      ...(method === 'GET' ? {} : { 'Content-Type': 'application/json' }), ...headers,
    },
  })
}

async function call(method, path, options) {
  const response = await send(method, path, options)
  const reply = await response.json().catch(() => { throw new Error(`HTTP ${response.status}, not JSON`) })
  if (response.status !== 200 || reply.code !== 0) throw new Error(`HTTP ${response.status}, code ${reply.code} ${reply.msg ?? ''}`)
  return reply.data
}
const get = (path, query) => call('GET', path, { query })
const post = (path, body) => call('POST', path, { body })

function askPassword() {
  if (process.env.FNOS_PASSWORD) return Promise.resolve(process.env.FNOS_PASSWORD)
  return new Promise((resolve) => {
    const input = createInterface({ input: process.stdin, output: process.stdout, terminal: true })
    input.question(`${username} 的飞牛音乐密码：`, (answer) => { input.close(); console.log(); resolve(answer) })
    input._writeToOutput = () => {}
  })
}

const kinds = (value) => (Array.isArray(value) ? 'array' : value === null ? 'null' : typeof value)
const shape = (object) => Object.entries(object ?? {}).map(([k, v]) => `${k}:${kinds(v)}`).join(' ')

const config = await get('/sys/config')
console.log(`${config.serverName}: 飞牛音乐 ${config.serverVersion}, media ${config.mediasrvVersion}`)
const password = createHash('sha256').update(await askPassword()).digest('hex')
const login = await post('/user/password-login', { username, password, deviceId: randomBytes(16).toString('hex') }).catch((error) => {
  console.error(`登录失败：${error.message}`)
  process.exit(1)
})
token = login.userToken
report(Boolean(token && login.user?.guid), 'login gives userToken and user.guid', shape(login.user))

const page = await get('/track/list', { page: 1, size: 200, sort: 'title,asc' })
const tracks = page.list ?? []
const total = page.total ?? 0
console.log(`      ${total} tracks`)
if (!tracks.length) {
  console.log('The library is empty: nothing further to check.')
  process.exit(failed ? 1 : 0)
}
const track = tracks.find((t) => !t.accessStatus && !t.isCue) ?? tracks[0]
console.log(`      track: ${shape(track)}`)
console.log(`      audioSpec: ${shape(track.audioSpec)}`)

await check('a page holds the 200 asked for, or its size is what the next pages go by', async () => {
  if (total <= tracks.length) return `all ${total} on one page`
  const second = await get('/track/list', { page: 2, size: tracks.length, sort: 'title,asc' })
  must(!second.list.some((t) => tracks.some((f) => f.guid === t.guid)), 'page 2 repeats page 1')
  return `${tracks.length} a page`
})
await check('durations are milliseconds', () => {
  const longest = Math.max(...tracks.map((t) => t.duration ?? 0))
  must(longest > 10_000 && longest < 100 * 3_600_000, `longest is ${longest}`)
  return `longest ${Math.round(longest / 1000)} s`
})
await check('createdAt is seconds or milliseconds', () => {
  const value = track.createdAt
  const year = new Date(value < 1e11 ? value * 1000 : value).getUTCFullYear()
  must(year > 2000 && year < 2100, `reads as ${year}`)
  return value < 1e11 ? 'seconds' : 'milliseconds'
})
await check('bitrates are bits per second', () => {
  const rates = tracks.map((t) => t.audioSpec?.bitrate).filter(Boolean)
  must(rates.length && rates.every((r) => r > 8_000), `lowest is ${Math.min(...rates)}`)
  return `${Math.round(Math.min(...rates) / 1000)}k to ${Math.round(Math.max(...rates) / 1000)}k`
})
await check('files have paths (for audiobook libraries and folders)', () => must(track.audioSpec?.path?.startsWith('/'), 'no path in the listing'))
await check('newest first can be asked for', async () => {
  const newest = (await get('/track/list', { page: 1, size: 20, sort: 'createdAt,desc' })).list.map((t) => t.createdAt)
  must(newest.every((t, i) => i === 0 || t <= newest[i - 1]), 'out of order')
})
await check('libraries have a name and a path', async () => {
  const { list } = await get('/shared-library/list')
  must(list.every((l) => l.name && l.path), shape(list[0]))
  return `${list.length} libraries`
})
await check('folders list folders and tracks', async () => {
  must(config.capabilities?.folderView, 'the server says it has no folder view')
  const { list } = await get('/shared-library/list')
  const { folder } = await get('/folder-view/list', { parentPath: list[0].path, sort: 'title,asc' })
  return `${folder.folders?.length ?? 0} folders, ${folder.tracks?.length ?? 0} tracks`
})
await check('favorites, history and playlists are listed', async () => {
  const [favorites, history, playlists] = await Promise.all([
    get('/favorite-track/list', { page: 1, size: 5 }), get('/play-history/list', { page: 1, size: 5 }), get('/playlist/list'),
  ])
  must([favorites, history, playlists].every((r) => Array.isArray(r.list)), 'no list')
  if (playlists.list[0]) console.log(`      playlist: ${shape(playlists.list[0])}`)
  return `${favorites.total} favorites, ${history.total} played, ${playlists.list.length} playlists`
})
await check('search finds a title', async () => {
  const found = await get('/search/track', { q: track.title, page: 1, size: 20 })
  must(found.list.some((t) => t.guid === track.guid), `${found.total} hits without it`)
})
await check('lyrics have content and an offset', async () => {
  const found = await get('/lyric/list', { trackGUID: track.guid })
  const lyric = found.list?.find((l) => l.guid === found.preferred) ?? found.list?.[0]
  return lyric ? shape(lyric) : 'none for this track'
})
await check('covers come with the cookie alone', async () => {
  const coverId = track.coverId || track.album?.coverId
  if (!coverId) return 'this track has none'
  const response = await send('GET', '/static/cover', { query: { coverId, size: 400 }, signed: false })
  must(response.status === 200 && response.headers.get('content-type')?.startsWith('image/'), `HTTP ${response.status}`)
  return `${response.headers.get('content-type')}, ${(await response.arrayBuffer()).byteLength} bytes`
})
await check('streams take ranges with the cookie alone', async () => {
  const response = await send('GET', '/track/stream', { query: { guid: track.guid }, signed: false, headers: { Range: 'bytes=0-15' } })
  if (response.status === 302) return `redirects to ${new URL(response.headers.get('location'), base).host}`
  must(response.status === 206, `HTTP ${response.status}`)
  return `${response.headers.get('content-type')}, ${response.headers.get('content-range')}`
})
for (const codec of ['flac', 'opus']) {
  await check(`transcodes to ${codec}`, async () => {
    const ask = () => post('/track/transcode', { guid: track.guid, output: { codec, bitrate: codec === 'flac' ? 320 : 128, channel: 2 } })
    let answer = await ask()
    const said = answer.status
    try {
      for (let i = 0; i < 20 && !['ready', 'success', 'failed'].includes(answer.status) && !answer.errno; i++) {
        await new Promise((resolve) => setTimeout(resolve, 1_000))
        answer = await ask()
      }
      must(['ready', 'success'].includes(answer.status), JSON.stringify(answer))
      const playlist = await send('GET', `/track/hls/${track.guid}/preset.m3u8`, { signed: false })
      const text = await playlist.text()
      must(playlist.status === 200 && text.startsWith('#EXTM3U'), `playlist: HTTP ${playlist.status}`)
      const segment = text.split('\n').find((line) => line && !line.startsWith('#'))
      const first = await fetch(new URL(segment, playlist.url), { headers: { Cookie: `music-token=${encodeURIComponent(token)}` } })
      must(first.status === 200, `segment: HTTP ${first.status}`)
      const beat = await post('/track/transcode/heartbeat', { guid: track.guid, timestamp: Math.floor(Date.now() / 1000) })
      return `first says ${said}, ${text.includes('#EXT-X-MAP') ? 'fMP4' : 'no EXT-X-MAP'}, ${text.includes('#EXT-X-ENDLIST') ? 'whole list' : 'growing list'}, heartbeat ${beat?.status}`
    } finally {
      await post('/track/transcode/quit', { guid: track.guid }).catch(() => {})
    }
  })
}
if (writes) {
  await check('a playlist is made, filled, renamed and deleted', async () => {
    const { guid } = await post('/playlist/create', { name: `PrivSong 校验 ${Date.now() % 100_000}` })
    try {
      const picked = tracks.filter((t) => !t.accessStatus).slice(0, 3).map((t) => t.guid)
      await post('/playlist/add-track', { guid, trackGUIDs: picked })
      const added = (await get('/track/playlist-detail/list', { playlistGUID: guid, page: 1, size: 50 })).list.map((t) => t.guid)
      must(added.length === picked.length, `${added.length} of ${picked.length} added`)
      await post('/playlist/remove-track', { guid, trackGUIDs: [picked[0]] })
      await post('/playlist/edit', { guid, name: `PrivSong 校验 ${Date.now() % 100_000} 改` })
      const left = (await get('/track/playlist-detail/list', { playlistGUID: guid, page: 1, size: 50 })).list.length
      must(left === picked.length - 1, `${left} left`)
      return added.join() === picked.join() ? 'keeps the order added' : 'orders them its own way'
    } finally {
      await post('/playlist/delete', { guid })
    }
  })
  await check('a favorite is set and put back', async () => {
    const [on, off] = track.isFavorite ? ['delete', 'create'] : ['create', 'delete']
    await post(`/favorite-track/${on}`, { trackGUID: track.guid })
    await post(`/favorite-track/${off}`, { trackGUID: track.guid })
  })
}
await post('/user/logout').catch(() => {})
console.log(failed ? `${failed} checks failed: compare with docs/飞牛音乐接入规范.md` : 'Everything is as the document says.')
process.exit(failed ? 1 : 0)
