import type { Page } from '@playwright/test'
import type { Track } from '../shared/types'
import { expect, expectSound, playedSeconds, signedIn, test, trackId, type Server } from './fixtures'

const CUE = trackId('现场', '现场 第一首')
const APE = trackId('现场', '母带')
const CLOUD = trackId('云盘', '云端')

const bar = (page: Page) => page.getByRole('region', { name: '播放控制' })
const position = (page: Page) => bar(page).getByRole('slider', { name: '播放进度' })

async function openAlbum(page: Page, name: string): Promise<void> {
  await page.getByRole('navigation').getByRole('link', { name: '专辑' }).click()
  await page.getByRole('link', { name: new RegExp(`^${name}`) }).click()
}

const playSong = (page: Page, title: string) => page.getByRole('main').getByRole('listitem').getByRole('button', { name: new RegExp(`^\\d* ?${title}`) }).click()

/** The titles in the queue, the played ones first. */
const queued = (page: Page) => page.getByRole('list', { name: '播放队列' }).locator('.song-title').allTextContents()

const openQueue = (page: Page) => bar(page).getByRole('button', { name: '播放队列' }).click()

const transcodeOf = async (server: Server, id: string) => (await server.state()).transcodes.filter((t) => t.guid === id)

test.beforeEach(async ({ sound, browserName }) => {
  // Chromium always can; if it can't, something is broken and the tests must say so.
  if (browserName !== 'chromium') test.skip(!sound.files, 'This browser plays no sound on this machine')
})

for (const kind of ['飞牛音乐', 'Emby'] as const) {
  test(`${kind}: plays songs one after another`, async ({ page, server }) => {
    await signedIn(page, server, kind)
    await openAlbum(page, '晨光')
    await playSong(page, '出发')
    await expectSound(page)
    await expect(bar(page).getByText('出发')).toBeVisible()
    expect((await server.state()).plays).toEqual([trackId('晨光', '出发')])

    // To just before the end: the next song follows by itself.
    await position(page).focus()
    for (let i = 0; i < 3; i++) await page.keyboard.press('ArrowRight')
    await expect(bar(page).getByText('海风')).toBeVisible({ timeout: 15_000 })
    await expectSound(page)
    await expect.poll(async () => (await server.state()).plays).toEqual([trackId('晨光', '出发'), trackId('晨光', '海风')])

    await page.locator('body').press('Control+ArrowRight')
    await expect(bar(page).getByText('山路')).toBeVisible()
    await expectSound(page)
    await page.locator('body').press(' ')
    await expect(bar(page).getByRole('button', { name: '播放', exact: true })).toBeVisible()
    expect(await playedSeconds(page)).toBe(0)
    if (kind === 'Emby') {
      const events = (await server.state()).reports.filter((r) => r.id === trackId('晨光', '出发')).map((r) => r.event)
      expect(events[0]).toBe('/Playing')
      expect(events.at(-1)).toBe('/Playing/Stopped')
    }
    expect((await server.state()).badSignatures).toEqual([])
  })
}

test('plays formats no browser knows through a transcode, and ends each one', async ({ page, server, sound }) => {
  test.skip(!sound.transcodes, 'This browser plays no HLS on this machine')
  await signedIn(page, server)
  await openAlbum(page, '现场')
  await playSong(page, '现场 第一首')
  await expectSound(page)
  // One track of a whole disc and lossless quality both ask for FLAC. The original file is never touched.
  expect(await transcodeOf(server, CUE)).toEqual([{ guid: CUE, codec: 'flac', bitrate: 320 }])
  expect((await server.state()).streams).not.toContain(CUE)
  await expect.poll(async () => (await server.state()).heartbeats[CUE] ?? 0, { timeout: 15_000 }).toBeGreaterThanOrEqual(2)

  // Started over, the transcode is asked for again and outlives the request that ended the last one.
  await playSong(page, '现场 第一首')
  await expect.poll(async () => (await transcodeOf(server, CUE)).length).toBe(2)
  await expectSound(page)
  expect((await server.state()).activeTranscodes).toContain(CUE)

  const quits = async () => (await server.state()).quits.filter((id) => id === CUE).length
  expect(await quits()).toBe(1)
  await bar(page).getByRole('button', { name: '下一首' }).click()
  await expect(bar(page).getByText('母带')).toBeVisible()
  await expectSound(page)
  await expect.poll(quits).toBe(2)
  expect((await server.state()).activeTranscodes).toEqual([APE])

  // Leaving the page ends what it was playing, and no heartbeat goes on.
  await page.goto('about:blank')
  await expect.poll(async () => (await server.state()).activeTranscodes).toEqual([])
  expect((await server.state()).badSignatures).toEqual([])
})

test('says when the page is from before an update that it needs', async ({ page, server, browserName }) => {
  test.skip(browserName !== 'chromium', 'Safari plays transcodes by itself')
  await signedIn(page, server)
  await openAlbum(page, '现场')
  await page.route(/\/assets\/hls.*\.js/, (route) => route.fulfill({ status: 404, body: 'Not found' }))
  await playSong(page, '现场 第一首')
  const dialog = page.getByRole('dialog', { name: '私音已更新' })
  await expect(dialog).toBeVisible()
  await expect(bar(page).locator('.player-title')).toHaveText('现场 第一首')
  await page.unroute(/\/assets\/hls.*\.js/)
  await dialog.getByRole('button', { name: '刷新页面' }).click()
  await expect(dialog).toHaveCount(0)
  await bar(page).getByRole('button', { name: '播放', exact: true }).click()
  await expectSound(page)
})

test('asks for the chosen bitrate', async ({ page, server, sound, browserName }) => {
  test.skip(!sound.transcodes, 'This browser plays no HLS on this machine')
  await signedIn(page, server)
  await page.getByRole('link', { name: '设置' }).click()
  await page.getByRole('radio', { name: '标准 (192 kbps)' }).click()
  await openAlbum(page, '晨光')
  await playSong(page, '海风')
  await expectSound(page)
  const [first] = await transcodeOf(server, trackId('晨光', '海风'))
  if (browserName === 'chromium') expect(first).toEqual({ guid: trackId('晨光', '海风'), codec: 'opus', bitrate: 192 })
})

test('plays a song on a cloud drive without giving the login away', async ({ page, server }) => {
  await signedIn(page, server)
  await openAlbum(page, '云盘')
  await playSong(page, '云端')
  await expectSound(page)
  const state = await server.state()
  expect(state.streams).toContain(CLOUD)
  expect(state.leakedCookies).toBe(0)
})

test('goes on with a transcode when the original fails, and past a song that never plays', async ({ page, server, sound }) => {
  test.skip(!sound.transcodes, 'This browser plays no HLS on this machine')
  await signedIn(page, server)
  await openAlbum(page, '晨光')
  await page.route(`**/api/tracks/${trackId('晨光', '海风')}/stream`, (route) => route.fulfill({ status: 502, json: { code: 'upstream', message: '' } }))
  await page.route(`**/api/tracks/${trackId('晨光', '归途')}/**`, (route) => route.fulfill({ status: 502, json: { code: 'upstream', message: '' } }))
  await playSong(page, '海风')
  await expectSound(page)
  expect(await transcodeOf(server, trackId('晨光', '海风'))).toHaveLength(1)

  await playSong(page, '归途')
  await expect(page.getByText('无法播放「归途」，已跳到下一首')).toBeVisible({ timeout: 20_000 })
  await expect(bar(page).locator('.player-title')).toHaveText('晨光')
  await expectSound(page)
})

test('leaves out songs whose files are gone', async ({ page, server }) => {
  await signedIn(page, server)
  await page.route('**/api/playlists/*/tracks', async (route) => {
    const tracks = (await (await route.fetch()).json()) as Track[]
    await route.fulfill({ json: tracks.map((track) => ({ ...track, unavailable: track.title === '地铁' })) })
  })
  await page.getByRole('navigation').getByRole('link', { name: '通勤' }).click()
  await expect(page.getByRole('button', { name: /^地铁/ })).toBeDisabled()
  await playSong(page, 'Lift')
  await expectSound(page)
  await openQueue(page)
  expect(await queued(page)).toEqual(['出发', 'Lift'])
})

test('stops where it is when the server is gone', async ({ page, server }) => {
  await signedIn(page, server)
  await openAlbum(page, '晨光')
  await playSong(page, '出发')
  await expectSound(page)
  await page.route('**/api/**', (route) => route.abort())
  await playSong(page, '灯塔')
  await expect(page.getByText('无法连接服务器，播放已暂停')).toBeVisible({ timeout: 20_000 })
  await expect(bar(page).locator('.player-title')).toHaveText('灯塔')
  await page.unroute('**/api/**')
  await bar(page).getByRole('button', { name: '播放', exact: true }).click()
  await expectSound(page)
})

test('keeps the queue as the rules say', async ({ page, server }) => {
  await signedIn(page, server)
  await openAlbum(page, 'Tape Loops')
  await playSong(page, 'Side A')
  await expectSound(page)
  await openQueue(page)
  expect(await queued(page)).toEqual(['Side A', 'Hiss', 'Rewind', 'Side B'])

  await page.getByRole('button', { name: '更多操作：Side B' }).click()
  await page.getByRole('menuitem', { name: '下一首播放' }).click()
  await expect.poll(() => queued(page)).toEqual(['Side A', 'Side B', 'Hiss', 'Rewind'])

  const grip = page.getByRole('button', { name: '调整待播顺序：Rewind' })
  const target = page.getByRole('button', { name: '调整待播顺序：Side B' })
  const [from, to] = [(await grip.boundingBox())!, (await target.boundingBox())!]
  await page.mouse.move(from.x + 10, from.y + 10)
  await page.mouse.down()
  await page.mouse.move(to.x + 10, to.y + 30, { steps: 5 })
  await page.mouse.move(to.x + 10, to.y + 10, { steps: 5 })
  await page.mouse.up()
  await expect.poll(() => queued(page)).toEqual(['Side A', 'Rewind', 'Side B', 'Hiss'])
  await grip.press('ArrowDown')
  await expect.poll(() => queued(page)).toEqual(['Side A', 'Side B', 'Rewind', 'Hiss'])

  await page.getByRole('button', { name: '移出队列：Rewind' }).click()
  await expect.poll(() => queued(page)).toEqual(['Side A', 'Side B', 'Hiss'])

  await bar(page).getByRole('button', { name: '随机播放' }).click()
  await bar(page).getByRole('button', { name: '循环：关' }).click()
  await bar(page).getByRole('button', { name: '下一首' }).click()
  await expect(bar(page).locator('.player-title')).not.toHaveText('Side A')
  await page.getByRole('button', { name: '清空待播' }).click()
  await page.getByRole('dialog').getByRole('button', { name: '清空' }).click()
  await expect.poll(async () => (await queued(page)).length).toBe(2)
  await expect(bar(page).getByRole('button', { name: '随机播放' })).toHaveAttribute('aria-pressed', 'false')
  await expect(bar(page).getByRole('button', { name: '循环：关' })).toBeVisible()
  await expectSound(page)
})

test('goes to the song before at once, however far into this one', async ({ page, server }) => {
  await signedIn(page, server)
  await openAlbum(page, '晨光')
  await playSong(page, '海风')
  await expectSound(page)
  await position(page).focus()
  await page.keyboard.press('ArrowRight')
  await expect.poll(async () => Number(await position(page).inputValue())).toBeGreaterThan(5_000)
  await bar(page).getByRole('button', { name: '上一首' }).click()
  await expect(bar(page).locator('.player-title')).toHaveText('出发')
  await expect.poll(async () => Number(await position(page).inputValue())).toBeLessThan(3_000)
  await expectSound(page)
})

test('brings the queue back after a reload, paused where it was', async ({ page, server }) => {
  await signedIn(page, server)
  await openAlbum(page, '晨光')
  await playSong(page, '海风')
  await expectSound(page)
  await position(page).focus()
  await page.keyboard.press('ArrowRight')
  await expect.poll(async () => Number(await position(page).inputValue())).toBeGreaterThan(5_000)

  await page.reload()
  await expect(bar(page).getByText('海风')).toBeVisible()
  await expect(bar(page).getByRole('button', { name: '播放', exact: true })).toBeVisible()
  expect(Number(await position(page).inputValue())).toBeGreaterThan(5_000)
  await openQueue(page)
  expect(await queued(page)).toHaveLength(8)
  expect(await playedSeconds(page)).toBe(0)
  await bar(page).getByRole('button', { name: '播放', exact: true }).click()
  await expect.poll(() => playedSeconds(page), { timeout: 15_000 }).toBeGreaterThan(5.5)
})

test('follows the lyrics and jumps to a line', async ({ page, server }) => {
  await signedIn(page, server)
  await openAlbum(page, '晨光')
  await playSong(page, '山路')
  await bar(page).getByRole('button', { name: '歌词' }).click()
  const lyrics = page.getByRole('region', { name: '歌词' })
  await expect(lyrics.getByRole('button', { name: '第一句' })).toHaveAttribute('aria-current', 'true')
  await lyrics.getByRole('button', { name: '第三句' }).click()
  await expect(lyrics.getByRole('button', { name: '第三句' })).toHaveAttribute('aria-current', 'true')
  // The server says these come half a second early: 9.5 s rather than 10.
  const at = Number(await page.getByRole('dialog').getByRole('slider', { name: '播放进度' }).inputValue())
  expect(at).toBeGreaterThanOrEqual(9_250)
  expect(at).toBeLessThan(14_000)
  await page.keyboard.press('Escape')
  await expect(page.getByRole('dialog', { name: '正在播放' })).toHaveCount(0)
})

test('goes on with an audiobook where it was left', async ({ page, server }) => {
  await signedIn(page, server)
  await page.getByRole('link', { name: '有声书', exact: true }).click()
  await page.getByRole('link', { name: /^长篇故事/ }).click()
  await page.getByRole('button', { name: '开始收听' }).click()
  await expectSound(page)
  await bar(page).getByRole('button', { name: '下一首' }).click()
  await expect(bar(page).getByText('第2章')).toBeVisible()
  await expectSound(page)
  await expect(page.getByText('听到第 2/3 集')).toBeVisible()
  // A book isn't music: it stays out of 最近播放.
  await page.getByRole('link', { name: '首页' }).click()
  await expect(page.getByRole('region', { name: '最近播放' }).getByRole('button')).toHaveCount(3)
})

test('tells the system what is playing', async ({ page, server }) => {
  await signedIn(page, server)
  await openAlbum(page, '合唱')
  await playSong(page, '和声')
  await expectSound(page)
  const shown = await page.evaluate(() => {
    const { metadata, playbackState } = navigator.mediaSession
    return { title: metadata?.title, artist: metadata?.artist, album: metadata?.album, art: metadata?.artwork.length, playbackState }
  })
  expect(shown).toEqual({ title: '和声', artist: '许念, Ada Reed', album: '合唱', art: 2, playbackState: 'playing' })
})
