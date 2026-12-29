import { devices } from '@playwright/test'
import { expect, signedIn, test } from './fixtures'

const { viewport, deviceScaleFactor, hasTouch, isMobile } = devices['iPhone 14']
test.use({ viewport, deviceScaleFactor, hasTouch, isMobile })

test('fits a phone', async ({ page, server }) => {
  // How it looks is all that matters here, so the song stays on its way and no browser can fail to play it.
  await page.route(/\/api\/tracks\/[^/]+\/(stream|hls)/, () => {})
  await signedIn(page, server)
  await expect(page.locator('.sidebar')).toHaveCount(0)
  await expect(page.getByRole('region', { name: '播放控制' })).toHaveCount(0)
  const tabs = page.getByRole('navigation', { name: '主导航' })
  await expect(tabs.getByRole('link')).toHaveText(['首页', '资料库', '云音乐', '搜索'])
  const overflows = () => page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth
    || document.querySelector('.content')!.scrollWidth > document.querySelector('.content')!.clientWidth)
  const isAt = async (tab: string, what = tab) => {
    await expect(tabs.getByRole('link', { name: tab })).toHaveAttribute('aria-current', 'page')
    expect(await overflows(), what).toBe(false)
  }
  for (const tab of ['搜索', '云音乐', '资料库', '首页']) {
    await tabs.getByRole('link', { name: tab }).tap()
    await isAt(tab)
  }

  // 设置 and 文件夹 have no tab of their own, but a way there and back.
  await page.getByRole('button', { name: '设置' }).tap()
  await expect(page.getByRole('heading', { name: '设置' })).toBeVisible()
  await isAt('首页', '设置')
  await page.getByRole('button', { name: '返回' }).tap()
  await expect(page.getByRole('heading', { name: '首页' })).toBeVisible()
  await tabs.getByRole('link', { name: '资料库' }).tap()
  await page.getByRole('button', { name: '文件夹' }).tap()
  await expect(page.getByRole('heading', { name: '文件夹' })).toBeVisible()
  await isAt('资料库', '文件夹')
  await page.getByRole('button', { name: '返回' }).tap()

  // Playing opens a bar over the tabs, and that the player page.
  await page.getByRole('main').getByRole('button', { name: /^海风/ }).tap()
  const mini = page.getByRole('region', { name: '播放控制' })
  await expect(mini).toBeVisible()
  const [miniBox, tabBox] = [(await mini.boundingBox())!, (await tabs.boundingBox())!]
  expect(miniBox.y + miniBox.height).toBeLessThanOrEqual(tabBox.y)
  await mini.getByRole('button', { name: /打开播放页/ }).tap()

  const player = page.getByRole('dialog', { name: '正在播放' })
  await expect(player.getByRole('heading', { name: '海风' })).toBeVisible()
  await expect(player.getByRole('region', { name: '歌词' })).toBeVisible()
  await player.getByRole('button', { name: '播放队列' }).tap()
  await expect(player.getByRole('heading', { name: '播放队列 · 36' })).toBeVisible()
  await player.getByRole('button', { name: '播放队列' }).tap()
  await expect(player.getByRole('list', { name: '播放队列' })).toHaveCount(0)

  // The system's back button closes the page rather than leaving the one behind it.
  await page.goBack()
  await expect(player).toHaveCount(0)
  await expect(page.getByRole('heading', { name: '资料库' })).toBeVisible()

  await page.getByRole('button', { name: '更多操作：海风' }).tap()
  const sheet = page.getByRole('menu', { name: '海风' })
  await expect(sheet).toBeVisible()
  expect((await sheet.boundingBox())!.width).toBe(viewport.width)
  await page.touchscreen.tap(20, 20)
  await expect(sheet).toHaveCount(0)
})
