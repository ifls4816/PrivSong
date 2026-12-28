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
  await expect(tabs.getByRole('link')).toHaveText(['首页', '资料库', '搜索', '文件夹', '设置'])
  const overflows = () => page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth
    || document.querySelector('.content')!.scrollWidth > document.querySelector('.content')!.clientWidth)
  for (const tab of ['首页', '搜索', '文件夹', '设置', '资料库']) {
    await tabs.getByRole('link', { name: tab }).tap()
    await expect(tabs.getByRole('link', { name: tab })).toHaveAttribute('aria-current', 'page')
    expect(await overflows(), tab).toBe(false)
  }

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
