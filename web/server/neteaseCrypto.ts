// The encryption of NetEase's web ("weapi") and desktop ("eapi") clients, as in util/crypto.js of
// NeteaseCloudMusicApi. It hides nothing from anyone, but NetEase takes no request without it.
import { constants, createCipheriv, createHash, createPublicKey, publicEncrypt, randomInt } from 'node:crypto'

const IV = '0102030405060708'
const PRESET_KEY = '0CoJUm6Qyw8W8jud'
const EAPI_KEY = 'e82ckenh8dichen8'
const BASE62 = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'
/** The key NetEase's web page ships, 1024 bits. */
const PUBLIC_KEY = createPublicKey({
  key: Buffer.from('MIGJAoGBAOC1CfYlnfhkLbw1ZikBR33yJnfsFStf9orOYVu3tyUVKzqxeodq6opap20uQXYp7E7jQfVhNfzPaVKAEE4DEuy9qSVXyThwEUr2ydBcT38MNoW3pGvuJVkyV1zOELQk2BPP5IddPoIEe5fd71J0HVRrjiidxpNbPs4EYtsKIrjnAgMBAAE=', 'base64'),
  format: 'der', type: 'pkcs1',
})

function encrypt(text: string, key: string, iv: string | null): Buffer {
  const cipher = createCipheriv(iv === null ? 'aes-128-ecb' : 'aes-128-cbc', key, iv)
  return Buffer.concat([cipher.update(text, 'utf8'), cipher.final()])
}

const randomSecret = (): string => Array.from({ length: 16 }, () => BASE62[randomInt(BASE62.length)]).join('')

/** The text encrypted twice, the second time with a key of its own that only NetEase can read. */
export function weapi(text: string, secret = randomSecret()): { params: string; encSecKey: string } {
  const params = encrypt(encrypt(text, PRESET_KEY, IV).toString('base64'), secret, IV).toString('base64')
  // Unpadded RSA takes a whole block, which leading zeros fill without changing the number.
  const block = Buffer.alloc(128)
  Buffer.from(secret).reverse().copy(block, block.length - secret.length)
  return { params, encSecKey: publicEncrypt({ key: PUBLIC_KEY, padding: constants.RSA_NO_PADDING }, block).toString('hex') }
}

/** `path` is the `/api/...` one, whatever address the request goes to. */
export function eapi(path: string, text: string): string {
  const digest = createHash('md5').update(`nobody${path}use${text}md5forencrypt`).digest('hex')
  return encrypt([path, text, digest].join('-36cd479b6b5-'), EAPI_KEY, null).toString('hex').toUpperCase()
}
