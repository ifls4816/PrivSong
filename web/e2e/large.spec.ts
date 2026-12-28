import type { LibraryContent, Track } from '../shared/types'
import { expect, signIn, test } from './fixtures'

const COUNT = 20_000

test('holds a library of 20,000 songs', async ({ page, server }) => {
  const songs: Track[] = Array.from({ length: COUNT }, (_, i) => ({
    id: `song${i}`, title: `歌曲 ${String(i).padStart(5, '0')}`, artists: [`艺人 ${i % 900}`], album: `专辑 ${i % 1800}`, albumId: `album${i % 1800}`,
    track: Math.floor(i / 1800) + 1, duration: 200_000 + i, format: 'flac', bitrate: 900_000, addedAt: 1_700_000_000_000 + i * 1000, cover: `cover${i % 1800}`,
  }))
  await page.route('**/api/library', async (route) => {
    const content = (await (await route.fetch()).json()) as LibraryContent
    await route.fulfill({ json: { ...content, songs } })
  })
  await signIn(page, server)
  await expect(page.getByRole('heading', { name: '每日推荐' })).toBeVisible({ timeout: 20_000 })
  await page.getByRole('link', { name: '歌曲' }).click()
  const rows = page.getByRole('list', { name: '歌曲' }).getByRole('listitem')
  await expect(rows.first()).toContainText('歌曲 00000')
  expect(await rows.count()).toBeLessThan(60)

  await page.getByRole('main').evaluate((main) => { main.scrollTop = main.scrollHeight })
  await expect(rows.last()).toContainText('歌曲 19999')
  expect(await rows.count()).toBeLessThan(60)

  // Into an album and back: the list is where it was left.
  await page.getByRole('main').evaluate((main) => { main.scrollTop = 580_000 })
  await expect(page.getByText('歌曲 10000')).toBeVisible()
  await page.getByRole('link', { name: '专辑' }).click()
  await expect(page.getByRole('link', { name: /^专辑 0/ })).toBeVisible()
  await page.goBack()
  await expect(page.getByText('歌曲 10000')).toBeVisible()

  await page.reload()
  await expect(page.getByText('20000 首')).toBeVisible()
  await page.keyboard.press('/')
  await page.getByRole('searchbox').fill('19999')
  await expect(page.getByRole('button', { name: /^歌曲 19999/ }).first()).toBeVisible()
})
