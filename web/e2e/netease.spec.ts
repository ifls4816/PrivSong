import type { Page } from '@playwright/test'
import { expect, expectSound, playedSeconds, signedIn, test, trackId, type Server } from './fixtures'

const [RISING, GLASS] = [2000001, 2000003]

const bar = (page: Page) => page.getByRole('region', { name: '播放控制' })
const position = (page: Page) => bar(page).getByRole('slider', { name: '播放进度' })
const list = (page: Page, name: string) => page.getByRole('main').getByRole('list', { name })
const row = (page: Page, title: string) => page.getByRole('main').getByRole('listitem').filter({ hasText: title })
const playSong = (page: Page, title: string) => row(page, title).getByRole('button', { name: new RegExp(`^${title}`) }).click()

const openNetease = (page: Page) => page.getByRole('navigation').getByRole('link', { name: '云音乐' }).click()

async function signedInToNetease(page: Page, server: Server, kind?: '飞牛音乐' | 'Emby'): Promise<void> {
  await signedIn(page, server, kind)
  await openNetease(page)
  await expect(page.getByRole('img', { name: '云音乐登录二维码' })).toBeVisible()
  // The mock is scanned and confirmed by being asked.
  await expect(page.getByText('测试用户 已扫码，请在手机上确认登录')).toBeVisible()
  await expect(page.getByText(/好，测试用户/)).toBeVisible()
}

test.beforeEach(async ({ sound, browserName }) => {
  if (browserName !== 'chromium') test.skip(!sound.files, 'This browser plays no sound on this machine')
})

test('signs in with a code, shows the lists, and signs out of NetEase alone', async ({ page, server, context }) => {
  await signedInToNetease(page, server)
  await expect(page.getByRole('region', { name: '每日推荐' })).toContainText('6 首')
  await expect(page.getByRole('region', { name: '私人雷达' })).toContainText('6 首')
  // The last two of them came as ids only and were looked up.
  await expect(list(page, '我喜欢的').getByRole('listitem')).toHaveCount(8)
  await expect(row(page, '海风').getByText('VIP')).toBeVisible()
  await expect(row(page, '星光邮局').locator('img[data-loaded]')).toBeVisible()

  // The login is only ever in a cookie the page can't read, and sealed in there.
  const kept = JSON.stringify([await context.cookies(), await page.evaluate(() => [document.cookie, JSON.stringify(localStorage)])])
  expect(kept).toContain('privsong_netease')
  expect(kept).not.toContain('mock-netease')
  expect((await context.cookies()).find((cookie) => cookie.name === 'privsong_netease')).toMatchObject({ httpOnly: true, sameSite: 'Strict', path: '/api' })

  await page.getByRole('region', { name: '每日推荐' }).getByRole('link').click()
  await expect(list(page, '每日推荐').getByRole('listitem')).toHaveCount(6)
  await page.reload()
  await expect(list(page, '每日推荐').getByRole('listitem')).toHaveCount(6)

  await page.getByRole('link', { name: '设置' }).click()
  await expect(page.getByText('测试用户（ID 90000001）')).toBeVisible()
  await page.getByRole('button', { name: '退出云音乐' }).click()
  await page.getByRole('dialog').getByRole('button', { name: '退出登录' }).click()
  await page.getByRole('button', { name: '扫码登录' }).click()
  await expect(page.getByRole('img', { name: '云音乐登录二维码' })).toBeVisible()
  await page.reload()
  await expect(page.getByRole('img', { name: '云音乐登录二维码' })).toBeVisible()
  await page.getByRole('link', { name: '首页' }).click()
  await expect(page.getByRole('heading', { name: '每日推荐' })).toBeVisible()
  await expect(page.getByRole('dialog')).toHaveCount(0)
  const { netease, leakedCookies } = await server.state()
  expect([netease.logins, netease.badRequests, leakedCookies]).toEqual([1, [], 0])
})

for (const kind of ['飞牛音乐', 'Emby'] as const) {
  test(`${kind}: plays NetEase songs beside the library's, and tells only NetEase`, async ({ page, server }) => {
    await signedInToNetease(page, server, kind)
    await page.getByRole('button', { name: '播放每日推荐' }).click()
    await expect(bar(page).locator('.player-title')).toHaveText('日出之前')
    await expectSound(page)
    await expect.poll(async () => (await server.state()).netease.heard).toContain(RISING)

    await bar(page).getByRole('button', { name: '歌词' }).click()
    const lyrics = page.getByRole('region', { name: '歌词' })
    await lyrics.getByRole('button', { name: '第三句' }).click()
    await expect(lyrics.getByRole('button', { name: '第三句' })).toHaveAttribute('aria-current', 'true')
    expect((await server.state()).netease.lyrics).toEqual([RISING])
    await page.keyboard.press('Escape')

    // A song of the library goes in between, and both are in one queue.
    await page.getByRole('link', { name: '歌曲' }).click()
    await page.getByRole('button', { name: '更多操作：100% Rain' }).click()
    await page.getByRole('menuitem', { name: '下一首播放' }).click()
    await bar(page).getByRole('button', { name: '下一首' }).click()
    await expect(bar(page).locator('.player-title')).toHaveText('100% Rain')
    await expectSound(page)
    await bar(page).getByRole('button', { name: '下一首' }).click()
    await expect(bar(page).locator('.player-title')).toHaveText('慢车')
    await expectSound(page)

    const rain = trackId('Paper Planes', '100% Rain')
    const state = await server.state()
    expect(state.plays).toEqual([rain])
    expect(state.reports.every((report) => report.id === rain)).toBe(true)
    expect(state.streams.filter((id) => !id.startsWith(rain))).toEqual([])
    await page.getByRole('link', { name: '首页' }).click()
    const recent = page.getByRole('region', { name: '最近播放' }).getByRole('button')
    await expect(recent).toHaveText([/查看全部/, /^100% Rain/, /^车站/, /^Glide/])

    // After a reload the queue is still there, NetEase's songs and all.
    await page.reload()
    await expect(bar(page).locator('.player-title')).toHaveText('慢车')
    await bar(page).getByRole('button', { name: '播放', exact: true }).click()
    await expectSound(page)
    expect((await server.state()).badSignatures).toEqual([])
  })
}

test('plays a clip where there is no more, and goes past what has no stream', async ({ page, server }) => {
  await signedInToNetease(page, server)
  await page.getByRole('region', { name: '私人雷达' }).getByRole('link').click()
  await playSong(page, '暗涌')
  await expectSound(page)
  await expect(bar(page).getByText('试听')).toBeVisible()
  // The clip's length, not the four minutes of the song.
  await expect(position(page)).toHaveAttribute('max', '20000')
  await bar(page).getByRole('button', { name: '下一首' }).click()
  await expect(page.getByText('无法播放「白噪音」，已跳到下一首')).toBeVisible()
  await expect(bar(page).locator('.player-title')).toHaveText('天台')
  await expectSound(page)
  // Whole songs, also VIP ones where the list grants them, aren't marked.
  await expect(bar(page).getByText('试听')).toHaveCount(0)
  await openNetease(page)
  await page.getByRole('region', { name: '每日推荐' }).getByRole('link').click()
  await playSong(page, '玻璃海')
  await expectSound(page)
  await expect(bar(page).getByText('VIP')).toBeVisible()
  await expect(bar(page).getByText('试听')).toHaveCount(0)
  expect((await server.state()).netease.heard).toContain(GLASS)
})

test('likes and unlikes, and takes it back when NetEase refuses', async ({ page, server }) => {
  await signedInToNetease(page, server)
  await page.getByRole('button', { name: '播放每日推荐' }).click()
  await expectSound(page)
  const liked = async () => (await server.state()).netease.liked.includes(RISING)
  await bar(page).getByRole('button', { name: '喜欢', exact: true }).click()
  // On top of the list at once.
  await expect(list(page, '我喜欢的').getByRole('listitem').first()).toContainText('日出之前')
  await expect.poll(liked).toBe(true)
  await page.getByRole('button', { name: '刷新', exact: true }).click()
  await expect(page.getByRole('button', { name: '刷新', exact: true })).toBeEnabled()
  await expect(list(page, '我喜欢的').getByRole('listitem')).toHaveCount(9)
  await bar(page).getByRole('button', { name: '取消喜欢' }).click()
  await expect(list(page, '我喜欢的').getByRole('listitem')).toHaveCount(8)
  await expect.poll(liked).toBe(false)
  expect((await server.state()).netease.likes).toEqual([{ id: RISING, liked: true }, { id: RISING, liked: false }])
  expect((await server.state()).favorites).toHaveLength(3)

  await page.route('**/api/netease/liked/*', (route) => route.fulfill({ status: 502, json: { code: 'upstream', message: '云音乐返回错误 500。' } }))
  await row(page, '旧唱片').hover()
  await row(page, '旧唱片').getByRole('button', { name: '取消喜欢' }).click()
  await expect(page.getByText('云音乐返回错误 500。')).toBeVisible()
  // Back in its place.
  await expect(list(page, '我喜欢的').getByRole('listitem').nth(3)).toContainText('旧唱片')
})

test('plays VIP songs from the library when asked to', async ({ page, server }) => {
  await signedInToNetease(page, server)
  await page.getByRole('button', { name: /账号与设置/ }).click()
  await page.getByRole('dialog').getByRole('switch', { name: 'VIP 歌曲用资料库音源' }).click()
  await page.getByRole('dialog').getByRole('button', { name: '关闭' }).click()
  await expect(row(page, '海风').getByText('资料库')).toBeVisible()
  await expect(row(page, '独白').getByRole('button', { name: /^独白/ })).toBeDisabled()
  await playSong(page, '海风')
  await expectSound(page)
  await expect.poll(async () => (await server.state()).plays).toEqual([trackId('晨光', '海风')])
  // The one without a match isn't in the queue.
  await bar(page).getByRole('button', { name: '下一首' }).click()
  await expect(bar(page).locator('.player-title')).toHaveText('旧唱片')

  await page.getByRole('link', { name: '设置' }).click()
  await expect(page.getByRole('switch')).toBeChecked()
  await page.getByRole('switch').click()
  await openNetease(page)
  await expect(row(page, '独白').getByRole('button', { name: /^独白/ })).toBeEnabled()
  await expect(row(page, '海风').getByText('VIP')).toBeVisible()
})

test('says when NetEase has ended the login', async ({ page, server }) => {
  await signedInToNetease(page, server)
  await expect(list(page, '我喜欢的').getByRole('listitem')).toHaveCount(8)
  await server.expireNetease()
  await page.getByRole('button', { name: '播放每日推荐' }).click()
  const dialog = page.getByRole('dialog', { name: '云音乐登录提示' })
  await expect(dialog).toContainText('云音乐登录已失效')
  expect(await playedSeconds(page)).toBe(0)
  await dialog.getByRole('button', { name: '稍后' }).click()
  await expect(dialog).toHaveCount(0)
  // The song is still in the queue, and asks for the login it needs.
  await bar(page).getByRole('button', { name: '播放', exact: true }).click()
  await expect(dialog).toContainText('需要先扫码登录')
  await dialog.getByRole('button', { name: '扫码登录' }).click()
  await expect(page.getByText(/好，测试用户/)).toBeVisible()
  await bar(page).getByRole('button', { name: '播放', exact: true }).click()
  await expectSound(page)
})
