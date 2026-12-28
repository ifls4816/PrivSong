import { describe, expect, it } from 'vitest'
import { isTranscodeFile, rewritePlaylist } from '../server/hls'

describe('playlists', () => {
  it('point at the gateway', () => {
    const text = '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:5,\nseg0.m4s\n#EXT-X-ENDLIST'
    expect(rewritePlaylist(text, 'http://nas.local:5666/music/api/v1/track/hls/abc/preset.m3u8', 'abc'))
      .toBe('#EXTM3U\n#EXT-X-MAP:URI="/api/tracks/abc/hls/init.mp4"\n#EXTINF:5,\n/api/tracks/abc/hls/seg0.m4s\n#EXT-X-ENDLIST')
  })

  it('lose the login Emby writes into them', () => {
    const text = '#EXTM3U\nhls1/main/0.ts?PlaySessionId=p1&api_key=secret&AudioBitrate=320000\r\n/emby/audio/42/main.m3u8?X-Emby-Token=secret'
    const rewritten = rewritePlaylist(text, 'https://emby.example.com/emby/Audio/42/master.m3u8?api_key=secret', '42')
    expect(rewritten).toBe('#EXTM3U\n/api/tracks/42/hls/hls1/main/0.ts?PlaySessionId=p1&AudioBitrate=320000\n/api/tracks/42/hls/main.m3u8')
  })

  it('are refused when they lead anywhere else', () => {
    const at = 'http://nas.local:5666/music/api/v1/track/hls/abc/preset.m3u8'
    for (const uri of ['http://elsewhere.example/abc/seg0.m4s', '../other/seg0.m4s', '/music/api/v1/user/me', 'seg0.html']) {
      expect(() => rewritePlaylist(`#EXTM3U\n${uri}`, at, 'abc'), uri).toThrow()
    }
  })
})

describe('transcode files', () => {
  it('are a few plain folders and a media file', () => {
    for (const path of ['preset.m3u8', 'init.mp4', 'seg12.m4s', 'hls1/main/0.ts']) expect(isTranscodeFile(path), path).toBe(true)
    for (const path of ['../track/stream', 'a/../b.ts', '%2e%2e/b.ts', 'a/b/c/d/e.ts', 'x.html', '.ts', '/seg0.m4s', 'seg0.m4s?x']) {
      expect(isTranscodeFile(path), path).toBe(false)
    }
  })
})
