// Mock fnOS music service (under /music), NetEase Cloud Music (under /netease) and Emby server
// (everything else) for the e2e tests.
//   node server.mjs [--port 5666] [--host 127.0.0.1]
import { createServer } from 'node:http'
import { pathToFileURL } from 'node:url'
import { freshState } from './lib/catalog.mjs'
import { createEmby } from './lib/emby.mjs'
import { createFnos } from './lib/fnos.mjs'
import { json, sendFile } from './lib/http.mjs'
import { createNetease, freshNetease } from './lib/netease.mjs'

const fresh = () => ({ ...freshState(), netease: freshNetease() })

const listen = (server, port, host) => new Promise((resolve, reject) => {
  server.once('error', reject)
  server.listen(port, host, () => resolve(server.address().port))
})

export async function startServer({ port = 0, host = '127.0.0.1', maxPageSize } = {}) {
  let state = fresh()
  let cdnPort = 0
  let requestHost = '127.0.0.1'
  // The cloud drive a stream can redirect to: another origin, which must never see the token.
  const cdn = createServer((req, res) => {
    if (req.headers.cookie) state.log.leakedCookies++
    if (req.method === 'POST') state.log.leakedLogins++
    if (req.url.startsWith('/cloud/')) return sendFile(req, res, req.url.slice(7), 'audio/mpeg')
    res.writeHead(404).end()
  })
  cdnPort = await listen(cdn, port ? port + 1 : 0, host)
  const fnos = createFnos({
    state: () => state,
    // Another host name where there is one: cookies don't tell ports apart.
    cdnOrigin: () => `http://${requestHost === '127.0.0.1' ? 'localhost' : requestHost}:${cdnPort}`,
    maxPageSize,
  })
  const emby = createEmby({ state: () => state })
  const netease = createNetease({ state: () => state })
  const server = createServer(async (req, res) => {
    try {
      const url = new URL(req.url, 'http://mock')
      requestHost = (req.headers.host ?? '127.0.0.1').split(':')[0]
      if (url.pathname === '/__mock__/state') {
        return json(res, 200, {
          ...state.log, favorites: state.favorites, history: state.history, playlists: state.playlists, activeTranscodes: [...state.transcodes.keys()],
          netease: { ...state.netease.log, liked: state.netease.liked },
        })
      }
      if (url.pathname === '/__mock__/reset') { state = fresh(); return json(res, 200, {}) }
      // Has one path take its time, until it's called without any.
      if (url.pathname === '/__mock__/slow') { state.slow = Object.fromEntries(url.searchParams); return json(res, 200, {}) }
      if (state.slow?.path && url.pathname.endsWith(state.slow.path)) await new Promise((done) => setTimeout(done, Number(state.slow.ms)))
      if (url.pathname === '/__mock__/expire') { state.tokens.clear(); return json(res, 200, {}) }
      if (url.pathname === '/__mock__/expire-netease') { state.netease.sessions.clear(); return json(res, 200, {}) }
      if (url.pathname.startsWith('/netease/')) return await netease(req, res, url)
      await (url.pathname === '/music' || url.pathname.startsWith('/music/') ? fnos : emby)(req, res, url)
    } catch (error) {
      console.error(error)
      if (!res.headersSent) json(res, 500, { error: String(error) })
    }
  })
  const boundPort = await listen(server, port, host)
  return {
    port: boundPort, origin: `http://127.0.0.1:${boundPort}`, state: () => state,
    close: () => { for (const s of [server, cdn]) { s.closeAllConnections(); s.close() } },
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const option = (name, fallback) => {
    const at = process.argv.indexOf(`--${name}`)
    return at > 0 ? process.argv[at + 1] : fallback
  }
  const { origin } = await startServer({ port: Number(option('port', 5666)), host: option('host', '127.0.0.1') })
  console.log(`mock fnOS and Emby on ${origin} (demo / demo-pass), NetEase on ${origin}/netease`)
}
