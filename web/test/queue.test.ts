import { describe, expect, it } from 'vitest'
import {
  clearUpcoming, createQueue, currentEntry, following, insert, moveUpcoming, remove, setShuffled, step, type Queue,
} from '../src/player/queue'
import { track, tracks } from './helpers'

const queue = (ids: string, at = 0): Queue => createQueue(tracks(ids), at, false, 'off')
const ids = (q: Queue): string => q.entries.map((entry) => entry.track.id).join('')
const playing = (q: Queue): string | undefined => currentEntry(q)?.track.id
const keyOf = (q: Queue, id: string): number => q.entries.find((entry) => entry.track.id === id)!.key

// docs/播放队列行为规范.md
describe('the queue rules every client follows', () => {
  it('playing a queued song next moves it there', () => {
    const next = insert(queue('ABC'), tracks('C'), 'next')
    expect([ids(next), playing(next)]).toEqual(['ACB', 'A'])
  })

  it('clearing what is to come keeps the current song and turns repeat and shuffle off', () => {
    const cleared = clearUpcoming({ ...queue('ABC', 1), repeat: 'all' })
    expect([ids(cleared), playing(cleared), cleared.repeat, cleared.unshuffled]).toEqual(['AB', 'B', 'off', null])
    expect(clearUpcoming(setShuffled(queue('ABC'), true)).unshuffled).toBeNull()
  })

  it('a song dragged behind the current one while shuffled plays next', () => {
    const shuffled = setShuffled(queue('ABCDEFGH'), true)
    const last = shuffled.entries.at(-1)!
    const moved = moveUpcoming(shuffled, last.key, shuffled.index + 1)
    expect(moved.entries[step(moved, 1)!]).toBe(last)
  })

  it('songs a playlist holds twice stay apart', () => {
    const twice = createQueue([track('A'), track('B'), track('A')], 2, false, 'off')
    expect(new Set(twice.entries.map((entry) => entry.key)).size).toBe(3)
    const removed = remove(twice, twice.entries[0]!.key)
    expect([ids(removed), removed.index]).toEqual(['BA', 1])
  })
})

describe('stepping', () => {
  it('stops at the ends unless repeating', () => {
    const end = queue('ABC', 2)
    expect([step(end, 1), step(end, -1), following(end)]).toEqual([null, 1, null])
    const all: Queue = { ...end, repeat: 'all' }
    expect([step(all, 1), following(all), step({ ...all, index: 0 }, -1)]).toEqual([0, 0, 2])
  })

  it('leaves a song on repeat by hand, but replays it at its end', () => {
    const one: Queue = { ...queue('ABC'), repeat: 'one' }
    expect([step(one, 1), following(one)]).toEqual([1, 0])
  })

  it('goes nowhere in an empty queue', () => {
    const empty = createQueue([], null, true, 'all')
    expect([empty.index, step(empty, 1)]).toEqual([-1, null])
  })
})

describe('shuffling', () => {
  it('keeps the current song first, and turning it off brings the order back', () => {
    const before = queue('ABCDEFGHIJ', 4)
    const shuffled = setShuffled(before, true)
    expect([playing(shuffled), shuffled.index, [...ids(shuffled)].sort().join('')]).toEqual(['E', 0, 'ABCDEFGHIJ'])
    const after = setShuffled(shuffled, false)
    expect([ids(after), after.index, currentEntry(after)]).toEqual(['ABCDEFGHIJ', 4, currentEntry(before)])
  })

  it('starts with the song that was picked', () => {
    expect(playing(createQueue(tracks('ABCDEF'), 3, true, 'off'))).toBe('D')
  })

  it('carries edits over to the original order', () => {
    let q = setShuffled(queue('ABCD'), true)
    q = remove(q, keyOf(q, 'C'))
    q = insert(q, tracks('X'), 'next')
    expect(q.entries[1]!.track.id).toBe('X')
    expect(ids(setShuffled(q, false))).toBe('ABDX')
  })
})

describe('editing', () => {
  it('moves songs already queued and never the current one', () => {
    const q = insert(queue('ABCD', 1), tracks('AD'), 'next')
    expect([ids(q), playing(q)]).toEqual(['BADC', 'B'])
    const same = insert(q, tracks('B'), 'end')
    expect([ids(same), same.index]).toEqual(['BADC', 0])
    expect(insert(createQueue([], null, false, 'off'), tracks('Z'), 'end').index).toBe(0)
  })

  it('only moves what is still to come', () => {
    let q = moveUpcoming(queue('ABCDE', 1), keyOf(queue('ABCDE', 1), 'E'), 2)
    expect(ids(q)).toBe('ABCDE') // a key from another queue
    q = queue('ABCDE', 1)
    q = moveUpcoming(q, keyOf(q, 'E'), 0)
    expect(ids(q)).toBe('ABECD')
    q = moveUpcoming(q, keyOf(q, 'E'), 9)
    expect(ids(q)).toBe('ABCDE')
    for (const id of 'AB') q = moveUpcoming(q, keyOf(q, id), 4)
    expect([ids(q), q.index]).toEqual(['ABCDE', 1])
  })

  it('removing keeps the current entry', () => {
    let q = queue('ABC', 1)
    q = remove(q, keyOf(q, 'B'))
    q = remove(q, keyOf(q, 'A'))
    expect([ids(q), q.index]).toEqual(['BC', 0])
  })
})
