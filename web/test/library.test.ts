import { describe, expect, it } from 'vitest'
import { listeningState, progressFromPlayback, progressLabel, resumePosition } from '../src/library/audiobook'
import { dailyPicks, today } from '../src/library/daily'
import { clockText, groupAlbums, groupArtists, groupAudiobooks } from '../src/library/models'
import { searchLibrary } from '../src/library/search'
import { track, tracks } from './helpers'

describe('audiobooks', () => {
  const [first, second] = [track('first'), track('second')]
  const book = [first, second]

  it('go on with the chapter heard last', () => {
    const local = {
      first: { position: 180_000, duration: 600_000, updatedAt: 100, finished: false }, second: progressFromPlayback(81_000, 600_000, false, 200),
    }
    const state = listeningState(book, local, {})
    expect([state.index, state.action, resumePosition(state.chapters[1], second), progressLabel(state.chapters[1])])
      .toEqual([1, '继续收听', 81_000, '上次 1:21'])
  })

  it('go on to the next chapter, and start over once finished', () => {
    const complete = progressFromPlayback(595_000, 600_000, false, 100)
    expect(progressLabel(complete)).toBe('已听完')
    expect(listeningState(book, { first: complete }, {})).toMatchObject({ index: 1, finished: false })
    expect(listeningState(book, { first: complete, second: complete }, {})).toMatchObject({ finished: true, action: '从头播放' })
    expect(listeningState(book, {}, {})).toMatchObject({ index: null, action: '开始收听' })
  })

  it('take the newer position, unless the chapter is playing here', () => {
    const local = { first: { position: 45_000, duration: 600_000, updatedAt: 1_000, finished: false } }
    const server = { first: { position: 73_000, duration: 600_000, updatedAt: 2_000, finished: false } }
    expect(listeningState(book, local, server).chapters[0]!.position).toBe(73_000)
    expect(listeningState(book, local, server, 'first').chapters[0]!.position).toBe(45_000)
    expect(listeningState(book, local, { first: { ...server.first, updatedAt: 0 } }).chapters[0]!.position).toBe(45_000)
  })

  it('do not resume at the very beginning or the very end', () => {
    expect(resumePosition(progressFromPlayback(5_000, 600_000, false, 1), first)).toBe(0)
    const nearEnd = progressFromPlayback(589_000, 600_000, false, 1)
    expect([nearEnd.finished, resumePosition(nearEnd, first)]).toEqual([false, 0])
    expect(progressFromPlayback(100_000, 0, true, 1).finished).toBe(true)
  })

  it('are grouped by album, their chapters in order', () => {
    const chapters = [track('c', { album: '书', track: 10 }), track('b', { album: '书', track: 2 }), track('a', { album: '书', track: 1, artists: ['说书人'] })]
    expect(groupAudiobooks(chapters)).toMatchObject([{ title: '书', author: '说书人', chapters: [{ id: 'a' }, { id: 'b' }, { id: 'c' }] }])
  })
})

describe('albums and artists', () => {
  const songs = [
    track('2', { album: '合唱', albumId: 'x', artists: ['许念', 'Ada'], disc: 1, track: 2, year: 2024 }),
    track('1', { album: '合唱', albumId: 'x', artists: ['许念'], disc: 1, track: 1, year: 2023 }),
    track('3', { album: '安静', albumId: 'y', artists: ['Ada'] }),
    track('4', { album: '合唱', albumId: 'z', artists: ['别人'] }),
  ]

  it('keep same-named albums apart and name each after the artist its songs share', () => {
    expect(groupAlbums(songs).map((a) => [a.title, a.artist, a.year, a.tracks.length]))
      .toEqual([['安静', 'Ada', undefined, 1], ['合唱', '别人', undefined, 1], ['合唱', '许念', 2023, 2]])
  })

  it('list a song under each of its artists', () => {
    expect(Object.fromEntries(groupArtists(songs).map((a) => [a.name, a.tracks.length]))).toEqual({ 别人: 1, 许念: 2, Ada: 2 })
  })
})

describe('search', () => {
  const songs = [
    track('Rain Song', { artists: ['Ada'] }), track('100% Rain', { artists: ['Ada'], album: 'Planes' }), track('Rain'),
    track('C++ Blues', { artists: ['Ada'] }), track('雨后', { artists: ['许念'], album: '城市' }),
  ]
  const library = { songs, albums: groupAlbums(songs), artists: groupArtists(songs) }

  it('ranks exact, prefix, inside, then words from anywhere', () => {
    expect(searchLibrary(library, ' rain ').songs.map((s) => s.id)).toEqual(['Rain', 'Rain Song', '100% Rain'])
    expect(searchLibrary(library, 'ada planes').songs.map((s) => s.id)).toEqual(['100% Rain'])
    expect(searchLibrary(library, 'c++').best).toMatchObject({ kind: 'song', song: { id: 'C++ Blues' } })
  })

  it('suggests what starts with the term and offers a best match only for those', () => {
    expect(searchLibrary(library, 'rai').suggestions).toEqual(['Rain Song', 'Rain'])
    expect(searchLibrary(library, '念').best).toBeNull()
    expect(searchLibrary(library, '  ').songs).toEqual([])
  })
})

describe('the picks of the day', () => {
  const songs = tracks('ABCDEFGHIJKLMNOPQRSTUVWXYZ')

  it('stay the same all day, less any song that has gone', () => {
    const picks = dailyPicks(songs, null, '2026-12-28', 'me')
    expect(dailyPicks(songs, null, '2026-12-28', 'me')).toEqual(picks)
    expect(new Set(picks.ids).size).toBe(26)
    expect(dailyPicks(songs.slice(1), picks, '2026-12-28', 'me').ids).toEqual(picks.ids.filter((id) => id !== 'A'))
  })

  it('change with the day and the account', () => {
    const picks = dailyPicks(songs, null, '2026-12-28', 'me')
    expect(dailyPicks(songs, picks, '2026-12-29', 'me').ids).not.toEqual(picks.ids)
    expect(dailyPicks(songs, null, '2026-12-28', 'you').ids).not.toEqual(picks.ids)
    expect(today(new Date(2026, 0, 5, 23, 59))).toBe('2026-01-05')
  })
})

it('writes times', () => {
  expect([0, 59_999, 61_000, 3_723_000].map(clockText)).toEqual(['0:00', '0:59', '1:01', '1:02:03'])
})
