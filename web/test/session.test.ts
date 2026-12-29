import { randomBytes } from 'node:crypto'
import { mkdtempSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { loadKey, publicAccount, seal, unseal } from '../server/session'
import type { Session } from '../server/source'

const session: Session = {
  kind: 'fnos', serverUrl: 'http://nas.local:5666/', userId: 'u1', username: '演示', token: 'secret-token', deviceId: 'a'.repeat(32),
}

describe('sealed sessions', () => {
  const key = randomBytes(32)

  it('come back whole with the same key', () => {
    expect(unseal(seal(session, key), key)).toEqual(session)
  })

  it('show nothing of the token and never look the same twice', () => {
    const sealed = seal(session, key)
    expect(Buffer.from(sealed, 'base64url').includes('secret-token')).toBe(false)
    expect(seal(session, key)).not.toBe(sealed)
  })

  it('are refused after any change, with another key, or when they are not one', () => {
    const bytes = Buffer.from(seal(session, key), 'base64url')
    for (const at of [0, 12, 28, bytes.length - 1]) {
      const changed = Buffer.from(bytes)
      changed[at]! ^= 1
      expect(unseal(changed.toString('base64url'), key)).toBeNull()
    }
    expect(unseal(bytes.toString('base64url'), randomBytes(32))).toBeNull()
    expect(unseal('', key)).toBeNull()
    expect(unseal('not a session', key)).toBeNull()
    // NetEase's cookie put in the place of the session's.
    expect(unseal(seal(session, key, 'privsong-netease-1'), key)).toBeNull()
    // A shortened authentication tag would be far easier to guess.
    expect(unseal(bytes.subarray(0, 20).toString('base64url'), key)).toBeNull()
  })
})

describe('the browser\'s view of an account', () => {
  it('has no token, and an id of its own per server and user', () => {
    const account = publicAccount(session)
    expect(JSON.stringify(account)).not.toContain('secret-token')
    expect(account).toMatchObject({ kind: 'fnos', username: '演示' })
    expect(publicAccount({ ...session, userId: 'u2' }).id).not.toBe(account.id)
    expect(publicAccount({ ...session, serverUrl: 'http://other.local:5666/' }).id).not.toBe(account.id)
    expect(publicAccount({ ...session, token: 'renewed' }).id).toBe(account.id)
  })
})

describe('the key', () => {
  let folder: string
  beforeEach(() => { folder = mkdtempSync(join(tmpdir(), 'privsong-')) })
  afterEach(() => rmSync(folder, { recursive: true }))

  it('is made once and kept', () => {
    const data = join(folder, 'data')
    const key = loadKey(data)
    expect(key).toHaveLength(32)
    expect(loadKey(data)).toEqual(key)
    if (process.platform !== 'win32') expect(statSync(join(data, 'session.key')).mode & 0o777).toBe(0o600)
  })
})
