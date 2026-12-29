import { lookup } from 'node:dns'
import type { LookupAddress } from 'node:dns'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { checkHost, isInside, lookupOutside, plainAddress } from '../server/inside'

vi.mock('node:dns', () => ({ lookup: vi.fn() }))

describe('addresses behind the gateway', () => {
  it('are told from those of the internet', () => {
    for (const address of ['127.0.0.1', '10.1.2.3', '172.31.0.1', '192.168.1.5', '169.254.169.254', '100.100.1.1', '0.0.0.0', '::1', '::', 'fd00::1', 'fe80::1', '::ffff:192.168.1.1']) {
      expect(isInside(address), address).toBe(true)
    }
    for (const address of ['1.1.1.1', '172.32.0.1', '192.169.0.1', '198.18.0.7', '100.128.0.1', '2400:3200::1', '::ffff:1.1.1.1']) expect(isInside(address), address).toBe(false)
    expect(plainAddress('::ffff:192.168.1.1')).toBe('192.168.1.1')
  })

  it('are refused however a host is written, except home', () => {
    const check = (host: string, home = '203.0.113.5') => () => checkHost(new URL(`http://${host}/`), home)
    for (const host of ['127.0.0.1:81', '2130706433', '0x7f.1', '[::1]', '[::ffff:10.0.0.1]', '192.168.1.1']) expect(check(host), host).toThrow('文件不在允许的地址上')
    for (const host of ['1.1.1.1', '[2400:3200::1]', 'drive.example.com']) expect(check(host), host).not.toThrow()
    expect(check('192.168.1.5:5244', '192.168.1.5')).not.toThrow()
  })
})

describe('looking a name up', () => {
  const answers = (addresses: LookupAddress[] | Error) => vi.mocked(lookup).mockImplementation(((_: string, __: object, done: (...reply: unknown[]) => void) =>
    addresses instanceof Error ? done(addresses) : done(null, addresses)) as never)
  const find = (all: boolean, home = '203.0.113.5') => new Promise((resolve) => {
    lookupOutside(home)('name.example', { all }, (error, address, family) => { resolve(error ? error.message : all ? address : [address, family]) })
  })
  beforeEach(() => { vi.mocked(lookup).mockReset() })

  it('leaves out what is behind the gateway', async () => {
    answers([{ address: '192.168.1.1', family: 4 }, { address: '1.1.1.1', family: 4 }])
    expect(await find(true)).toEqual([{ address: '1.1.1.1', family: 4 }])
    expect(await find(false)).toEqual(['1.1.1.1', 4])
    expect(await find(false, '192.168.1.1')).toEqual(['192.168.1.1', 4])
  })

  it('fails when nothing is left, or nothing was found', async () => {
    answers([{ address: '::1', family: 6 }, { address: '10.0.0.1', family: 4 }])
    expect(await find(true)).toBe('文件不在允许的地址上')
    answers(new Error('ENOTFOUND'))
    expect(await find(true)).toBe('ENOTFOUND')
  })
})
