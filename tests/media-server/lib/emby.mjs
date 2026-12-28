// The part of Emby the clients use, serving the same library, so both sources run the same tests.
import { LIBRARIES, USER, cover, guid, md5 } from './catalog.mjs'
import { contentType } from './media.mjs'
import { json, readBody, sendFile } from './http.mjs'

const CORS = {
  'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*, Authorization, X-Emby-Authorization, X-Emby-Token, Content-Type, Range',
  'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS', 'Access-Control-Expose-Headers': 'Content-Range, Accept-Ranges, Content-Length',
}

function itemJson(state, t, extra = {}) {
  const favorite = state.favorites.includes(t.guid)
  const playedAt = state.history.indexOf(t.guid)
  return {
    Id: t.guid, Name: t.title, SortName: t.title, Type: 'Audio', MediaType: 'Audio', IsFolder: false,
    Album: t.album, AlbumId: guid('album', t.album), AlbumPrimaryImageTag: 'a1', Artists: t.artists, AlbumArtist: t.albumArtist,
    IndexNumber: t.trackNo, ParentIndexNumber: t.discNo, ProductionYear: t.year, RunTimeTicks: t.durationMs * 10_000,
    Container: t.format, Bitrate: t.bitrate, DateCreated: new Date(t.createdAt).toISOString(), ImageTags: { Primary: 't1' },
    UserData: {
      IsFavorite: favorite, PlaybackPositionTicks: 0, PlayCount: playedAt >= 0 ? 1 : 0, Played: false,
      ...(playedAt >= 0 ? { LastPlayedDate: new Date(Date.UTC(2026, 5, 1) - playedAt * 3_600_000).toISOString() } : {}),
    },
    MediaSources: [{ Id: t.guid, Container: t.format, Bitrate: t.bitrate, MediaStreams: [{ Type: 'Audio', Codec: t.codec, BitRate: t.bitrate }] }],
    ...extra,
  }
}

export function createEmby({ state }) {
  // CUE and cloud entries are fnOS cases; Emby lists plain files only.
  const visible = () => state().tracks.filter((t) => !t.isCue && !t.cloud && t.accessStatus === 0)
  const token = (req, url) => /Token="([^"]+)"/.exec(req.headers['x-emby-authorization'] ?? req.headers.authorization ?? '')?.[1]
    ?? req.headers['x-emby-token'] ?? url.searchParams.get('api_key')

  const listing = (res, query, items) => {
    const start = Number(query.StartIndex ?? 0)
    const limit = Number(query.Limit ?? items.length)
    json(res, 200, { Items: items.slice(start, start + limit), TotalRecordCount: items.length }, CORS)
  }

  function items(res, query) {
    if (query.IncludeItemTypes === 'Playlist') {
      return listing(res, query, state().playlists.map((p) => ({ Id: p.guid, Name: p.name, Type: 'Playlist', ChildCount: p.tracks.length, ImageTags: { Primary: 'p1' } })))
    }
    let found = visible()
    const parent = query.ParentId
    const library = LIBRARIES.find((l) => l.guid === parent)
    if (query.Ids) {
      const ids = query.Ids.split(',')
      found = found.filter((t) => ids.includes(t.guid))
    } else if (query.Recursive !== 'true' && parent) {
      if (library) {
        const albums = new Map(found.filter((t) => t.path.startsWith(library.path)).map((t) => [guid('album', t.album), t.album]))
        return listing(res, query, [...albums].map(([Id, Name]) => ({ Id, Name, Type: 'MusicAlbum', IsFolder: true })))
      }
      found = found.filter((t) => guid('album', t.album) === parent)
    } else if (library) found = found.filter((t) => t.path.startsWith(library.path))
    if (query.Filters === 'IsFavorite') found = found.filter((t) => state().favorites.includes(t.guid))
    if (query.SearchTerm) {
      const term = query.SearchTerm.toLowerCase()
      found = found.filter((t) => [t.title, t.album, ...t.artists].some((v) => v.toLowerCase().includes(term)))
    }
    const wanted = query.IncludeItemTypes?.split(',')
    if (wanted && !wanted.includes('Audio')) found = []
    if (query.SortBy?.startsWith('DateCreated')) found = [...found].sort((a, b) => b.createdAt - a.createdAt)
    else if (query.SortBy === 'SortName') found = [...found].sort((a, b) => a.title.localeCompare(b.title, 'zh'))
    listing(res, query, found.map((t) => itemJson(state(), t)))
  }

  return async function handle(req, res, url) {
    const path = url.pathname.replace(/^\/emby(?=\/)/, '')
    const query = Object.fromEntries(url.searchParams)
    if (req.method === 'OPTIONS') { res.writeHead(204, CORS); return res.end() }
    if (path === '/System/Info/Public') {
      return json(res, 200, { Id: guid('server', 'emby'), ServerName: 'mock-emby', Version: '4.9.0.0' }, CORS)
    }
    const image = /^\/Items\/(\w+)\/Images\/Primary$/.exec(path)
    if (image) {
      const body = cover(image[1], query.maxWidth)
      res.writeHead(200, { 'Content-Type': 'image/png', 'Content-Length': body.length, ...CORS })
      return res.end(body)
    }
    const body = await readBody(req)
    const data = body && req.headers['content-type']?.includes('json') ? JSON.parse(body) : {}
    if (path === '/Users/AuthenticateByName') {
      state().log.logins++
      if (data.Username !== USER.name || data.Pw !== USER.password) return json(res, 401, 'Invalid username or password', CORS)
      const issued = md5(`emby-${Date.now()}-${state().log.logins}`)
      state().tokens.add(issued)
      return json(res, 200, { User: { Id: USER.guid, Name: USER.name }, AccessToken: issued, ServerId: guid('server', 'emby') }, CORS)
    }
    if (!state().tokens.has(token(req, url))) return json(res, 401, 'Access token is invalid or expired.', CORS)
    const user = `/Users/${USER.guid}`
    if (path === '/System/Info') return json(res, 200, { Id: guid('server', 'emby'), ServerName: 'mock-emby', Version: '4.9.0.0' }, CORS)
    if (path === user) return json(res, 200, { Id: USER.guid, Name: USER.name }, CORS)
    if (path === `${user}/Views`) {
      return json(res, 200, { Items: LIBRARIES.map((l) => ({ Id: l.guid, Name: l.name, CollectionType: l.name === '有声书' ? 'audiobooks' : 'music' })) }, CORS)
    }
    if (path === `${user}/Items`) return items(res, query)
    const favorite = /^\/Users\/\w+\/FavoriteItems\/(\w+)$/.exec(path)
    if (favorite) {
      state().favorites = state().favorites.filter((id) => id !== favorite[1])
      if (req.method === 'POST') state().favorites.unshift(favorite[1])
      return json(res, 200, {}, CORS)
    }
    if (path === '/Playlists' && req.method === 'POST') {
      const p = { guid: guid('playlist', `${query.Name}/${Date.now()}`), name: query.Name, tracks: query.Ids?.split(',') ?? [], createdAt: Date.now(), updatedAt: Date.now() }
      state().playlists.push(p)
      return json(res, 200, { Id: p.guid }, CORS)
    }
    const entries = /^\/Playlists\/(\w+)\/Items$/.exec(path)
    if (entries) {
      const p = state().playlists.find((x) => x.guid === entries[1])
      if (!p) return json(res, 404, {}, CORS)
      if (req.method === 'POST') { p.tracks.push(...query.Ids.split(',')); return json(res, 200, {}, CORS) }
      if (req.method === 'DELETE') {
        const drop = new Set(query.EntryIds.split(','))
        p.tracks = p.tracks.filter((_, i) => !drop.has(String(i + 1)))
        return json(res, 200, {}, CORS)
      }
      return listing(res, query, p.tracks.map((id, i) => itemJson(state(), state().byId.get(id), { PlaylistItemId: String(i + 1) })))
    }
    if (path === '/Items/Delete' || (req.method === 'DELETE' && /^\/Items\/\w+$/.test(path))) {
      const id = query.Ids ?? path.split('/')[2]
      state().playlists = state().playlists.filter((p) => p.guid !== id)
      return json(res, 200, {}, CORS)
    }
    const item = /^(?:\/Users\/\w+)?\/Items\/(\w+)$/.exec(path)
    if (item) {
      const p = state().playlists.find((x) => x.guid === item[1])
      if (!p) return json(res, 404, {}, CORS)
      if (req.method === 'POST') p.name = data.Name
      return json(res, 200, { Id: p.guid, Name: p.name, Type: 'Playlist' }, CORS)
    }
    if (path.startsWith('/Sessions/Playing')) {
      state().log.reports.push({ event: path.slice(9), id: data.ItemId, ticks: data.PositionTicks ?? 0 })
      if (path === '/Sessions/Playing') state().log.plays.push(data.ItemId)
      return json(res, 200, {}, CORS)
    }
    const audio = /^\/(?:Audio|Items)\/(\w+)\/(stream|universal|Download|[\w.]+)$/.exec(path)
    if (audio) {
      const t = state().byId.get(audio[1])
      if (audio[2] === 'universal') {
        state().log.streams.push(`${audio[1]}#hls`)
        return sendFile(req, res, 'hls-flac/preset.m3u8', contentType('preset.m3u8'), CORS)
      }
      if (/^(init|seg\d)\./.test(audio[2])) return sendFile(req, res, `hls-flac/${audio[2]}`, contentType(audio[2]), CORS)
      if (!t?.file) return json(res, 404, {}, CORS)
      state().log.streams.push(t.guid)
      return sendFile(req, res, t.file, t.mime, CORS)
    }
    if (path === '/Videos/ActiveEncodings') return json(res, 200, {}, CORS)
    json(res, 404, { path }, CORS)
  }
}

