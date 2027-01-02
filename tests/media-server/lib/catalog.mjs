// The library both mock servers serve: a few albums with the awkward cases real libraries have.
import { createHash } from 'node:crypto'
import { deflateSync, crc32 } from 'node:zlib'

export const md5 = (text) => createHash('md5').update(text).digest('hex')
export const guid = (kind, name) => md5(`${kind}:${name}`)

const DAY = 86_400_000
const EPOCH = Date.UTC(2026, 0, 1)

const ALBUMS = [
  { name: '晨光', artist: '林一', year: 2019, songs: ['出发', '海风', '山路', '归途', '晨光', '夜航', '灯塔', '渡口'] },
  { name: '北方来信', artist: '林一', year: 2022, songs: ['雪', '旧信', '车站', '长夜', '回声'] },
  { name: 'Paper Planes', artist: 'Ada Reed', year: 2020, songs: ['Lift', 'Paper Planes', 'C++ Blues', 'Undertow', '100% Rain', 'Glide'] },
  { name: '城市漫游', artist: '许念', year: 2021, songs: ['地铁', '天桥', '霓虹', '便利店', '末班车', '雨后', '清晨'] },
  { name: 'Tape Loops', artist: 'Kite & Co', year: 2018, songs: ['Side A', 'Hiss', 'Rewind', 'Side B'] },
  { name: '合唱', artist: '许念', extra: 'Ada Reed', year: 2024, songs: ['对唱', '和声', '尾声'] },
]

const FORMATS = [
  { format: 'flac', codec: 'flac', file: 'tone.flac', mime: 'audio/flac', bitrate: 911_000 },
  { format: 'mp3', codec: 'mp3', file: 'tone.mp3', mime: 'audio/mpeg', bitrate: 320_000 },
  { format: 'm4a', codec: 'aac', file: 'tone.m4a', mime: 'audio/mp4', bitrate: 256_000 },
]

export const MUSIC_ROOT = '/vol1/1000/Music'
export const BOOK_ROOT = '/vol1/1000/Books'

function buildTracks() {
  const tracks = []
  let n = 0
  const add = (album, title, trackNo, extra = {}) => {
    const kind = FORMATS[n % FORMATS.length]
    const artists = [album.artist, ...(album.extra ? [album.extra] : [])]
    tracks.push({
      guid: guid('track', `${album.name}/${title}`), title, artists, album: album.name, albumArtist: album.artist,
      albumGuid: guid('album', album.name), trackNo, discNo: 1, year: album.year, durationMs: 20_000,
      createdAt: EPOCH + n * DAY, updatedAt: EPOCH + n * DAY, path: `${MUSIC_ROOT}/${album.artist}/${album.name}/${title}.${kind.format}`,
      ...kind, isCue: false, accessStatus: 0, ...extra,
    })
    n++
  }
  for (const album of ALBUMS) album.songs.forEach((title, i) => add(album, title, i + 1))
  // One track of a whole-disc file: only the transcode gives the track by itself.
  add({ name: '现场', artist: '林一', year: 2023 }, '现场 第一首', 1, { isCue: true, format: 'cue', codec: 'flac', path: `${MUSIC_ROOT}/林一/现场/现场.flac` })
  // A format no client decodes itself.
  add({ name: '现场', artist: '林一', year: 2023 }, '母带', 2, { format: 'ape', codec: 'ape', file: null, mime: 'audio/x-ape', path: `${MUSIC_ROOT}/林一/现场/母带.ape` })
  // Its file is on a cloud drive: the stream redirects to another host.
  add({ name: '云盘', artist: '许念', year: 2025 }, '云端', 1, { cloud: true })
  // The file has been deleted since the last scan.
  add({ name: '云盘', artist: '许念', year: 2025 }, '丢失的歌', 2, { accessStatus: 3 })
  for (let i = 1; i <= 3; i++) {
    add({ name: '长篇故事', artist: '说书人', year: 2017 }, `第${i}章`, i, {
      book: true, path: `${BOOK_ROOT}/长篇故事/第${i}章.mp3`, ...FORMATS[1],
    })
  }
  return tracks
}

export const LIBRARIES = [
  { guid: guid('library', '音乐'), name: '音乐', path: MUSIC_ROOT },
  { guid: guid('library', '有声书'), name: '有声书', path: BOOK_ROOT },
]

export const USER = { guid: guid('user', 'demo'), name: 'demo', password: 'demo-pass' }

export function freshState() {
  const tracks = buildTracks()
  const id = (title) => tracks.find((t) => t.title === title).guid
  return {
    tracks,
    byId: new Map(tracks.map((t) => [t.guid, t])),
    favorites: [id('海风'), id('Lift'), id('霓虹')],
    history: [id('车站'), id('Glide')],
    playlists: [
      { guid: guid('playlist', '通勤'), name: '通勤', tracks: [id('出发'), id('地铁'), id('Lift')], createdAt: EPOCH, updatedAt: EPOCH },
      { guid: guid('playlist', '安静'), name: '安静', tracks: [id('雪'), id('丢失的歌'), id('Hiss')], createdAt: EPOCH + DAY, updatedAt: EPOCH + DAY },
    ],
    tokens: new Set(),
    transcodes: new Map(),
    // What tests assert on.
    log: { logins: 0, plays: [], heartbeats: {}, transcodes: [], quits: [], badSignatures: [], reports: [], leakedCookies: 0, leakedLogins: 0, streams: [] },
  }
}

export const LYRICS = '[00:00.00]第一句\n[00:05.00]第二句\n[00:10.00]第三句\n[00:15.00]第四句'

/** As many lines as a real song has, more than fit on any screen. */
const LONG_LYRICS = Array.from({ length: 60 }, (_, i) =>
  `[00:${String(Math.floor(i / 3)).padStart(2, '0')}.${['00', '33', '66'][i % 3]}]第 ${i + 1} 行`).join('\n')

export const lyricsOf = (track) => (track?.title === 'Rewind' ? LONG_LYRICS : LYRICS)

/** A solid-colour PNG, its colour taken from the id, so a wrong cover is visible at a glance. */
export function cover(id, size = 200) {
  const side = Math.max(8, Math.min(Number(size) || 200, 800))
  const hash = createHash('md5').update(id).digest()
  const row = Buffer.alloc(1 + side * 3)
  for (let x = 0; x < side; x++) {
    row[1 + x * 3] = hash[0] ^ ((x * 64 / side) | 0)
    row[2 + x * 3] = hash[1]
    row[3 + x * 3] = hash[2]
  }
  const chunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type), data])
    const out = Buffer.alloc(body.length + 8)
    out.writeUInt32BE(data.length, 0)
    body.copy(out, 4)
    out.writeUInt32BE(crc32(body), body.length + 4)
    return out
  }
  const header = Buffer.alloc(13)
  header.writeUInt32BE(side, 0)
  header.writeUInt32BE(side, 4)
  header.set([8, 2, 0, 0, 0], 8)
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', header),
    chunk('IDAT', deflateSync(Buffer.concat(Array(side).fill(row)))), chunk('IEND', Buffer.alloc(0)),
  ])
}
