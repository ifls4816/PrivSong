import { describe, expect, it } from 'vitest'
import { currentLine, parseLrc } from '../src/lyrics/lrc'

describe('LRC', () => {
  it('reads timestamps, fractions and repeats', () => {
    expect(parseLrc('[ti:晴天]\n[00:01.5]第一句\r\n[00:12.34][01:02.345]副歌\n[00:05:20]冒号分隔\n[00:30]\n')).toEqual([
      { time: 1_500, text: '第一句' }, { time: 5_200, text: '冒号分隔' }, { time: 12_340, text: '副歌' }, { time: 62_345, text: '副歌' },
    ])
  })

  it('shifts by its own offset and the server\'s, and never below zero', () => {
    const times = (raw: string, offset?: number) => parseLrc(raw, offset).map((line) => line.time)
    expect(times('[offset:+500]\n[00:00.20]a\n[00:02.00]b')).toEqual([0, 1_500])
    expect(times('[offset:-300]\n[00:02.00]b')).toEqual([2_300])
    expect(times('[00:00.00]a\n[00:05.00]b', 500)).toEqual([0, 4_500])
  })

  it('takes untimed lyrics as plain lines', () => {
    expect(parseLrc('[ar:someone]\n第一行\n\n第二行')).toEqual([{ time: null, text: '第一行' }, { time: null, text: '第二行' }])
  })

  it('finds the line being sung', () => {
    const lines = parseLrc('[00:01.00]a\n[00:03.00]b\n[00:05.00]c')
    expect([500, 1_000, 4_999, 60_000].map((position) => currentLine(lines, position))).toEqual([-1, 0, 1, 2])
    expect(currentLine(parseLrc('plain'), 1_000)).toBe(-1)
    expect(currentLine([], 1_000)).toBe(-1)
  })
})
