import { describe, expect, it } from 'vitest'
import { isLoginOver, Netease, request, toStream, toTrack } from '../server/netease'
import { eapi, weapi } from '../server/neteaseCrypto'
import { artistKeys, createMatcher, matchKey, matchVip, withoutBrackets } from '../src/library/match'
import { greeting, refreshPeriod } from '../src/library/netease'
import { simplified } from '../src/library/simplified'
import { track } from './helpers'

/** The reference vectors are the iOS app's (PrivSongTests/NeteaseTests.swift), from NeteaseCloudMusicApi 4.34.1. */
describe('NetEase\'s encryption', () => {
  it('matches the reference for its web page', () => {
    const { params, encSecKey } = weapi('{"ids":"[1974443814]","level":"standard","encodeType":"mp3","trialMode":35,"e_r":false,"csrf_token":"abc"}', '0123456789abcdef')
    expect(params).toBe('SSrIwPnvFDrclHHL+teoDmlIVPBBetbQ4pE5wAEvRVSsi7euemc8/nqbANAynnpaNU1qfX2KjdVFduKrSnkk9cwmjJI3rivbNhp9glw9j2jJFuWiV/11VYsoCEWDI2Dcz3MZ6MC0yEYQw4JpOl8vYsJfNO+/8A4JRoh0wlPKmT0iLbZsJLHqYHwyzAApwzooH266acKzmdk8EQJsKG2oDQ==')
    expect(encSecKey).toBe('35701388baf89fed412e11269b9c76625d095ecaf17f03fa018abe19ea2d38b949debf242ee39a71ca1f6cda71b1b86a45aa909ee27f7e78e267d34e732f0de948206c3340a788d0003372183e2f753c1f78b66ac23d134ac1fc9b993156520ea826b8aa89a962d4491b4b8d7e08738e1da9b07aa39bf4a7ef0b1c210728cd52')
    // Widely published for this key, so an independent check on the RSA step.
    expect(weapi('{}', 'a8LWv2uAtXjzSfkQ').encSecKey).toBe('2d48fd9fb8e58bc9c1f14a7bda1b8e49a3520a67a2300a1f73766caee29f2411c5350bceb15ed196ca963d6a6d0b61f3734f0a0f4a172ad853f16dd06018bc5ca8fb640eaa8decd1cd41f66e166cea7a3023bd63960e656ec97751cfc7ce08d943928e9db9b35400ff3d138bda1ab511a06fbee75585191cabe0e6e63f7350d6')
    expect(weapi('{"keywords":"晴天","e_r":false,"csrf_token":""}', '0123456789abcdef').params)
      .toBe('1jdENuvlwTq/zLehc+Lm/z8lgjJttJCr3xml9+Yuc/zN1903IWwOd8T66CGOSPvkhBapNVBUgOiNji4uWgOhBZthEU0eriyv9XmTSDaKxhhzHglVf52SI/SNUZVvlO1c')
    expect(weapi('{}').params).not.toBe(weapi('{}').params)
  })

  it('matches the reference for its desktop client', () => {
    expect(eapi('/api/login/qrcode/unikey', '{"type":3,"e_r":false,"header":{"os":"pc","appver":"3.1.17.204416"}}'))
      .toBe('1CA81A97B7BAEB099F29A9B99A25CD6E58E7BA5B35F25231033065C776830C0ACD212933C9432002B586ED0F458155F6B6F5729A107EC7833927084215B21EAFE57C859A1118A73A46DD97F4AAF9887DA706B04D708346EAB34D2187BD3E8C9DCAD1BCB696E0A276F908384F43CDF64642B961248E58411A76DAC9B6A370BACD380DD314993B6601E592110401C38A7D751DE8A0B2EC272FF09D43547A3E9BF6')
  })
})

describe('requests to NetEase', () => {
  const device = { deviceId: 'DEVICE', nuid: 'nuid', nnid: 'nuid,1', wnmcid: 'abcdef.1.01.0', nmtid: '00Otest' }
  const login = { MUSIC_U: 'secret+value', __csrf: 'csrf123' }

  it('look like its web page\'s', () => {
    const { url, headers, body } = request(device, login, 'weapi', '/api/song/enhance/player/url/v1', { ids: '[1]' }, null)
    expect(url).toBe('https://music.163.com/weapi/song/enhance/player/url/v1')
    expect(headers).toMatchObject({ Referer: 'https://music.163.com' })
    expect(body).not.toMatch(/[+/]/)
    expect(new URLSearchParams(body).get('encSecKey')).toHaveLength(256)
    for (const cookie of ['MUSIC_U=secret%2Bvalue', 'os=pc', '__remember_me=true', 'deviceId=DEVICE', '_ntes_nnid=nuid%2C1']) expect(headers.Cookie.split('; ')).toContain(cookie)
  })

  it('look like its desktop client\'s', () => {
    const { url, headers, body } = request(device, login, 'eapi', '/api/login/qrcode/unikey', { type: 3 }, null)
    expect(url).toBe('https://interfacepc.music.163.com/eapi/login/qrcode/unikey')
    expect(body).toMatch(/^params=(?:[0-9A-F]{32})+$/)
    for (const cookie of ['MUSIC_U=secret%2Bvalue', '__csrf=csrf123', 'os=pc', 'NMTID=00Otest', 'versioncode=140']) expect(headers.Cookie.split('; ')).toContain(cookie)
    expect(headers.Cookie).toMatch(/requestId=\d{13}_\d{4}/)
    expect(headers.Cookie).not.toContain('_ntes_nuid')
  })

  it('end the login only when NetEase says so', () => {
    // The same line as in the other clients and tests/fixtures/cloud-login.json.
    const cases: [number, number | null, boolean][] = JSON.parse('[[200,301,true],[200,401,true],[401,null,true],[301,null,false],[200,200,false],[200,null,false],[403,403,false],[503,null,false]]')
    for (const [status, code, over] of cases) expect(isLoginOver(status, code ?? undefined), `${status} ${code}`).toBe(over)
  })

  it('are not made without a login', async () => {
    await expect(new Netease(null, 'http://127.0.0.1:1').songs('daily')).rejects.toMatchObject({ code: 'netease_signed_out', status: 401 })
    await expect(new Netease({ device, cookies: login }, 'http://127.0.0.1:1').songs('daily')).rejects.toMatchObject({ code: 'unreachable' })
  })
})

describe('what NetEase sends', () => {
  it('is read under the current names and the older ones', () => {
    expect(toTrack({
      id: 1974443814, name: ' 晴天 ', ar: [{ name: '周杰伦' }, { name: null }], al: { name: '叶惠美', picUrl: 'http://p1.music.126.net/x.jpg' }, dt: 269_000, fee: 1, h: { br: 999_000 },
    }, 'daily')).toEqual({
      id: 'netease:1974443814', title: '晴天', artists: ['周杰伦'], albumArtist: '周杰伦', album: '叶惠美', duration: 269_000,
      cover: 'netease:http://p1.music.126.net/x.jpg', format: 'mp3', bitrate: 320_000, netease: { source: 'daily', vip: true },
    })
    expect(toTrack({
      id: '33894312', name: '情非得已', artists: [{ name: '庾澄庆' }], album: { name: '' }, duration: '267000', privilege: { fee: 8 }, l: { br: 128_000 }, m: { br: '192000' }, h: null,
    }, 'radar')).toMatchObject({ id: 'netease:33894312', album: undefined, cover: undefined, duration: 267_000, bitrate: 192_000, netease: { source: 'radar', vip: false } })
    expect(toTrack({ name: '没有编号' }, 'radar')).toBeNull()
  })

  it('says whether a stream is the whole song', () => {
    const url = 'https://m701.music.126.net/a.mp3'
    const read = (entry: Record<string, unknown>) => toStream(entry, 200_000, (address) => address === url)
    expect(read({ url, code: 200, time: 200_000 })).toEqual({ url, trial: false, duration: 200_000 })
    expect(read({ url, time: 200_000, freeTrialPrivilege: { userConsumable: true } })).toMatchObject({ trial: false })
    expect(read({ url, code: 200, time: 30_000, freeTrialInfo: {} })).toMatchObject({ trial: true, duration: 30_000 })
    expect(read({ url, code: 200, time: 190_000 })).toMatchObject({ trial: true })
    for (const none of [{}, { url: null, code: 404 }, { url, code: 404 }, { url: 'https://elsewhere.example/a.mp3', code: 200 }]) expect(read(none)).toBeNull()
  })

  it('is only fetched from NetEase\'s own hosts, and without the login', () => {
    const client = new Netease(null, null)
    const refused = ['https://elsewhere.example/a', 'https://evil126.net/a', 'https://m7.music.126.net:8443/a', 'https://u:p@m7.music.126.net/a', 'ftp://m7.music.126.net/a', 'http://127.0.0.1/a', 'nonsense']
    for (const address of refused) expect(() => client.file(address), address).toThrow('没有这个文件')
    const file = client.file('http://m701.music.126.net/a.mp3')
    expect(file).toMatchObject({ url: 'http://m701.music.126.net/a.mp3', credentials: {} })
    expect([file.allows!(new URL('https://m8.music.126.net/b')), file.allows!(new URL('http://192.168.1.1/'))]).toEqual([true, false])
    expect(client.cover('netease:http://p1.music.126.net/x.jpg?param=50y50', 200)?.url).toBe('https://p1.music.126.net/x.jpg?param=200y200')
    expect(client.cover('album_1', 200)).toBeNull()
  })
})

describe('the lists', () => {
  it('are out of date by Beijing\'s clock', () => {
    const at = (time: string) => Date.parse(`${time}+08:00`)
    expect(['2025-11-30T00:30', '2025-11-30T05:59', '2025-11-30T06:00'].map((time) => refreshPeriod('daily', at(time)))).toEqual(['2025-11-29', '2025-11-29', '2025-11-30'])
    expect(['2025-11-29T22:30', '2025-11-30T00:30', '2025-11-30T06:00'].map((time) => refreshPeriod('radar', at(time))))
      .toEqual(['2025-11-29 06:00', '2025-11-30 00:00', '2025-11-30 06:00'])
    expect(refreshPeriod('likes', at('2025-11-30T06:00'))).toBe(refreshPeriod('likes', at('2026-11-30T06:00')))
  })

  it('come with a greeting', () => {
    expect([4, 5, 11, 13, 18].map(greeting)).toEqual(['晚上好', '早上好', '中午好', '下午好', '晚上好'])
  })
})

describe('finding VIP songs in the library', () => {
  const song = (id: string, title: string, artist: string) => track(id, { title, artists: artist ? [artist] : [] })
  const like = (id: number, title: string, artist: string, vip: boolean) => ({ ...song(`netease:${id}`, title, artist), netease: { source: 'likes' as const, vip } })

  it('goes by title and artist, and greys out the rest', () => {
    const library = [
      song('a1', '晴天', '周杰伦'), song('a2', '七里香', '周杰伦/费玉清'), song('a3', '稻香', '别的歌手'),
      { ...song('a4', 'Hello World', ''), albumArtist: 'Adele' }, song('a5', '说好的幸福呢', '周杰倫'), song('a6', 'Hello', 'Adele'),
    ]
    const { tracks, fromLibrary } = matchVip([
      like(1, '晴天', '周杰伦', true), like(2, '七里香 (Live)', '周杰伦', true), like(3, '稻香', '周杰伦', true), like(4, '免费歌', '某人', false),
      like(5, 'ＨＥＬＬＯ ｗｏｒｌｄ!', 'ADELE', true), like(6, '晴天', '周杰伦', true), like(7, '說好的幸福呢', '周杰伦', true), like(8, 'Hello', 'Lionel Richie', true),
    ], createMatcher(library, simplified))
    expect(tracks.map((t) => t.id)).toEqual(['a1', 'a2', 'netease:3', 'netease:4', 'a4', 'a5', 'netease:8'])
    expect(tracks.filter((t) => t.unavailable).map((t) => t.id)).toEqual(['netease:3', 'netease:8'])
    expect([...fromLibrary]).toEqual(['a1', 'a2', 'a4', 'a5'])
  })

  it('compares what matters of a name', () => {
    expect(matchKey('ＨＥＬＬＯ ｗｏｒｌｄ!', simplified)).toBe('helloworld')
    expect([withoutBrackets('七里香 (Live)【伴奏】'), withoutBrackets('Intro (unfinished')]).toEqual(['七里香 ', 'Intro (unfinished'])
    expect(artistKeys(['周杰倫/費玉清'], simplified)).toEqual(['周杰伦费玉清', '周杰伦', '费玉清'])
  })
})
