import { createCipheriv, createDecipheriv, createHash, randomBytes } from 'node:crypto'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Account } from '../shared/types'
import type { Session } from './source'

const KEY_BYTES = 32
const IV_BYTES = 12
const TAG_BYTES = 16
/** Bound into everything sealed, so that one kind, or a later format, can't be mistaken for another. */
export type Format = 'privsong-session-1' | 'privsong-netease-1'

/** The key every session is sealed with, made on the first start. Deleting it signs everyone out. */
export function loadKey(dataDir: string): Buffer {
  const path = join(dataDir, 'session.key')
  mkdirSync(dataDir, { recursive: true })
  try {
    writeFileSync(path, randomBytes(KEY_BYTES), { flag: 'wx', mode: 0o600 })
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error
  }
  const key = readFileSync(path)
  if (key.length !== KEY_BYTES) throw new Error(`${path} is damaged; delete it to make a new one`)
  return key
}

export function seal(value: unknown, key: Buffer, format: Format = 'privsong-session-1'): string {
  const iv = randomBytes(IV_BYTES)
  const cipher = createCipheriv('aes-256-gcm', key, iv).setAAD(Buffer.from(format))
  const sealed = Buffer.concat([cipher.update(JSON.stringify(value), 'utf8'), cipher.final()])
  return Buffer.concat([iv, cipher.getAuthTag(), sealed]).toString('base64url')
}

/** Null for anything this key didn't seal. */
export function unseal<T = Session>(text: string, key: Buffer, format: Format = 'privsong-session-1'): T | null {
  const bytes = Buffer.from(text, 'base64url')
  if (bytes.length <= IV_BYTES + TAG_BYTES) return null
  try {
    const decipher = createDecipheriv('aes-256-gcm', key, bytes.subarray(0, IV_BYTES), { authTagLength: TAG_BYTES })
      .setAAD(Buffer.from(format)).setAuthTag(bytes.subarray(IV_BYTES, IV_BYTES + TAG_BYTES))
    return JSON.parse(Buffer.concat([decipher.update(bytes.subarray(IV_BYTES + TAG_BYTES)), decipher.final()]).toString('utf8'))
  } catch {
    return null
  }
}

/** What the browser may know of a session. The id keeps one account's caches apart from another's. */
export function publicAccount({ kind, serverUrl, userId, username }: Session): Account {
  const id = createHash('sha256').update(`${kind} ${serverUrl} ${userId}`).digest('hex').slice(0, 16)
  return { id, kind, serverUrl, username }
}
