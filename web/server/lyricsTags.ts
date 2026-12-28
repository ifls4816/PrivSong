// Lyrics from an audio file's own tags, reading only the parts of the file it needs: ID3v2 USLT and
// TXXX:LYRICS, FLAC Vorbis comments, MP4 ©lyr. The same rules as the Android client's EmbeddedLyrics.
import { GatewayError } from './errors'
import { openMedia, type UpstreamRequest } from './upstream'

/** Random access to a file. Returns fewer bytes at its end. */
export type ReadBytes = (offset: number, length: number) => Promise<Buffer>

/** Tags bigger than this hold huge covers and aren't read. */
const MAX_BLOCK = 12 * 1024 * 1024
const LYRIC_KEYS = new Set(['LYRICS', 'UNSYNCEDLYRICS', 'UNSYNCED LYRICS', 'LYRIC'])

export async function readEmbeddedLyrics(file: UpstreamRequest): Promise<string | null> {
  return findLyrics(rangeReader(file))
}

/** 64 KB blocks, so that walking a tag's small headers doesn't cost a request each. */
function rangeReader(file: UpstreamRequest): ReadBytes {
  const BLOCK = 64 * 1024
  const blocks = new Map<number, Buffer>()
  const fetchRange = async (offset: number, length: number): Promise<Buffer> => {
    const response = await openMedia(file, { headers: { Range: `bytes=${offset}-${offset + length - 1}` } })
    if (response.status === 416) return Buffer.alloc(0)
    // A 200 is the whole file: reading on to a tag near its end isn't worth it.
    if (response.status !== 206) {
      const whole = response.status === 200 && offset === 0
      if (!whole) await response.body?.cancel()
      if (!response.ok) throw new GatewayError('upstream', '无法读取歌曲文件')
      if (!whole) return Buffer.alloc(0)
    }
    const chunks: Uint8Array[] = []
    let size = 0
    for await (const chunk of response.body ?? []) {
      chunks.push(chunk)
      size += chunk.length
      if (size >= length) break
    }
    return Buffer.concat(chunks).subarray(0, length)
  }
  return async (offset, length) => {
    if (length > BLOCK) return fetchRange(offset, length)
    const parts: Buffer[] = []
    let at = offset
    while (at < offset + length) {
      const start = Math.floor(at / BLOCK) * BLOCK
      let block = blocks.get(start)
      if (!block) blocks.set(start, block = await fetchRange(start, BLOCK))
      const part = block.subarray(at - start, at - start + offset + length - at)
      if (part.length === 0) break
      parts.push(part)
      at += part.length
      if (block.length < BLOCK) break
    }
    return Buffer.concat(parts)
  }
}

/** The lyrics text, or null when the file has none. */
export async function findLyrics(read: ReadBytes): Promise<string | null> {
  let head = await read(0, 12)
  let start = 0
  if (head.length >= 10 && head.toString('latin1', 0, 3) === 'ID3') {
    const tag = await readId3(read, head)
    if (tag.lyrics) return tag.lyrics
    start = tag.end
    head = await read(start, 12)
  }
  if (head.toString('latin1', 0, 4) === 'fLaC') return readFlac(read, start + 4)
  if (head.toString('latin1', 4, 8) === 'ftyp') return readMp4(read)
  return null
}

// ---- ID3v2 ----

const syncsafe = (b: Buffer, o: number): number =>
  ((b[o]! & 0x7f) << 21) | ((b[o + 1]! & 0x7f) << 14) | ((b[o + 2]! & 0x7f) << 7) | (b[o + 3]! & 0x7f)

async function readId3(read: ReadBytes, head: Buffer): Promise<{ lyrics: string | null; end: number }> {
  const major = head[3]!
  const flags = head[5]!
  const size = syncsafe(head, 6)
  const end = 10 + size + (flags & 0x10 ? 10 : 0)
  if (size <= 0 || size > MAX_BLOCK || major < 2 || major > 4) return { lyrics: null, end }
  let tag = await read(10, size)
  if (major < 4 && flags & 0x80) tag = unsynchronise(tag)
  let at = 0
  if (flags & 0x40 && major >= 3 && tag.length >= 4) at = major === 4 ? syncsafe(tag, 0) : 4 + tag.readUInt32BE(0)
  const headerSize = major === 2 ? 6 : 10
  while (at + headerSize <= tag.length && tag[at] !== 0) {
    const id = tag.toString('latin1', at, at + (major === 2 ? 3 : 4))
    const frameSize = major === 2 ? tag.readUIntBE(at + 3, 3) : major === 3 ? tag.readUInt32BE(at + 4) : syncsafe(tag, at + 4)
    const formatFlags = major === 4 ? tag[at + 9]! : 0
    const from = at + headerSize
    if (frameSize <= 0 || from + frameSize > tag.length) break
    let frame = tag.subarray(from, from + frameSize)
    if (formatFlags & 0x01) frame = frame.subarray(4) // data length indicator
    if (formatFlags & 0x02) frame = unsynchronise(frame)
    const text = id === 'USLT' || id === 'ULT' ? lyricsFrame(frame) : id === 'TXXX' || id === 'TXX' ? userTextFrame(frame) : null
    if (text?.trim()) return { lyrics: text, end }
    at = from + frameSize
  }
  return { lyrics: null, end }
}

/** USLT: encoding, language, a terminated description, then the text. */
function lyricsFrame(frame: Buffer): string | null {
  const text = frame.length < 5 ? null : afterTerminator(frame, 4)
  return text === null ? null : decode(frame, text, frame.length)
}

/** A TXXX whose description says it holds lyrics. */
function userTextFrame(frame: Buffer): string | null {
  const text = frame.length < 2 ? null : afterTerminator(frame, 1)
  if (text === null) return null
  const description = decode(frame, 1, text - terminatorWidth(frame)).trim().toUpperCase()
  return LYRIC_KEYS.has(description) ? decode(frame, text, frame.length) : null
}

const terminatorWidth = (frame: Buffer): number => (frame[0] === 1 || frame[0] === 2 ? 2 : 1)

function afterTerminator(frame: Buffer, from: number): number | null {
  const width = terminatorWidth(frame)
  for (let i = from; i + width <= frame.length; i += width) {
    if (frame[i] === 0 && (width === 1 || frame[i + 1] === 0)) return i + width
  }
  return null
}

function decode(frame: Buffer, from: number, to: number): string {
  const bytes = frame.subarray(from, Math.max(from, to))
  const read = (encoding: string) => new TextDecoder(encoding).decode(bytes)
  let text: string
  if (frame[0] === 1) text = read(bytes[0] === 0xfe && bytes[1] === 0xff ? 'utf-16be' : 'utf-16le')
  else if (frame[0] === 2) text = read('utf-16be')
  else if (frame[0] === 3) text = read('utf-8')
  else {
    // Latin-1 by the spec, but Chinese taggers often write UTF-8 or GBK there.
    try {
      text = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
    } catch {
      text = read('gb18030')
    }
  }
  return text.replace(/\0+$/, '')
}

function unsynchronise(data: Buffer): Buffer {
  const out = Buffer.alloc(data.length)
  let size = 0
  for (let i = 0; i < data.length; i++) {
    out[size++] = data[i]!
    if (data[i] === 0xff && data[i + 1] === 0) i++
  }
  return out.subarray(0, size)
}

// ---- FLAC ----

async function readFlac(read: ReadBytes, firstBlock: number): Promise<string | null> {
  let at = firstBlock
  for (let i = 0; i < 64; i++) {
    const header = await read(at, 4)
    if (header.length < 4) return null
    const length = header.readUIntBE(1, 3)
    if ((header[0]! & 0x7f) === 4 && length >= 8 && length <= MAX_BLOCK) return vorbisLyrics(await read(at + 4, length))
    if (header[0]! & 0x80) return null
    at += 4 + length
  }
  return null
}

function vorbisLyrics(block: Buffer): string | null {
  let at = 0
  const next = (): Buffer | null => {
    if (at + 4 > block.length) return null
    const length = block.readUInt32LE(at)
    at += 4 + length
    return at > block.length ? null : block.subarray(at - length, at)
  }
  if (!next() || at + 4 > block.length) return null
  const count = block.readUInt32LE(at)
  at += 4
  for (let i = 0; i < count; i++) {
    const comment = next()?.toString('utf8')
    if (comment === undefined) return null
    const equals = comment.indexOf('=')
    const text = comment.slice(equals + 1)
    if (equals > 0 && LYRIC_KEYS.has(comment.slice(0, equals).toUpperCase()) && text.trim()) return text
  }
  return null
}

// ---- MP4 ----

async function readMp4(read: ReadBytes): Promise<string | null> {
  let at = 0
  for (let i = 0; i < 32; i++) {
    const header = await read(at, 16)
    if (header.length < 8) return null
    let size = header.readUInt32BE(0)
    let headerSize = 8
    if (size === 1 && header.length >= 16) { size = Number(header.readBigUInt64BE(8)); headerSize = 16 }
    if (size < headerSize) return null
    if (header.toString('latin1', 4, 8) === 'moov') {
      if (size > MAX_BLOCK) return null
      const box = findBox(await read(at + headerSize, size - headerSize), ['udta', 'meta', 'ilst', '©lyr', 'data'])
      return box && box.length > 8 ? box.toString('utf8', 8).trim() || null : null
    }
    at += size
  }
  return null
}

function findBox(data: Buffer, [wanted, ...rest]: string[]): Buffer | null {
  let at = 0
  while (at + 8 <= data.length) {
    const size = data.readUInt32BE(at)
    if (size < 8 || at + size > data.length) return null
    if (data.toString('latin1', at + 4, at + 8) === wanted) {
      // `meta` is a full box: four more bytes before its children.
      const inside = data.subarray(at + 8 + (wanted === 'meta' ? 4 : 0), at + size)
      return rest.length ? findBox(inside, rest) : inside
    }
    at += size
  }
  return null
}
