import { describe, expect, it } from 'vitest'
import { findLyrics, type ReadBytes } from '../server/lyricsTags'

const file = (data: Buffer): ReadBytes => async (offset, length) => data.subarray(offset, offset + length)
const be32 = (n: number) => { const b = Buffer.alloc(4); b.writeUInt32BE(n); return b }
const le32 = (n: number) => { const b = Buffer.alloc(4); b.writeUInt32LE(n); return b }
const syncsafe = (n: number) => Buffer.from([(n >> 21) & 0x7f, (n >> 14) & 0x7f, (n >> 7) & 0x7f, n & 0x7f])
const latin1 = (text: string) => Buffer.from(text, 'latin1')

const frame = (id: string, payload: Buffer) => Buffer.concat([latin1(id), syncsafe(payload.length), Buffer.alloc(2), payload])
const id3 = (...frames: Buffer[]) => {
  const body = Buffer.concat(frames)
  return Buffer.concat([latin1('ID3'), Buffer.from([4, 0, 0]), syncsafe(body.length), body, Buffer.alloc(64)])
}

describe('lyrics in a file\'s tags', () => {
  it('come from ID3 USLT in UTF-8 and UTF-16', async () => {
    const utf8 = id3(frame('TIT2', Buffer.from('\x03歌名')), frame('USLT', Buffer.concat([latin1('\x03chi\0'), Buffer.from('[00:01.00]你好')])))
    expect(await findLyrics(file(utf8))).toBe('[00:01.00]你好')
    const utf16 = id3(frame('USLT', Buffer.concat([latin1('\x01chi'), Buffer.from([0xff, 0xfe, 0, 0, 0xff, 0xfe]), Buffer.from('你好', 'utf16le')])))
    expect(await findLyrics(file(utf16))).toBe('你好')
  })

  it('come from ID3 TXXX, also as GBK marked Latin-1', async () => {
    const gbk = Buffer.from([0xc4, 0xe3, 0xba, 0xc3])
    expect(await findLyrics(file(id3(frame('TXXX', Buffer.concat([latin1('\0LYRICS\0'), gbk])))))).toBe('你好')
    expect(await findLyrics(file(id3(frame('TXXX', latin1('\0MOOD\0calm')))))).toBeNull()
  })

  it('come from FLAC comments', async () => {
    const comment = (text: string) => { const b = Buffer.from(text); return Buffer.concat([le32(b.length), b]) }
    const comments = Buffer.concat([comment('vendor'), le32(2), comment('TITLE=歌'), comment('lyrics=第一行')])
    const block = (type: number, data: Buffer) => Buffer.concat([be32(data.length + type * 0x1000000), data])
    expect(await findLyrics(file(Buffer.concat([latin1('fLaC'), block(0, Buffer.alloc(34)), block(0x84, comments)])))).toBe('第一行')
  })

  it('come from MP4 after the audio', async () => {
    const box = (type: string, ...inside: Buffer[]) => {
      const body = Buffer.concat(inside)
      return Buffer.concat([be32(body.length + 8), latin1(type), body])
    }
    const lyric = box('©lyr', box('data', Buffer.alloc(8), Buffer.from('歌词')))
    const moov = box('moov', box('mvhd', Buffer.alloc(20)), box('udta', box('meta', Buffer.alloc(4), box('ilst', lyric))))
    expect(await findLyrics(file(Buffer.concat([box('ftyp', Buffer.alloc(8)), box('mdat', Buffer.alloc(500)), moov])))).toBe('歌词')
  })

  it('are none in a file without any', async () => {
    expect(await findLyrics(file(Buffer.alloc(0)))).toBeNull()
    expect(await findLyrics(file(latin1('RIFF....WAVEfmt ')))).toBeNull()
    expect(await findLyrics(file(latin1('fLaC')))).toBeNull()
  })
})
