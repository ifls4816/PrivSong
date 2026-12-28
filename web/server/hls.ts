import { GatewayError } from './errors'

/** What may follow a song's id in a transcode address: a few plain folders and one media file. */
const FILE = /^(?:[\w-]+\/){0,3}[\w-]+\.(?:m3u8|m4s|mp4|m4a|aac|ts)$/
const CREDENTIAL = /^(?:api_key|token|access_?token|x-(?:emby|mediabrowser)-.*)$/i

export const isTranscodeFile = (path: string): boolean => FILE.test(path)

/**
 * Points a playlist at the gateway. Emby writes the login into every address it lists, so those
 * parameters are dropped here; the gateway adds the login again as a header.
 */
export function rewritePlaylist(text: string, address: string, trackId: string): string {
  const convert = (uri: string): string => {
    const url = new URL(uri, address)
    const folder = `/${trackId.toLowerCase()}/`
    const at = url.pathname.toLowerCase().lastIndexOf(folder)
    const file = url.pathname.slice(at + folder.length)
    if (url.origin !== new URL(address).origin || at < 0 || !isTranscodeFile(file)) {
      throw new GatewayError('upstream', '服务器返回了无法识别的播放列表')
    }
    for (const name of [...url.searchParams.keys()]) if (CREDENTIAL.test(name)) url.searchParams.delete(name)
    return `/api/tracks/${trackId}/hls/${file}${url.search}`
  }
  return text.split(/\r?\n/).map((line) => {
    if (line.startsWith('#')) return line.replace(/URI="([^"]+)"/g, (_, uri: string) => `URI="${convert(uri)}"`)
    return line.trim() ? convert(line.trim()) : line
  }).join('\n')
}
