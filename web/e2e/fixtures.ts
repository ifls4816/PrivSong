import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { test as base, expect, type Browser, type Page } from '@playwright/test'

/** The mock fnOS, Emby and NetEase servers in tests/media-server, which every client's e2e tests share. */
interface Mock { origin: string; close(): void }

/** What the mock has seen, for asserting on. */
export interface MockState {
  logins: number
  plays: string[]
  heartbeats: Record<string, number>
  transcodes: { guid: string; codec: string; bitrate: number | null }[]
  quits: string[]
  badSignatures: string[]
  reports: { event: string; id: string; ticks: number }[]
  leakedCookies: number
  streams: string[]
  favorites: string[]
  playlists: { guid: string; name: string; tracks: string[] }[]
  activeTranscodes: string[]
  netease: { logins: number; heard: number[]; lyrics: number[]; likes: { id: number | null; liked: boolean }[]; badRequests: string[]; liked: number[] }
}

export interface Server {
  /** Where the mock listens: fnOS under /music, Emby at the root. */
  origin: string
  state(): Promise<MockState>
  expire(): Promise<void>
  expireNetease(): Promise<void>
}

const GATEWAY = fileURLToPath(new URL('../dist/server/index.js', import.meta.url))

/** Starts the built gateway on a free port and waits until it says which. */
export async function startGateway(env: Record<string, string> = {}): Promise<{ url: string; stop(): void }> {
  if (!existsSync(GATEWAY)) throw new Error('Run `npm run build` before the e2e tests')
  const data = mkdtempSync(join(tmpdir(), 'privsong-e2e-'))
  const gateway = spawn(process.execPath, [GATEWAY], {
    env: { ...process.env, PORT: '0', HOST: '127.0.0.1', PRIVSONG_DATA: data, ...env }, stdio: ['ignore', 'pipe', 'inherit'],
  })
  const url = await new Promise<string>((resolve, reject) => {
    gateway.once('exit', (code) => reject(new Error(`The gateway ended with ${code}`)))
    gateway.stdout.on('data', (text: Buffer) => {
      const address = /http:\/\/\S+/.exec(text.toString())
      if (address) resolve(address[0])
    })
  })
  return {
    url,
    stop: () => { gateway.kill(); gateway.once('exit', () => rmSync(data, { recursive: true, force: true })) },
  }
}

export const test = base.extend<{ server: Server }, { mock: Mock; gateway: { url: string; stop(): void }; sound: Sound }>({
  mock: [async ({}, use) => { // eslint-disable-line no-empty-pattern -- Playwright reads the names out of the braces.
    const address = new URL('../../tests/media-server/server.mjs', import.meta.url).href
    const { startServer } = (await import(address)) as { startServer(options: { maxPageSize: number }): Promise<Mock> }
    // Small pages, so that the library only comes whole if paging works.
    const mock = await startServer({ maxPageSize: 12 })
    await use(mock)
    mock.close()
  }, { scope: 'worker' }],

  gateway: [async ({ mock }, use) => {
    const gateway = await startGateway({ PRIVSONG_NETEASE_URL: `${mock.origin}/netease` })
    await use(gateway)
    gateway.stop()
  }, { scope: 'worker' }],

  sound: [async ({ browser, mock }, use) => use(await listen(browser, mock.origin)), { scope: 'worker' }],

  baseURL: async ({ gateway }, use) => use(gateway.url),

  // The player's audio elements are never in the page, so they're noted as they are made.
  page: async ({ page }, use) => {
    await page.addInitScript(() => {
      const made: HTMLAudioElement[] = []
      const { Audio } = window
      Object.assign(window, { made, Audio: function () { const audio = new Audio(); made.push(audio); return audio } })
    })
    await use(page)
  },

  server: async ({ mock }, use) => {
    const ask = async (path: string) => (await fetch(`${mock.origin}/__mock__/${path}`)).json()
    await ask('reset')
    await use({ origin: mock.origin, state: ask.bind(null, 'state'), expire: () => ask('expire'), expireNetease: () => ask('expire-netease') })
  },
})

export { expect }

/** What this browser can really play here. A test machine may have no codecs, or nowhere for sound to go. */
interface Sound { files: boolean; transcodes: boolean }

async function listen(browser: Browser, origin: string): Promise<Sound> {
  const login = await fetch(`${origin}/Users/AuthenticateByName`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ Username: 'demo', Pw: 'demo-pass' }),
  })
  const { AccessToken: token } = (await login.json()) as { AccessToken: string }
  const song = trackId('晨光', '海风')
  const page = await browser.newPage()
  await page.goto(`${origin}/System/Info/Public`)
  // Some browsers only let sound begin from a click.
  await page.evaluate(() => {
    document.body.innerHTML = '<button>Play</button>'
    Object.assign(window, { clicked: new Promise((resolve) => { document.body.firstElementChild!.addEventListener('click', resolve) }) })
  })
  const trying = page.evaluate(async ({ song, token }) => {
    await (window as unknown as { clicked: Promise<unknown> }).clicked
    const plays = async (url: string) => {
      const audio = new Audio(url)
      audio.play().catch(() => {})
      for (let i = 0; i < 40 && audio.currentTime < 0.3; i++) await new Promise((resolve) => setTimeout(resolve, 200))
      const played = audio.currentTime >= 0.3
      audio.pause()
      return played
    }
    const files = await plays(`/Audio/${song}/stream?api_key=${token}`)
    // The same choice as in src/player/browser.ts.
    const native = navigator.vendor.startsWith('Apple') && new Audio().canPlayType('application/vnd.apple.mpegurl') !== ''
    const transcodes = native ? await plays(`/Audio/${song}/universal?api_key=${token}`)
      : 'MediaSource' in window && MediaSource.isTypeSupported('audio/mp4; codecs="flac"')
    return { files, transcodes: files && transcodes }
  }, { song, token })
  await page.click('button')
  const sound = await trying
  await page.close()
  return sound
}

/** The mock's id for a song. */
export const trackId = (album: string, title: string): string => createHash('md5').update(`track:${album}/${title}`).digest('hex')

/** Seconds into the song that is sounding, or 0. */
export const playedSeconds = (page: Page): Promise<number> => page.evaluate(() =>
  Math.max(0, ...(window as unknown as { made: HTMLAudioElement[] }).made.filter((audio) => !audio.paused).map((audio) => audio.currentTime)))

/** Waits until sound has really come out for a moment, not only until something says so. */
export async function expectSound(page: Page): Promise<void> {
  const before = await playedSeconds(page)
  await expect.poll(() => playedSeconds(page), { timeout: 15_000 }).toBeGreaterThan(before + 0.5)
}

export async function signIn(page: Page, server: Server, kind: '飞牛音乐' | 'Emby' = '飞牛音乐', password = 'demo-pass'): Promise<void> {
  await page.goto('/')
  await page.getByRole('radio', { name: kind }).click()
  await page.getByLabel('服务器', { exact: true }).fill(server.origin)
  await page.getByLabel('用户').fill('demo')
  await page.getByLabel('密码').fill(password)
  await page.getByRole('button', { name: '登录' }).click()
}

export async function signedIn(page: Page, server: Server, kind?: '飞牛音乐' | 'Emby'): Promise<void> {
  await signIn(page, server, kind)
  await expect(page.getByRole('heading', { name: '每日推荐' })).toBeVisible()
}
