import { createServer } from 'node:http'
import { fileURLToPath } from 'node:url'
import { createApp } from './app'
import { readConfig } from './config'
import { createStatic } from './static'

const config = readConfig(process.env)
const api = createApp(config)
const serveStatic = createStatic(fileURLToPath(new URL('../client', import.meta.url)))

const server = createServer((req, res) => {
  // Not every request line has an address in it: `GET //` has none.
  if (!URL.canParse(req.url ?? '/', 'http://gateway')) {
    res.writeHead(400, { 'Content-Type': 'text/plain; charset=utf-8' }).end('Bad request')
    return
  }
  const { pathname } = new URL(req.url ?? '/', 'http://gateway')
  if (pathname.startsWith('/api/')) {
    void api(req, res)
    return
  }
  res.setHeader('X-Content-Type-Options', 'nosniff')
  serveStatic(req, res, pathname)
})

server.listen(config.port, config.host, () => {
  const address = server.address()
  console.log(`PrivSong ${__APP_VERSION__} on http://${config.host}:${typeof address === 'object' ? address?.port : config.port}`)
})

for (const signal of ['SIGINT', 'SIGTERM'] as const) {
  process.once(signal, () => {
    server.close(() => process.exit(0))
    // Songs being streamed would otherwise hold the process open for minutes.
    server.closeAllConnections()
  })
}
