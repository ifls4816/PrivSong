import { createReadStream, statSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { join } from 'node:path'

export const MEDIA = fileURLToPath(new URL('../media/', import.meta.url))

export function json(res, status, value, headers = {}) {
  const body = Buffer.from(JSON.stringify(value))
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': body.length, ...headers })
  res.end(body)
}

export async function readBody(req) {
  const chunks = []
  for await (const chunk of req) chunks.push(chunk)
  return Buffer.concat(chunks).toString('utf8')
}

/** One file, whole or as the single byte range asked for. */
export function sendFile(req, res, name, mime, headers = {}) {
  const path = join(MEDIA, name)
  const { size } = statSync(path)
  const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range ?? '')
  const common = { 'Content-Type': mime, 'Accept-Ranges': 'bytes', ...headers }
  if (!range || (!range[1] && !range[2])) {
    res.writeHead(200, { ...common, 'Content-Length': size })
    return req.method === 'HEAD' ? res.end() : createReadStream(path).pipe(res)
  }
  const start = range[1] ? Number(range[1]) : Math.max(0, size - Number(range[2]))
  const end = range[1] && range[2] ? Math.min(Number(range[2]), size - 1) : size - 1
  if (start >= size || start > end) {
    res.writeHead(416, { 'Content-Range': `bytes */${size}` })
    return res.end()
  }
  res.writeHead(206, { ...common, 'Content-Length': end - start + 1, 'Content-Range': `bytes ${start}-${end}/${size}` })
  return req.method === 'HEAD' ? res.end() : createReadStream(path, { start, end }).pipe(res)
}
