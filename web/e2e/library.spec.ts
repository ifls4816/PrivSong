import { expect, signedIn, signIn, test, trackId } from './fixtures'

for (const kind of ['飞牛音乐', 'Emby'] as const) {
  test.describe(kind, () => {
    test('signs in and shows the library', async ({ page, server }) => {
      await signedIn(page, server, kind)
      for (const shelf of ['最近播放', '每日推荐', '最近添加', '我的歌单', '有声书']) {
        await expect(page.getByRole('region', { name: shelf, exact: true })).toBeVisible()
      }
      await expect(page.getByRole('region', { name: '最近播放' }).getByRole('button', { name: /车站/ })).toBeVisible()

      // fnOS also has a song on a cloud drive and one from a whole-disc file. The song whose file is gone is in neither.
      await page.getByRole('link', { name: '歌曲' }).click()
      await expect(page.getByText(kind === 'Emby' ? '34 首' : '36 首')).toBeVisible()
      await expect(page.getByRole('list', { name: '歌曲' }).getByText('100% Rain')).toBeVisible()
      await expect(page.getByText('丢失的歌')).toHaveCount(0)

      await page.getByRole('link', { name: '专辑' }).click()
      await page.getByRole('link', { name: /^合唱/ }).click()
      await expect(page.getByRole('heading', { name: '合唱' })).toBeVisible()
      await expect(page.getByText('许念, Ada Reed').first()).toBeVisible()
      await page.getByRole('link', { name: '艺人' }).click()
      await page.getByRole('link', { name: /^Ada Reed/ }).click()
      await expect(page.getByText('2 张专辑 · 9 首歌曲')).toBeVisible()
      expect((await server.state()).badSignatures).toEqual([])
    })

    test('says when the password is wrong', async ({ page, server }) => {
      await signIn(page, server, kind, 'not-it')
      await expect(page.getByRole('alert')).toHaveText('用户名或密码错误')
      await page.getByLabel('密码').fill('demo-pass')
      await page.getByRole('button', { name: '登录' }).click()
      await expect(page.getByRole('heading', { name: '首页' })).toBeVisible()
    })

    test('likes songs', async ({ page, server }) => {
      await signedIn(page, server, kind)
      await page.getByRole('link', { name: '歌曲' }).click()
      const row = page.getByRole('listitem').filter({ hasText: '便利店' })
      await row.hover()
      await row.getByRole('button', { name: '喜欢', exact: true }).click()
      await expect(row.getByRole('button', { name: '取消喜欢' })).toBeVisible()
      await expect.poll(async () => (await server.state()).favorites).toContain(trackId('城市漫游', '便利店'))

      await page.getByRole('link', { name: '我喜欢的' }).click()
      const songs = page.getByRole('list', { name: '我喜欢的' }).getByRole('listitem')
      await expect(songs).toHaveCount(4)
      await songs.filter({ hasText: '便利店' }).getByRole('button', { name: '取消喜欢' }).click()
      await expect(songs).toHaveCount(3)
      await expect.poll(async () => (await server.state()).favorites).not.toContain(trackId('城市漫游', '便利店'))
    })

    test('makes, fills, renames and deletes a playlist', async ({ page, server }) => {
      const playlist = async (name: string) => (await server.state()).playlists.find((p) => p.name === name)
      await signedIn(page, server, kind)
      await page.getByRole('link', { name: '歌单', exact: true }).click()
      await page.getByRole('main').getByRole('button', { name: '新建歌单' }).click()
      const dialog = page.getByRole('dialog')
      await dialog.getByLabel('名称').fill('夜里听')
      await dialog.getByRole('button', { name: '保存' }).click()

      await expect(page.getByRole('heading', { name: '夜里听' })).toBeVisible()
      for (const title of ['夜航', '雪', '灯塔']) {
        await page.getByLabel('筛选歌曲').fill(title)
        await page.getByRole('button', { name: `加入曲目：${title}` }).click()
        await expect(page.getByRole('button', { name: `已加入：${title}` })).toBeDisabled()
      }
      // Emby keeps the order; fnOS has none to keep, so the arrows aren't there.
      await page.getByRole('button', { name: '歌单曲目' }).click()
      const up = page.getByRole('button', { name: '上移：灯塔' })
      if (kind === 'Emby') await up.click()
      else await expect(up).toHaveCount(0)
      await page.getByRole('button', { name: '保存曲目' }).click()
      const night = { 夜航: trackId('晨光', '夜航'), 灯塔: trackId('晨光', '灯塔'), 雪: trackId('北方来信', '雪') }
      await expect.poll(async () => (await playlist('夜里听'))?.tracks)
        .toEqual(kind === 'Emby' ? [night.夜航, night.灯塔, night.雪] : [night.夜航, night.雪, night.灯塔])

      await page.getByRole('navigation').getByRole('link', { name: '夜里听' }).click()
      const songs = page.getByRole('list', { name: '夜里听' }).getByRole('listitem')
      await expect(songs).toHaveCount(3)
      await page.getByRole('button', { name: '更多操作：雪' }).click()
      await page.getByRole('menuitem', { name: '从歌单中移除' }).click()
      await expect(songs).toHaveCount(2)
      await expect.poll(async () => (await playlist('夜里听'))?.tracks).toEqual([night.夜航, night.灯塔])

      await page.getByRole('link', { name: '歌曲' }).click()
      await page.getByRole('button', { name: '更多操作：100% Rain' }).click()
      await page.getByRole('menuitem', { name: '加入歌单' }).click()
      await dialog.getByRole('button', { name: /夜里听/ }).click()
      await expect(page.getByText('已加入「夜里听」')).toBeVisible()
      expect((await playlist('夜里听'))?.tracks).toHaveLength(3)

      await page.getByRole('navigation').getByRole('link', { name: '夜里听' }).click()
      await page.getByRole('button', { name: '歌单操作：夜里听' }).click()
      await page.getByRole('menuitem', { name: '重命名' }).click()
      await dialog.getByLabel('名称').fill('白天听')
      await dialog.getByRole('button', { name: '保存' }).click()
      await expect(page.getByRole('heading', { name: '白天听' })).toBeVisible()
      expect((await playlist('白天听'))?.tracks).toHaveLength(3)

      await page.getByRole('button', { name: '歌单操作：白天听' }).click()
      await page.getByRole('menuitem', { name: '删除歌单' }).click()
      await dialog.getByRole('button', { name: '删除' }).click()
      await expect(page.getByRole('link', { name: '白天听' })).toHaveCount(0)
      expect(await playlist('白天听')).toBeUndefined()
      expect((await server.state()).badSignatures).toEqual([])
    })

    test('walks down the folders', async ({ page, server }) => {
      await signedIn(page, server, kind)
      await page.getByRole('link', { name: '文件夹' }).click()
      const down = kind === 'Emby' ? ['音乐', '晨光'] : ['音乐', '林一', '晨光']
      for (const name of down) await page.getByRole('button', { name: new RegExp(`^${name}`) }).click()
      await expect(page.getByRole('list', { name: '歌曲' }).getByRole('listitem')).toHaveCount(8)
      await page.getByRole('navigation', { name: '所在位置' }).getByRole('link', { name: '音乐' }).click()
      await expect(page.getByRole('heading', { name: '音乐' })).toBeVisible()
    })

    test('asks for a new login once the old one is dead', async ({ page, server }) => {
      await signedIn(page, server, kind)
      await server.expire()
      await page.getByRole('button', { name: '刷新', exact: true }).click()
      const dialog = page.getByRole('dialog', { name: '登录已过期' })
      await expect(dialog).toBeVisible()
      // Put off, the library is still there to look through.
      await dialog.getByRole('button', { name: '稍后' }).click()
      await expect(page.getByRole('heading', { name: '每日推荐' })).toBeVisible()
      await page.getByRole('button', { name: '刷新', exact: true }).click()
      await dialog.getByRole('button', { name: '重新登录' }).click()
      await expect(page.getByLabel('服务器', { exact: true })).toHaveValue(server.origin)
      await expect(page.getByLabel('用户')).toHaveValue('demo')
      await page.getByLabel('密码').fill('demo-pass')
      await page.getByRole('button', { name: '登录' }).click()
      await expect(page.getByRole('heading', { name: '每日推荐' })).toBeVisible()
    })
  })
}

test('searches the library, then the server, and remembers', async ({ page, server }) => {
  await signedIn(page, server)
  await page.keyboard.press('/')
  const box = page.getByRole('searchbox', { name: '搜索资料库' })
  await expect(box).toBeFocused()
  await box.fill('晨光')
  await expect(page.getByRole('heading', { name: '最佳匹配' })).toBeVisible()
  await expect(page.getByRole('region', { name: '专辑' }).getByRole('link', { name: /^晨光/ })).toBeVisible()
  await box.press('Enter')
  await box.fill('c++')
  await expect(page.getByRole('button', { name: /^C\+\+ Blues/ }).first()).toBeVisible()
  // Not in the library, so the server is asked, with everything that needs care in a signed query.
  await box.fill('100% & 没有')
  await expect(page.getByText('没有找到「100% & 没有」')).toBeVisible()
  await page.getByRole('button', { name: '清除搜索词' }).click()
  await expect(page.getByRole('button', { name: '晨光', exact: true })).toBeVisible()
  await page.getByRole('button', { name: '移除搜索记录：晨光' }).click()
  await expect(page.getByText('输入关键字搜索资料库')).toBeVisible()
  expect((await server.state()).badSignatures).toEqual([])
})

test('shows the last library at once after a reload, whatever the network does', async ({ page, server }) => {
  await signedIn(page, server)
  await page.getByRole('link', { name: '歌曲' }).click()
  await expect(page.getByText('36 首')).toBeVisible()
  await page.route('**/api/**', (route) => route.abort())
  await page.reload()
  await expect(page.getByRole('list', { name: '歌曲' }).getByText('100% Rain')).toBeVisible()
  await expect(page.getByText('36 首')).toBeVisible()
})

test.describe('installed', () => {
  test.use({ serviceWorkers: 'allow' })
  test.skip(({ browserName }) => browserName !== 'chromium', 'Playwright only handles the service workers of Chromium')

  test('opens without a network, and clears what it keeps', async ({ page, server, context }) => {
    const kept = () => page.evaluate(async () => {
      const urls: string[] = []
      for (const name of await caches.keys()) for (const request of await (await caches.open(name)).keys()) urls.push(new URL(request.url).pathname)
      return urls
    })
    await signedIn(page, server)
    await page.evaluate(() => navigator.serviceWorker.ready)
    await page.goto('/library/albums')
    await expect(page.getByRole('link', { name: /^晨光/ })).toBeVisible()
    await expect.poll(kept).toContain('/api/cover')
    // Of what belongs to the account, only covers.
    expect((await kept()).filter((path) => path.startsWith('/api/') && path !== '/api/cover')).toEqual([])

    await context.setOffline(true)
    await page.goto('/library/albums')
    await expect(page.getByRole('link', { name: /^晨光/ }).locator('img[data-loaded]')).toBeVisible()
    await context.setOffline(false)

    await page.goto('/settings')
    await page.getByRole('button', { name: /清理缓存\s*\d+ KB/ }).click()
    await page.getByRole('dialog').getByRole('button', { name: '清理' }).click()
    await expect(page.getByRole('button', { name: /清理缓存\s*0 KB/ })).toBeDisabled()
    expect(await kept()).not.toContain('/api/cover')
    await page.getByRole('link', { name: '首页' }).click()
    await expect(page.getByRole('heading', { name: '每日推荐' })).toBeVisible()
  })
})

test('signs out', async ({ page, server }) => {
  await signedIn(page, server)
  await page.getByRole('link', { name: '设置' }).click()
  await expect(page.getByText('私音 Web 1.1 (22)')).toBeVisible()
  await page.getByRole('button', { name: '断开连接' }).click()
  await page.getByRole('dialog').getByRole('button', { name: '断开连接' }).click()
  await expect(page.getByRole('heading', { name: '连接音乐服务器' })).toBeVisible()
  await page.reload()
  await expect(page.getByRole('heading', { name: '连接音乐服务器' })).toBeVisible()
})

test('keeps to the theme that was chosen', async ({ page, server }) => {
  const background = () => page.evaluate(() => getComputedStyle(document.documentElement).backgroundColor)
  await page.emulateMedia({ colorScheme: 'light' })
  await signedIn(page, server)
  expect(await background()).toBe('rgb(255, 255, 255)')
  await page.emulateMedia({ colorScheme: 'dark' })
  expect(await background()).toBe('rgb(17, 17, 20)')
  await page.getByRole('link', { name: '设置' }).click()
  await page.getByRole('radio', { name: '浅色' }).click()
  expect(await background()).toBe('rgb(255, 255, 255)')
  await page.reload()
  await expect(page.getByRole('radio', { name: '浅色' })).toBeChecked()
  expect(await background()).toBe('rgb(255, 255, 255)')
})
