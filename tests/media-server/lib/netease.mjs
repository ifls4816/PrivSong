// NetEase Cloud Music as the clients use it, mounted under /netease in place of both of its API
// hosts. Reading a weapi body takes NetEase's private key, so what those requests ask for is told
// from their length here, or doesn't matter to the answer.
import { createCipheriv, createDecipheriv } from 'node:crypto'
import { LYRICS, cover, guid, md5 } from './catalog.mjs'
import { json, readBody, sendFile } from './http.mjs'

const EAPI_KEY = 'e82ckenh8dichen8'
const EAPI_SEPARATOR = '-36cd479b6b5-'
const USER_ID = 90_000_001
const RADAR_ID = 3_136_952_023
const LIKED_ID = 900_001

/** What the stream request answers for a song: a clip, nothing, or without either the whole song. */
const CLIP = 'clip'
const NONE = 'none'
/** The tone everything plays, and what the longer songs say they are. */
const TONE = 20_000
const LONG = 240_000

// Every id has seven digits: see `likes` below.
const SONGS = {
  daily: [
    // Players fetch the next song shortly before the end. Not during this one, so a like is sure to be its own.
    { id: 2000001, name: '日出之前', artist: '沈默', long: true },
    { id: 2000002, name: '慢车', artist: '阿北' },
    // VIP, but NetEase streams it in full from this list.
    { id: 2000003, name: '玻璃海', artist: '沈默', vip: true },
    { id: 2000004, name: '南风', artist: '鹿野' },
    { id: 2000005, name: '纸月亮', artist: '阿北' },
    { id: 2000006, name: '候鸟', artist: '鹿野' },
  ],
  radar: [
    { id: 2000011, name: '回形针', artist: '鹿野' },
    { id: 2000012, name: '暗涌', artist: '沈默', vip: true, stream: CLIP },
    { id: 2000013, name: '白噪音', artist: '阿北', stream: NONE },
    { id: 2000014, name: '天台', artist: '沈默', legacy: true },
    { id: 2000015, name: '绿皮火车', artist: '阿北' },
    { id: 2000016, name: '失眠', artist: '鹿野' },
  ],
  likes: [
    { id: 2000021, name: '星光邮局', artist: '沈默' },
    // The library has this one, by the same artist.
    { id: 2000022, name: '海风', artist: '林一', vip: true, stream: CLIP },
    // And not this one.
    { id: 2000023, name: '独白', artist: '沈默', vip: true, stream: CLIP },
    { id: 2000024, name: '旧唱片', artist: '阿北' },
    { id: 2000025, name: '小镇', artist: '鹿野' },
    { id: 2000026, name: '一九九八', artist: '阿北' },
    { id: 2000027, name: '云游', artist: '鹿野' },
    { id: 2000028, name: '拾光', artist: '沈默' },
  ],
}
const byId = new Map(Object.values(SONGS).flat().map((song) => [song.id, song]))

export const freshNetease = () => ({
  polls: new Map(),
  sessions: new Set(),
  liked: SONGS.likes.map((song) => song.id),
  // What tests assert on.
  log: { logins: 0, heard: [], lyrics: [], likes: [], badRequests: [] },
})

/** How many AES blocks the JSON in a weapi body takes: 16 characters each, and never a full last one. */
const blocks = (text) => Math.floor(text.length / 16) + 1
/** The same from `params`, which is that JSON encrypted, in base64, encrypted again, in base64. */
const blocksIn = (params) => Math.floor(Buffer.from(params, 'base64').length * 3 / 64)
const blocksOf = (values) => blocks(JSON.stringify({ ...values, e_r: false, csrf_token: '0'.repeat(32) }))

const RADAR_BLOCKS = blocksOf({ id: RADAR_ID, n: 100, s: 0, newStyle: true, trialMode: 37 })
// 「false」 is a letter longer than 「true」, which with these ids is what starts another block.
const LIKE_BLOCKS = blocksOf({ userId: USER_ID, trackId: '2000001', like: true })
const UNLIKE_BLOCKS = blocksOf({ userId: USER_ID, trackId: '2000001', like: false })

/** An eapi body as the client meant it; null when it was put together wrongly. */
export function openEapi(path, params) {
  try {
    const cipher = createDecipheriv('aes-128-ecb', EAPI_KEY, null)
    const message = cipher.update(params, 'hex', 'utf8') + cipher.final('utf8')
    const [signedPath, text, digest] = message.split(EAPI_SEPARATOR)
    return signedPath === path && digest === md5(`nobody${path}use${text}md5forencrypt`) ? JSON.parse(text) : null
  } catch { return null }
}

export function sealEapi(path, text) {
  const cipher = createCipheriv('aes-128-ecb', EAPI_KEY, null)
  const message = [path, text, md5(`nobody${path}use${text}md5forencrypt`)].join(EAPI_SEPARATOR)
  return (cipher.update(message, 'utf8', 'hex') + cipher.final('hex')).toUpperCase()
}

export function createNetease({ state }) {
  const own = () => state().netease

  function songJson(base, { id, name, artist, vip, legacy, long, stream }) {
    const album = { id: id * 10, name: `${name} 专辑`, picUrl: `${base}/cover/${id}.png` }
    const length = long || stream === CLIP ? LONG : TONE
    // Some answers still use the older names, and numbers as strings.
    if (legacy) return { id: String(id), name, artists: [{ name: artist }], album, duration: String(length), privilege: { fee: 0 }, l: { br: '128000' } }
    return { id, name, ar: [{ id: 1, name: artist }], al: album, dt: length, fee: vip ? 1 : 8, l: { br: 128_000 }, m: { br: 192_000 }, h: { br: 320_000 } }
  }

  function streamJson(base, { id, long, stream }) {
    if (stream === NONE) return { id, url: null, code: 404, time: 0, freeTrialInfo: null }
    return { id, url: `${base}/media/${id}.mp3`, br: 320_000, code: 200, type: 'mp3', time: long ? LONG : TONE, freeTrialInfo: stream === CLIP ? { start: 60, end: 80 } : null }
  }

  const songs = (base, ids) => ids.map((id) => songJson(base, byId.get(id)))

  /** The song a like is about: the last one heard, or whose words were read, that it changes anything for. */
  function applyLike(liked) {
    const id = [...own().log.heard].reverse().find((heard) => own().liked.includes(heard) !== liked) ?? null
    own().log.likes.push({ id, liked })
    if (id === null) return
    own().liked = own().liked.filter((other) => other !== id)
    if (liked) own().liked.unshift(id)
  }

  const heard = (id) => { if (own().log.heard.at(-1) !== id) own().log.heard.push(id) }

  // Answers by path; `data` is what an eapi body says, `size` how many blocks a weapi body has.
  const open = {
    '/api/login/qrcode/unikey': () => {
      const unikey = guid('netease-key', `${Date.now()}-${own().polls.size}`)
      own().polls.set(unikey, 0)
      return { unikey }
    },
    // Asking is what moves a sign-in on, so a client polling at its own pace gets through it.
    '/api/login/qrcode/client/login': ({ data, res }) => {
      const polls = (own().polls.get(data?.key) ?? 3) + 1
      if (polls > 3) return { code: 800, message: '二维码不存在或已过期' }
      own().polls.set(data.key, polls)
      if (polls === 1) return { code: 801, message: '等待扫码' }
      if (polls === 2) return { code: 802, message: '授权中', nickname: '测试用户' }
      const session = `mock-netease-${md5(data.key)}`
      own().sessions.add(session)
      own().log.logins++
      res.setHeader('Set-Cookie', [`MUSIC_U=${session}; Path=/; HttpOnly`, `__csrf=${md5(session)}; Path=/`])
      return { code: 803, message: '授权登陆成功' }
    },
  }
  const signedIn = {
    '/api/nuser/account/get': ({ base }) => ({
      account: { id: USER_ID }, profile: { userId: USER_ID, nickname: '测试用户', avatarUrl: `${base}/cover/avatar.png` },
    }),
    '/api/v3/discovery/recommend/songs': ({ base }) => ({ data: { dailySongs: SONGS.daily.map((song) => songJson(base, song)) } }),
    '/api/v6/playlist/detail': ({ base, size }) => {
      if (size === RADAR_BLOCKS) {
        return { playlist: { id: RADAR_ID, tracks: SONGS.radar.map((song) => songJson(base, song)), trackIds: SONGS.radar.map(({ id }) => ({ id })) } }
      }
      // As with a long list, the last songs come as ids only.
      const { liked } = own()
      return { playlist: { id: LIKED_ID, tracks: songs(base, liked.slice(0, -2)), trackIds: liked.map((id) => ({ id })) } }
    },
    '/api/user/playlist': () => ({
      playlist: [
        { id: LIKED_ID, name: '测试用户喜欢的音乐', specialType: 5, userId: USER_ID, creator: { userId: USER_ID } },
        { id: LIKED_ID + 1, name: '别的歌单', specialType: 0, userId: USER_ID, creator: { userId: USER_ID } },
      ],
    }),
    '/api/song/like/get': () => ({ ids: own().liked }),
    '/api/song/like': ({ size }) => {
      if (size !== LIKE_BLOCKS && size !== UNLIKE_BLOCKS) return { code: 400, message: '参数错误' }
      applyLike(size === LIKE_BLOCKS)
      return { playlistId: LIKED_ID }
    },
    // Which songs were asked for can't be known, so these two answer for all of them.
    '/api/v3/song/detail': ({ base }) => ({ songs: songs(base, [...byId.keys()]) }),
    '/api/song/enhance/player/url/v1': ({ base }) => ({ data: [...byId.values()].map((song) => streamJson(base, song)) }),
    '/api/song/lyric': ({ data }) => {
      const id = Number(data?.id)
      if (!byId.has(id)) return { code: 400, message: '参数错误' }
      own().log.lyrics.push(id)
      heard(id)
      return { lrc: { version: 1, lyric: LYRICS } }
    },
  }

  function session(req) {
    const value = /(?:^|;\s*)MUSIC_U=([^;]+)/.exec(req.headers.cookie ?? '')?.[1]
    return value !== undefined && own().sessions.has(value)
  }

  return async function handle(req, res, url) {
    const path = url.pathname.slice('/netease'.length)
    const [, folder, name] = /^\/(media|cover)\/(\w+)\.\w+$/.exec(path) ?? []
    // These stand for files on NetEase's CDN, which must never see the login.
    if (folder && req.headers.cookie) state().log.leakedCookies++
    if (folder === 'cover') {
      const body = cover(name, parseInt(url.searchParams.get('param') ?? '', 10))
      res.writeHead(200, { 'Content-Type': 'image/png', 'Content-Length': body.length })
      return res.end(body)
    }
    if (folder === 'media') {
      heard(Number(name))
      return sendFile(req, res, 'tone.mp3', 'audio/mpeg')
    }

    const form = new URLSearchParams(await readBody(req))
    const params = form.get('params') ?? ''
    const [, scheme, endpoint] = /^\/(weapi|eapi)(\/.+)$/.exec(path) ?? []
    const api = `/api${endpoint}`
    const data = scheme === 'eapi' ? openEapi(api, params) : null
    const sound = req.method === 'POST' && (scheme === 'eapi' ? data !== null : /^[0-9a-f]{256}$/.test(form.get('encSecKey') ?? '') && blocksIn(params) > 0)
    if (!sound) {
      own().log.badRequests.push(path)
      return json(res, 200, { code: 400, message: '参数错误' })
    }
    const answer = open[api] ?? signedIn[api]
    if (!answer) return json(res, 404, { code: 404, message: '接口未找到' })
    if (answer === signedIn[api] && !session(req)) return json(res, 200, { code: 301, msg: '需要登录' })
    const body = answer({ data, size: blocksIn(params), base: `http://${req.headers.host}/netease`, res })
    if (body.code === 400) own().log.badRequests.push(path)
    json(res, 200, { code: 200, ...body })
  }
}
