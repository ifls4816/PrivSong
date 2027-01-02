// The fnOS music service as the clients use it. Stricter than the real one where that catches
// client mistakes: every API call must be signed, and parameter names are matched to the letter.
import { createHash } from 'node:crypto'
import { FORMATS_BY_NAME, contentType } from './media.mjs'
import { LIBRARIES, USER, cover, guid, lyricsOf, md5 } from './catalog.mjs'
import { json, readBody, sendFile } from './http.mjs'

const SIGN_PREFIX = 'NDzZTVxnRKP8Z0jXg1VAMonaG8akvh'
const API_KEY = '6D5602D4-A342-4799-A0F0-BB795E7167D0'
const API = '/music/api/v1'
const TRANSCODE_CODECS = new Set(['opus', 'flac'])

/** The `authx` signature of one request. A GET signs its sorted query, anything else its body. */
export function signature({ method, path, query, body, nonce, timestamp }) {
  const data = method === 'GET'
    ? Object.keys(query).sort().map((key) => `${key}=${query[key]}`).join('&')
    : body
  return md5([SIGN_PREFIX, path, nonce, timestamp, md5(data), API_KEY].join('_'))
}

const ok = (res, data = null) => json(res, 200, { code: 0, msg: '', data })
const fail = (res, code, msg) => json(res, 200, { code, msg, data: null })

function artist(name) {
  return { guid: guid('artist', name), name, coverId: null }
}

function trackJson(state, t) {
  return {
    guid: t.guid, title: t.title, coverId: `track_${t.guid}`, year: t.year, discNo: t.discNo, trackNo: t.trackNo,
    duration: t.durationMs, isCue: t.isCue, createdAt: t.createdAt, updatedAt: t.updatedAt, accessStatus: t.accessStatus,
    album: { guid: t.albumGuid ?? guid('album', t.album), name: t.album, coverId: `album_${guid('album', t.album)}` },
    artists: t.artists.map(artist), genres: [], hasLyric: true, isFavorite: state.favorites.includes(t.guid),
    audioSpec: { format: t.format, codec: t.codec, bitrate: t.bitrate, sampleRate: 48_000, bitDepth: 16, channel: 2, duration: t.durationMs, size: 1, path: t.path },
  }
}

function playlistJson(p) {
  const { guid: id, name, createdAt, updatedAt } = p
  return { guid: id, name, coverId: p.coverId ?? null, trackCount: p.tracks.length, createdAt, updatedAt }
}

const SORTS = {
  title: (t) => t.title, createdAt: (t) => t.createdAt, updatedAt: (t) => t.updatedAt, trackNo: (t) => t.trackNo,
}

function sorted(items, sort) {
  const [field, direction] = (sort ?? '').split(',')
  const key = SORTS[field]
  if (!key) return items
  const compare = (a, b) => (typeof key(a) === 'number' ? key(a) - key(b) : key(a).localeCompare(key(b), 'zh'))
  return [...items].sort((a, b) => (direction === 'desc' ? -compare(a, b) : compare(a, b)))
}

export function createFnos({ state, cdnOrigin, now = Date.now, maxPageSize = 300 }) {
  const page = (res, query, items, map) => {
    const number = Number(query.page ?? 1)
    const size = Math.min(Number(query.size ?? 50), maxPageSize)
    if (!(number >= 1) || !(size >= 1)) return fail(res, 100001, 'INVALID ARGS')
    const list = sorted(items, query.sort).slice((number - 1) * size, number * size).map(map)
    return ok(res, { list, total: items.length, sort: query.sort ?? '' })
  }
  const tracks = (res, query, ids) =>
    page(res, query, ids.map((id) => state().byId.get(id)).filter(Boolean), (t) => trackJson(state(), t))

  const cookie = (req, name) => {
    for (const part of (req.headers.cookie ?? '').split(';')) {
      const [key, ...value] = part.trim().split('=')
      if (key === name) return decodeURIComponent(value.join('='))
    }
    return null
  }

  function signed(req, path, query, body) {
    const given = new URLSearchParams(req.headers.authx ?? '')
    const expected = signature({ method: req.method, path, query, body, nonce: given.get('nonce'), timestamp: given.get('timestamp') })
    return given.get('sign') === expected && Math.abs(now() - Number(given.get('timestamp'))) < 600_000
  }

  const routes = {
    'GET /sys/config': (_, res) => ok(res, {
      nasOAuth: { clientId: 'MOCKCLIENT' }, serverGUID: guid('server', 'fnos'), serverName: 'mock-fnos',
      serverVersion: '1.1.19', mediasrvVersion: '0.8.45', capabilities: { folderView: true, libraryReconnect: true },
    }),
    'GET /initialization/state': (_, res) => ok(res, { initialized: true }),
    'GET /user/me': (_, res) => ok(res, { guid: USER.guid, name: USER.name, role: 'member' }),
    'POST /user/logout': (req, res) => { state().tokens.delete(cookie(req, 'music-token')); ok(res) },
    'GET /shared-library/list': (_, res) => ok(res, { list: LIBRARIES.map((l) => ({ ...l, accessStatus: 0 })) }),
    'GET /track/list': (_, res, { query }) => tracks(res, query, state().tracks.map((t) => t.guid)),
    'GET /favorite-track/list': (_, res, { query }) => tracks(res, query, state().favorites),
    'GET /play-history/list': (_, res, { query }) => tracks(res, query, state().history),
    'GET /track/metadata': (_, res, { query }) => {
      const t = state().byId.get(query.guid)
      if (!t) return fail(res, 100005, 'NOT FOUND')
      const track = trackJson(state(), t)
      ok(res, { track, audioSpec: track.audioSpec })
    },
    'GET /playlist/list': (_, res) => ok(res, { list: state().playlists.map(playlistJson), total: state().playlists.length }),
    'GET /playlist/detail': (_, res, { query }) => {
      const p = state().playlists.find((x) => x.guid === query.guid)
      p ? ok(res, playlistJson(p)) : fail(res, 100005, 'NOT FOUND')
    },
    'GET /track/playlist-detail/list': (_, res, { query }) => {
      const p = state().playlists.find((x) => x.guid === query.playlistGUID)
      p ? tracks(res, query, p.tracks) : fail(res, 100005, 'NOT FOUND')
    },
    'POST /playlist/create': (_, res, { data }) => {
      const name = data.name?.trim()
      if (!name || name.length > 32) return fail(res, 100001, 'INVALID ARGS')
      if (state().playlists.some((p) => p.name === name)) return fail(res, 160001, 'PLAYLIST NAME EXISTS')
      const p = { guid: guid('playlist', `${name}/${now()}`), name, coverId: data.coverId ?? null, tracks: [], createdAt: now(), updatedAt: now() }
      state().playlists.push(p)
      ok(res, playlistJson(p))
    },
    'POST /playlist/edit': (_, res, { data }) => {
      const p = state().playlists.find((x) => x.guid === data.guid)
      if (!p) return fail(res, 100005, 'NOT FOUND')
      if (state().playlists.some((x) => x !== p && x.name === data.name)) return fail(res, 160001, 'PLAYLIST NAME EXISTS')
      p.name = data.name
      p.coverId = data.coverId ?? null
      ok(res)
    },
    'POST /playlist/delete': (_, res, { data }) => {
      state().playlists = state().playlists.filter((p) => p.guid !== data.guid)
      ok(res)
    },
    'POST /playlist/add-track': (_, res, { data }) => {
      const p = state().playlists.find((x) => x.guid === data.guid)
      if (!p || !Array.isArray(data.trackGUIDs)) return fail(res, 100001, 'INVALID ARGS')
      for (const id of data.trackGUIDs) if (state().byId.has(id) && !p.tracks.includes(id)) p.tracks.push(id)
      ok(res)
    },
    'POST /playlist/remove-track': (_, res, { data }) => {
      const p = state().playlists.find((x) => x.guid === data.guid)
      if (!p || !Array.isArray(data.trackGUIDs)) return fail(res, 100001, 'INVALID ARGS')
      p.tracks = p.tracks.filter((id) => !data.trackGUIDs.includes(id))
      ok(res)
    },
    'POST /favorite-track/create': (_, res, { data }) => {
      if (!state().byId.has(data.trackGUID)) return fail(res, 100005, 'NOT FOUND')
      if (!state().favorites.includes(data.trackGUID)) state().favorites.unshift(data.trackGUID)
      ok(res)
    },
    'POST /favorite-track/delete': (_, res, { data }) => {
      state().favorites = state().favorites.filter((id) => id !== data.trackGUID)
      ok(res)
    },
    'GET /search/track': (_, res, { query }) => {
      const term = (query.q ?? '').toLowerCase()
      if (!term) return fail(res, 100001, 'INVALID ARGS')
      const hits = state().tracks.filter((t) => [t.title, t.album, ...t.artists].some((v) => v.toLowerCase().includes(term)))
      tracks(res, query, hits.map((t) => t.guid))
    },
    'GET /lyric/list': (_, res, { query }) => {
      if (!state().byId.has(query.trackGUID)) return fail(res, 100005, 'NOT FOUND')
      const id = guid('lyric', query.trackGUID)
      ok(res, { list: [{ guid: 'other', content: '别的歌词', isLRC: false, offset: 0 }, { guid: id, content: lyricsOf(state().byId.get(query.trackGUID)), isLRC: true, offset: 500 }], preferred: id })
    },
    'GET /folder-view/list': (_, res, { query }) => {
      const parent = query.parentPath
      if (!parent) return fail(res, 100001, 'INVALID ARGS')
      const inside = state().tracks.filter((t) => t.path.startsWith(`${parent}/`))
      const names = new Set(inside.map((t) => t.path.slice(parent.length + 1)).filter((p) => p.includes('/')).map((p) => p.split('/')[0]))
      const folders = [...names].map((name) => ({
        name, path: `${parent}/${name}`, itemCount: inside.filter((t) => t.path.startsWith(`${parent}/${name}/`)).length, isAdminDeleted: false,
      }))
      const direct = inside.filter((t) => !t.path.slice(parent.length + 1).includes('/'))
      ok(res, { folder: { name: parent.split('/').pop(), path: parent, itemCount: inside.length, folders, tracks: direct.map((t) => trackJson(state(), t)) }, sort: query.sort ?? 'title,asc' })
    },
    'POST /track/transcode': (_, res, { data }) => {
      const t = state().byId.get(data.guid)
      const { codec, bitrate } = data.output ?? {}
      if (!t || t.accessStatus !== 0) return fail(res, 100005, 'NOT FOUND')
      if (!TRANSCODE_CODECS.has(codec)) return ok(res, { status: 'failed', errno: 8192, errmsg: 'unsupported codec' })
      const job = state().transcodes.get(t.guid)
      const goesOn = job?.codec === codec && job.bitrate === bitrate
      state().transcodes.set(t.guid, { codec, bitrate, isReady: goesOn })
      // Getting going takes until it's asked about again.
      if (!goesOn) {
        state().log.transcodes.push({ guid: t.guid, codec, bitrate: bitrate ?? null })
        return ok(res, { status: 'processing' })
      }
      ok(res, { status: 'ready', url: `${API}/track/hls/${t.guid}/preset.m3u8` })
    },
    'POST /track/transcode/heartbeat': (_, res, { data }) => {
      if (!data.timestamp) return fail(res, 100001, 'INVALID ARGS')
      const beats = state().log.heartbeats
      beats[data.guid] = (beats[data.guid] ?? 0) + 1
      ok(res, { status: state().transcodes.has(data.guid) ? 'ready' : 'failed' })
    },
    'POST /track/transcode/quit': (_, res, { data }) => {
      state().transcodes.delete(data.guid)
      state().log.quits.push(data.guid)
      ok(res)
    },
    'POST /event/report': (_, res, { data }) => {
      for (const event of data.events ?? []) {
        if (event.eventType !== 'track_play' || !state().byId.has(event.payload?.trackGUID)) return fail(res, 100001, 'INVALID ARGS')
        state().log.plays.push(event.payload.trackGUID)
        state().history = [event.payload.trackGUID, ...state().history.filter((id) => id !== event.payload.trackGUID)]
      }
      ok(res)
    },
  }

  async function login(res, data) {
    const hash = createHash('sha256').update(USER.password).digest('hex')
    state().log.logins++
    // Sends the login on to the cloud drive, which no client may let it do.
    if (data.username === 'moved') return res.writeHead(307, { Location: `${cdnOrigin()}/login` }).end()
    if (data.username !== USER.name || data.password !== hash) return fail(res, 120001, 'UNAUTHORIZED')
    if (!/^[0-9a-f]{32}$/.test(data.deviceId ?? '')) return fail(res, 100001, 'INVALID ARGS')
    const token = `mock+${md5(`${now()}-${state().log.logins}`)}/=`
    state().tokens.add(token)
    ok(res, { userToken: token, user: { guid: USER.guid, name: USER.name, role: 'member' } })
  }

  /** Audio, playlists and covers: fetched by players, which can send a cookie but not sign. */
  function media(req, res, path, query) {
    if (path === '/static/cover') {
      const body = cover(query.coverId ?? '', query.size)
      res.writeHead(200, { 'Content-Type': 'image/png', 'Content-Length': body.length })
      return res.end(body)
    }
    if (path === '/track/stream') {
      const t = state().byId.get(query.guid)
      if (!t || t.accessStatus !== 0) return json(res, 404, { code: 100005, msg: 'NOT FOUND', data: null })
      state().log.streams.push(t.guid)
      if (t.cloud) {
        res.writeHead(302, { Location: `${cdnOrigin()}/cloud/${t.file}` })
        return res.end()
      }
      // The original of a file nothing decodes is noise to every player.
      if (!t.file) {
        res.writeHead(200, { 'Content-Type': t.mime, 'Content-Length': 4096 })
        return res.end(Buffer.alloc(4096, 0x4d))
      }
      return sendFile(req, res, t.file, t.mime)
    }
    const [, id, name] = /^\/track\/hls\/([0-9a-f]+)\/([\w.]+)$/.exec(path) ?? []
    const job = id && state().transcodes.get(id)
    if (!job?.isReady || !FORMATS_BY_NAME.has(name)) return json(res, 404, { code: 100005, msg: 'NOT FOUND', data: null })
    if (name.endsWith('.m3u8')) state().log.streams.push(`${id}#${job.codec}`)
    return sendFile(req, res, `hls-${job.codec}/${name}`, contentType(name), { 'Cache-Control': 'no-store' })
  }

  return async function handle(req, res, url) {
    if (!url.pathname.startsWith(`${API}/`)) {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' })
      return res.end('<!doctype html><title>飞牛音乐</title>')
    }
    const path = url.pathname.slice(API.length)
    const query = Object.fromEntries(url.searchParams)
    const isMedia = path === '/static/cover' || path === '/track/stream' || path.startsWith('/track/hls/')
    const isPublic = ['/sys/config', '/initialization/state', '/user/password-login'].includes(path)
    if (!isPublic && !state().tokens.has(cookie(req, 'music-token'))) {
      return json(res, 401, { code: 99999, msg: 'INVALID TOKEN', data: null })
    }
    if (isMedia) return media(req, res, path, query)
    const body = await readBody(req)
    if (!signed(req, url.pathname, query, body)) {
      state().log.badSignatures.push(`${req.method} ${path}`)
      return fail(res, 100002, 'INVALID SIGN')
    }
    let data = {}
    try { data = body ? JSON.parse(body) : {} } catch { return fail(res, 100001, 'INVALID ARGS') }
    if (req.method === 'POST' && path === '/user/password-login') return login(res, data)
    const route = routes[`${req.method} ${path}`]
    return route ? route(req, res, { query, data }) : json(res, 404, { code: 100005, msg: 'NOT FOUND', data: null })
  }
}
