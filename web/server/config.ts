import { resolve } from 'node:path'
import type { SourceKind } from '../shared/types'
import { normalizeEmbyAddress } from './emby'
import { normalizeFnosAddress } from './fnos'

export interface Config {
  port: number
  host: string
  dataDir: string
  /** The one server this gateway talks to, when it's pinned to one. */
  fixedServer: { kind: SourceKind; url: string } | null
  /** For tests: a server that stands in for NetEase's. */
  neteaseServer: string | null
}

export function readConfig(env: NodeJS.ProcessEnv): Config {
  const kind = env.PRIVSONG_SERVER_KIND || 'fnos'
  if (kind !== 'fnos' && kind !== 'emby') throw new Error('PRIVSONG_SERVER_KIND must be fnos or emby')
  const port = Number(env.PORT || 5180)
  if (!Number.isInteger(port) || port < 0 || port > 65_535) throw new Error('PORT is not a port number')
  return {
    port,
    host: env.HOST || '0.0.0.0',
    dataDir: resolve(env.PRIVSONG_DATA || 'data'),
    fixedServer: env.PRIVSONG_SERVER
      ? { kind, url: kind === 'fnos' ? normalizeFnosAddress(env.PRIVSONG_SERVER) : normalizeEmbyAddress(env.PRIVSONG_SERVER) }
      : null,
    neteaseServer: env.PRIVSONG_NETEASE_URL?.replace(/\/+$/, '') || null,
  }
}
