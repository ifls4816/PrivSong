import { describe, expect, it } from 'vitest'
import { FnosSource, normalizeFnosAddress, passwordDigest, signature, toTrack, type SignedParts } from '../server/fnos'

interface Cases {
  addresses: [raw: string, normalized: string][]
  badAddresses: string[]
  password: [password: string, digest: string]
  signatures: (SignedParts & { sign: string })[]
}

// The one line of tests/fixtures/fnos-protocol.json. Every client carries its own copy, so each can be
// built alone; scripts/check-parity.ps1 compares them.
const cases: Cases = JSON.parse(String.raw`{"addresses":[["192.168.1.5","http://192.168.1.5:5666/"],["192.168.1.5:8000","http://192.168.1.5:8000/"],["10.0.0.2:5667","https://10.0.0.2:5667/"],["nas.local","http://nas.local:5666/"],["localhost:5666","http://localhost:5666/"],["172.32.0.1","https://172.32.0.1/"],["nas.example.com","https://nas.example.com/"],["nas.example.com:5666","http://nas.example.com:5666/"],[" http://nas.example.com:8080/music/ ","http://nas.example.com:8080/"],["https://nas.example.com:5667/music/login","https://nas.example.com:5667/"],["https://example.com/nas/music","https://example.com/nas/"],["https://example.com/nas","https://example.com/nas/"]],"badAddresses":["","http://","http://user:pw@nas.local/","https://nas.example.com/?a=1"],"password":["中文 Pass+1","29293f9d6671c9cd755d1b2d41623dd853786f0c5f727188eecbb2453c206d23"],"signatures":[{"method":"GET","path":"/music/api/v1/track/list","query":{"size":"200","page":"1","sort":"title,asc"},"body":"","nonce":"123456","timestamp":"1767225600000","sign":"20b4951e3c403285b7c2e8d4bf41029b"},{"method":"GET","path":"/music/api/v1/search/track","query":{"q":"周杰伦 C++ & 100%","page":"1","size":"50"},"body":"","nonce":"654321","timestamp":"1767225600123","sign":"09b6ef21eb9171e59416679dc3287e45"},{"method":"GET","path":"/music/api/v1/user/me","query":{},"body":"","nonce":"100000","timestamp":"1767225600456","sign":"47efff9ef4a2feceb0b8beba77fd43b9"},{"method":"POST","path":"/music/api/v1/favorite-track/create","query":{},"body":"{\"trackGUID\":\"0cc175b9c0f1b6a831c399e269772661\"}","nonce":"999999","timestamp":"1767225600789","sign":"4f2e13360132f405121edecfdf7798e0"},{"method":"POST","path":"/music/api/v1/user/logout","query":{},"body":"","nonce":"222222","timestamp":"1767225600999","sign":"9c2f88dc2e3f2190e19b3b3a07082d56"}]}`)

describe('the fnOS protocol, as every client has it', () => {
  it.each(cases.addresses)('takes %j for %s', (raw, normalized) => {
    expect(normalizeFnosAddress(raw)).toBe(normalized)
  })

  it.each(cases.badAddresses)('turns down the address %j', (raw) => {
    expect(() => normalizeFnosAddress(raw)).toThrow('服务器地址无效')
  })

  it('digests a password', () => {
    expect(passwordDigest(cases.password[0])).toBe(cases.password[1])
  })

  it.each(cases.signatures)('signs $method $path', ({ sign, ...parts }) => {
    expect(signature(parts)).toBe(sign)
  })
})

describe('fnOS tracks', () => {
  it('take their fields from where fnOS keeps them', () => {
    const track = toTrack({
      guid: 'g', title: '第一首', isCue: true, coverId: null, duration: 1234, createdAt: 1_767_225_600, accessStatus: 0, discNo: 1, trackNo: 2,
      album: { guid: 'a', name: '现场', coverId: 'album_a' }, artists: [{ name: '林一' }], isFavorite: true,
      audioSpec: { format: 'cue', codec: 'FLAC', bitrate: 911_000 },
    })
    expect(track).toMatchObject({
      id: 'g', album: '现场', albumId: 'a', artists: ['林一'], cover: 'album_a', format: 'flac', bitrate: 911_000, isCue: true,
      favorite: true, duration: 1234, addedAt: 1_767_225_600_000,
    })
    expect(track.unavailable).toBeUndefined()
    expect(toTrack({ guid: 'g', createdAt: 1_767_225_600_000, accessStatus: 3 })).toMatchObject({ addedAt: 1_767_225_600_000, unavailable: true })
  })
})

describe('fnOS media addresses', () => {
  const source = new FnosSource({
    kind: 'fnos', serverUrl: 'https://example.com/nas/', userId: 'u', username: 'u', token: 'mock+1/=', deviceId: 'a'.repeat(32),
  })

  it('carry the token as a cookie, percent-encoded, and never in the address', () => {
    const [request] = source.original('abc')
    expect(request).toEqual({
      url: 'https://example.com/nas/music/api/v1/track/stream?guid=abc', credentials: { Cookie: 'music-token=mock%2B1%2F%3D' }, isPinned: false,
    })
  })
})
