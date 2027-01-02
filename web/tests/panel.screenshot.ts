import { mkdir } from 'node:fs/promises'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { devices, expect, test, type Locator, type Page, type TestInfo } from '@playwright/test'
import { createServer, type ViteDevServer } from 'vite'

const artifacts = fileURLToPath(new URL('../../artifacts/web/', import.meta.url))
const root = fileURLToPath(new URL('../', import.meta.url))
const insets = { top: 31, right: 46, bottom: 24, left: 18 }
let server: ViteDevServer
let origin: string

test.beforeAll(async () => {
  server = await createServer({ root, server: { host: '127.0.0.1', port: 0, strictPort: true } })
  await server.listen()
  const address = server.httpServer?.address()
  if (!address || typeof address === 'string') throw new Error('Vite did not listen on a TCP port')
  origin = `http://127.0.0.1:${address.port}`
  await mkdir(artifacts, { recursive: true })
})

test.afterAll(async () => { await server?.close() })

async function capture(page: Page, info: TestInfo, name: string) {
  const image = await page.screenshot({ path: join(artifacts, `${name}-${info.project.name}.png`), scale: 'device' })
  const viewport = page.viewportSize()!
  const scale = info.project.use.deviceScaleFactor ?? 1
  expect(image.readUInt32BE(16)).toBe(Math.round(viewport.width * scale))
  expect(image.readUInt32BE(20)).toBe(Math.round(viewport.height * scale))
}

const settingsPanel = (page: Page) => page.getByRole('dialog', { name: 'Settings' })
const list = (page: Page) => page.locator('.settings-scroll')
const tabNames = (page: Page) => page.getByRole('tab').evaluateAll(tabs => tabs.map(tab => tab.getAttribute('aria-label')!))
const wide = (page: Page) => page.viewportSize()!.width > page.viewportSize()!.height
const widePanel = (page: Page) => settingsPanel(page).evaluate(element => element.classList.contains('wide'))

// Layout assertions use the picture's axes even when its boxes are measured on the page.
function localBox(locator: Locator) {
  return locator.evaluate(element => {
    const { x, y, width, height } = element.getBoundingClientRect()
    return element.closest('.picture-layer.sideways')
      ? { x: y, y: innerWidth - x - width, width: height, height: width }
      : { x, y, width, height }
  })
}
/** Two frames: the panel decides its pages in the one after a size change. */
const settled = (page: Page) => page.evaluate(() => new Promise<void>(done =>
  requestAnimationFrame(() => requestAnimationFrame(() => done()))))

async function openSettings(page: Page) {
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await expect(settingsPanel(page)).toBeVisible()
  await settled(page)
}

/** The DOM game of the fixture. */
async function openPanel(page: Page, scenario = 'good') {
  await page.goto(`${origin}/fixture.html?metrics=${scenario}`)
  await expect(page.locator('.stats-pill')).toHaveCount(0)
  await openSettings(page)
  await expect(page.locator('.stats-strip [data-metric="network"]'))
    .toContainText(scenario === 'bad-network' ? '132 ms' : '18 ms')
}

async function safeArea(page: Page) {
  const cdp = await page.context().newCDPSession(page)
  await cdp.send('Emulation.setSafeAreaInsetsOverride', { insets })
}

/** The session-backed fixture: the real stream view and profile. */
async function openSession(page: Page, query = '', large = false) {
  await page.goto(`${origin}/fixture.html?session${query}`)
  if (large) await page.addStyleTag({ content: ':root { font-size: 32px }' })
  await openSettings(page)
}

async function expectTouchTargets(within: Locator) {
  // A checkbox and its text form a single target on the whole label.
  const targets = within.locator('button, input:not(label > [type=checkbox]), label:has(> [type=checkbox])')
  for (const target of await targets.all()) {
    if (!await target.isVisible()) continue
    const box = (await target.boundingBox())!
    expect(box.width, await target.evaluate(element => element.outerHTML)).toBeGreaterThanOrEqual(43.9)
    expect(box.height, await target.evaluate(element => element.outerHTML)).toBeGreaterThanOrEqual(43.9)
  }
}

/** Text that is cut off, controls that overlap or leave the panel, and anything the list hides sideways. */
function layoutFaults(page: Page) {
  return page.evaluate(() => {
    const panel = document.querySelector<HTMLElement>('.settings-panel')!
    const scroll = panel.querySelector<HTMLElement>('.settings-scroll')!
    const faults: string[] = []
    const shown = (element: Element) => element.checkVisibility({ visibilityProperty: true }) &&
      !element.closest('.segment-measure')
    const name = (element: Element) => `${element.tagName.toLowerCase()}.${element.getAttribute('class') ?? ''} ` +
      `"${(element.getAttribute('aria-label') ?? element.textContent ?? '').trim().slice(0, 40)}"`
    const sideways = !!panel.closest('.picture-layer.sideways')
    const outside = (inner: DOMRect, outer: DOMRect) => sideways
      ? inner.top < outer.top - 1 || inner.bottom > outer.bottom + 1
      : inner.left < outer.left - 1 || inner.right > outer.right + 1

    const walker = document.createTreeWalker(panel, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const element = node.parentElement!
      // Text that is only read out draws nothing.
      if (!node.textContent!.trim() || !shown(element) || element.closest('dialog, .visually-hidden')) continue
      const range = document.createRange()
      range.selectNodeContents(node)
      for (const rect of range.getClientRects()) {
        // The categories under a sheet scroll sideways; nothing else does.
        if (!element.closest('.panel-tabs') && outside(rect, panel.getBoundingClientRect()))
          faults.push(`text outside the panel: ${name(element)}`)
        // Scrolling down or up cannot show what lies beside the list.
        if (scroll.contains(element) && outside(rect, scroll.getBoundingClientRect()))
          faults.push(`text beside the list: ${name(element)}`)
        const button = element.closest('button')
        if (button && outside(rect, button.getBoundingClientRect())) faults.push(`text outside its button: ${name(button)}`)
        for (let box: HTMLElement | null = element; box && box !== panel; box = box.parentElement) {
          const style = getComputedStyle(box)
          if ((style.overflowX === 'hidden' || style.overflowX === 'clip') && outside(rect, box.getBoundingClientRect()))
            faults.push(`clipped text: ${name(element)}`)
        }
      }
    }
    if (scroll.scrollWidth > scroll.clientWidth + 1) faults.push(`list scrolls sideways by ${scroll.scrollWidth - scroll.clientWidth}`)

    const overlap = (elements: Element[]) => elements.forEach((first, index) => {
      for (const second of elements.slice(index + 1)) {
        if (first.contains(second) || second.contains(first)) continue
        const a = first.getBoundingClientRect(), b = second.getBoundingClientRect()
        const width = Math.min(a.right, b.right) - Math.max(a.left, b.left)
        const height = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top)
        // Segments share their hairline.
        if (width > 1.5 && height > 1.5) faults.push(`overlap: ${name(first)} and ${name(second)}`)
      }
    })
    // The list's own content may lie below its edge, so it is compared apart.
    overlap([...scroll.querySelectorAll('button, input, output, h3, .setting-label, .preset-label, .kind-mark, p')].filter(shown))
    const around = [...panel.querySelectorAll('button, .panel-stats, .panel-banner, .panel-help, .settings-scroll')]
      .filter(element => shown(element) && !element.closest('dialog') && (element === scroll || !scroll.contains(element)))
    // The categories scroll inside their own box.
    overlap(around.filter(element => !element.closest('.panel-tabs')).concat(panel.querySelector('.panel-tabs')!))
    return faults
  })
}

/** The whole of one box lies in another, to within a pixel. */
async function expectInside(inner: Locator, outer: Locator) {
  // Both boxes from one moment: the stats line can grow between two reads and move them.
  const { a, b, what } = await inner.evaluate((element, container) => {
    const box = (of: Element) => {
      const { x, y, width, height } = of.getBoundingClientRect()
      return { x, y, width, height }
    }
    return { a: box(element), b: box(container as Element), what: element.textContent ?? '' }
  }, await outer.elementHandle())
  expect(a.x, what).toBeGreaterThanOrEqual(b.x - 1)
  expect(a.x + a.width, what).toBeLessThanOrEqual(b.x + b.width + 1)
  expect(a.y, what).toBeGreaterThanOrEqual(b.y - 1)
  expect(a.y + a.height, what).toBeLessThanOrEqual(b.y + b.height + 1)
}

/** Every row can be scrolled fully into view, and so can every button and slider. */
async function expectReachable(page: Page) {
  const faults = await list(page).evaluate(scroll => {
    const found: string[] = []
    const parts = scroll.querySelectorAll<HTMLElement>('.setting-row, .preset-row, button, input, .control-status, h3')
    for (const part of parts) {
      if (!part.checkVisibility({ visibilityProperty: true }) || part.closest('.segment-measure')) continue
      part.scrollIntoView({ block: 'nearest', inline: 'nearest' })
      const box = part.getBoundingClientRect(), view = scroll.getBoundingClientRect()
      if (box.top < view.top - 1 || box.bottom > view.bottom + 1 || box.left < view.left - 1 || box.right > view.right + 1)
        found.push(`${part.tagName} "${part.textContent!.trim().slice(0, 40)}" ${Math.round(box.width)}x${Math.round(box.height)}` +
          ` in ${Math.round(view.width)}x${Math.round(view.height)}`)
    }
    scroll.scrollTop = 0
    return found
  })
  expect(faults).toEqual([])
}

test('opens again on the tab, row and scroll it was left at', async ({ page }) => {
  await openPanel(page)
  const scroll = () => list(page).evaluate(element => element.scrollTop)
  const place = () => page.evaluate(() => [document.querySelector('[role="tab"][aria-selected="true"]')?.id,
    document.querySelector('[data-selected]')?.getAttribute('data-setting-key')])
  await page.getByRole('tab').last().click()
  await settled(page)
  const rows = page.locator('.setting-group:not(.off) .setting-row')
  await rows.last().locator('button:enabled, input:enabled').first().focus()
  await list(page).evaluate(element => { element.scrollTop = element.scrollHeight })
  await settled(page)
  const before = [...await place(), await scroll()]
  await page.getByRole('button', { name: 'Resume' }).click()
  await expect(page.locator('.stats-strip')).toHaveCount(0)
  await openSettings(page)
  await settled(page)
  expect([...await place(), await scroll()]).toEqual(before)
  expect(await list(page).evaluate(element => element.contains(document.activeElement))).toBe(true)
})

test('panel layout and touch targets', async ({ page }, info) => {
  await openPanel(page)
  const panel = settingsPanel(page)
  const box = (await panel.boundingBox())!
  const viewport = page.viewportSize()!
  expect(box.x + box.width).toBeCloseTo(viewport.width, 0)
  expect(box.y + box.height).toBeCloseTo(viewport.height, 0)
  if (wide(page)) {
    expect(box.y).toBe(0)
    expect(box.width).toBeCloseTo(Math.min(580, viewport.width * 0.66), 0)
    await expect(page.getByRole('button', { name: 'Close settings' })).toHaveCount(0)
  } else {
    expect(box.width).toBeCloseTo(viewport.width, 0)
    expect(box.height).toBeCloseTo(viewport.height * 0.78, 0)
    await expect(page.getByRole('button', { name: 'Close settings' })).toBeVisible()
  }
  await expectTouchTargets(panel)
  expect(await layoutFaults(page)).toEqual([])
  await expect(page.locator('.stats-strip [data-metric="fps"]')).toContainText(/FPS \d+/, { timeout: 8_000 })
  await capture(page, info, 'panel')
})

test('the long list shows its rows, with the stats and categories on screen', async ({ page }, info) => {
  await openSession(page)
  expect(await tabNames(page)).toEqual(['Session', 'Performance', 'Display', 'Controls', 'Sound', 'Advanced'])
  const measured = await list(page).evaluate(scroll => {
    const view = scroll.getBoundingClientRect()
    const rows = [...scroll.querySelectorAll('.setting-group:not(.off) :is(.setting-row, .preset-row)')]
      .map(row => row.getBoundingClientRect())
    const sideways = !!scroll.closest('.picture-layer.sideways')
    return {
      width: scroll.clientWidth, height: scroll.clientHeight, rows: rows.length,
      full: rows.filter(row => sideways ? row.left >= view.left - 0.5 && row.right <= view.right + 0.5
        : row.top >= view.top - 0.5 && row.bottom <= view.bottom + 0.5).length,
      heights: [...new Set(rows.map(row => Math.round(sideways ? row.width : row.height)))].join('/'),
    }
  })
  const panel = (await settingsPanel(page).boundingBox())!
  console.log(`rows ${info.project.name}: ${measured.full} of ${measured.rows} fully visible, row height ${measured.heights}, ` +
    `list ${measured.width}x${measured.height}, panel ${Math.round(panel.width)}x${Math.round(panel.height)}`)
  expect(measured.rows).toBe(16)
  if (info.project.name.startsWith('phone')) expect(measured.full).toBeGreaterThanOrEqual(6)
  await expect(page.locator('.stats-strip')).toBeInViewport({ ratio: 1 })
  // One line at normal text size, also with a metric that will not come.
  await expect(page.locator('.stats-strip .visually-hidden').first()).toHaveText('Unavailable')
  const lines = await page.locator('.stats-strip > span').evaluateAll(items =>
    new Set(items.map(item => {
      const box = item.getBoundingClientRect()
      return Math.round(item.closest('.picture-layer.sideways') ? box.right : box.top)
    })).size)
  expect(lines).toBe(1)
  for (const tab of await page.getByRole('tab').all()) await expectInside(tab, page.locator('.panel-tabs'))
  await expectTouchTargets(settingsPanel(page))
  expect(await layoutFaults(page)).toEqual([])
  await capture(page, info, 'long-list')
  await expectReachable(page)
  await page.getByRole('tab', { name: 'Controls' }).click()
  await expect(page.locator('[data-group=controls] .setting-label').evaluateAll(nodes =>
    nodes.slice(0, 4).map(node => node.textContent))).resolves.toEqual([
      'Player name', 'Join automatically next time', 'Extra controls', 'Local prediction',
    ])
  await page.getByLabel('Player name').fill('Alex')
  await expect(page.locator('.panel-help')).toHaveText('This device. Takes effect next session.')
  await capture(page, info, 'playing-settings')
  await expect(page.getByLabel('Join automatically next time')).not.toBeChecked()
  await expect(page.getByRole('switch', { name: 'Extra controls' })).toBeChecked()
  await expect(page.getByLabel('Local prediction')).toBeChecked()
  await expectTouchTargets(settingsPanel(page))
  expect(await layoutFaults(page)).toEqual([])
  await expectReachable(page)
})

test('Performance groups picture resolution and the device switches with or without the host profile and shaders', async ({ page }, info) => {
  for (const session of ['', '=live']) {
    for (const shaders of [false, true]) {
      await openSession(page, session + (shaders ? '&shaders' : ''))
      const rows = page.locator('[data-group=performance] [data-setting-key^="shell:moving_"]')
      const resolution = page.locator('[data-group=performance] [data-setting-key="shell:picture_resolution"]')
      await expect(resolution.locator('.setting-label')).toHaveText('Picture resolution')
      await expect(resolution.getByRole('button', { name: '100%' })).toHaveAttribute('aria-pressed', 'true')
      await expect(rows.locator('.setting-label')).toHaveText([
        ...(shaders ? ['Moving effects'] : []), 'Moving particles', 'Moving background',
      ])
      await expect(page.locator('[data-setting-key^="shell:moving_"]')).toHaveCount(shaders ? 3 : 2)
      for (const button of await rows.getByRole('switch').all()) await expect(button).toBeChecked()
      if (!shaders || !session) continue
      const background = page.getByRole('switch', { name: 'Moving background' })
      await background.focus()
      await expect(page.locator('.panel-help')).toHaveText(
        'This device. Show motion behind the game. Turn off to hold it still and save battery. Takes effect now.')
      // A rotated edge can round to a fractional pixel in IntersectionObserver.
      for (const row of await rows.all()) await expectInside(row, list(page))
      await expectInside(resolution, list(page))
      expect(await layoutFaults(page)).toEqual([])
      await capture(page, info, 'performance')
      await background.click()
      await page.getByRole('button', { name: 'Resume' }).click()
      await openSettings(page)
      await expect(background).not.toBeChecked()
      await background.click()
    }
  }
})

test('the live view uses categories and Performance fits without scrolling', async ({ page }, info) => {
  await openSession(page, '=live')
  expect(await tabNames(page)).toEqual(['Session', 'Performance', 'Display', 'Controls', 'Sound'])
  expect(await list(page).evaluate(scroll => scroll.scrollHeight <= scroll.clientHeight)).toBe(true)
  await expectTouchTargets(settingsPanel(page))
  expect(await layoutFaults(page)).toEqual([])
  await capture(page, info, 'short-list')
})

test('the Session page holds the game buttons, the seats and Leave', async ({ page }, info) => {
  await openSession(page)
  await page.getByRole('tab', { name: 'Session' }).click()
  await expect(page.locator('[data-action-id]')).toHaveCount(4)
  await expect(page.locator('[data-seat-id]')).toHaveCount(32)
  await expect(page.locator('[data-action-id="end_turn"]')).toBeEnabled()
  await expectTouchTargets(settingsPanel(page))
  expect(await layoutFaults(page)).toEqual([])
  await capture(page, info, 'session')
  await expectReachable(page)
  await page.getByRole('button', { name: 'Leave session' }).scrollIntoViewIfNeeded()
  await expect(page.getByRole('button', { name: 'Leave session' })).toBeInViewport({ ratio: 1 })
})

test('an All seats change is asked about in a dialog', async ({ page }, info) => {
  await openSession(page)
  await page.getByRole('switch', { name: 'Freeze background on host' }).click()
  const dialog = page.getByRole('alertdialog', { name: 'Change this for all seats?' })
  await expect(dialog).toBeVisible()
  await expect(dialog.getByRole('listitem')).toHaveText('Freeze background on host: Off → On')
  await expect(dialog.getByRole('button', { name: 'Cancel' })).toBeFocused()
  await expect(dialog).toBeInViewport({ ratio: 1 })
  await expectTouchTargets(dialog)
  await capture(page, info, 'dialog')
})

// A key that opens the dialog must not also press the button that takes focus.
for (const press of ['Enter', 'Space']) {
  for (const profile of ['host', 'host-steps']) {
    test(`${press} leaves the dialog open with Cancel focused, from every control of ${profile}`, async ({ page }, info) => {
      test.skip(info.project.name !== 'desktop', 'the keys do not depend on the size')
      await openSession(page, `&profile=${profile}`)
      const dialog = page.getByRole('alertdialog')
      const controls = [
        page.getByRole('switch', { name: 'Host effects' }),
        page.getByRole('group', { name: 'Host mode' }).getByRole('button', { name: 'High' }),
        page.getByRole('group', { name: 'Host size' }).getByRole('button', { name: 'Next' }),
        profile === 'host' ? page.getByRole('button', { name: 'Eco' })
          : page.getByRole('group', { name: 'Preset' }).getByRole('button', { name: 'Next' }),
      ]
      for (const control of controls) {
        await control.focus()
        await page.keyboard.press(press)
        await settled(page)
        await expect(dialog).toBeVisible()
        await expect(dialog.getByRole('button', { name: 'Cancel' })).toBeFocused()
        await page.keyboard.press('Escape')
        await expect(dialog).toHaveCount(0)
      }
    })
  }
}

// Away from the panel's own keys, Escape reaches it as Android's Back does: as a close request.
test('a close request takes one layer at a time and adds no history', async ({ page }) => {
  await openSession(page, '&profile=host')
  const dialog = page.getByRole('alertdialog')
  const entries = await page.evaluate(() => history.length)
  const request = async () => {
    await page.evaluate(() => (document.activeElement as HTMLElement).blur())
    await page.keyboard.press('Escape')
    await settled(page)
  }
  await page.getByRole('switch', { name: 'Host effects' }).click()
  await expect(dialog).toBeVisible()
  await request()
  await expect(dialog).toHaveCount(0)
  await expect(settingsPanel(page)).toBeVisible()
  await request()
  await expect(settingsPanel(page)).toHaveCount(0)

  // A number still being edited is asked about, and the panel can still be closed after it.
  await openSettings(page)
  const slider = page.getByRole('slider', { name: 'Host frame limit' })
  await slider.focus()
  await page.keyboard.press('ArrowLeft')
  await page.evaluate(() => document.querySelector('.settings-panel')!
    .addEventListener('keydown', event => event.stopImmediatePropagation(), { capture: true, once: true }))
  await page.keyboard.press('Escape')
  await settled(page)
  await expect(dialog).toBeVisible()
  await expect(settingsPanel(page)).toBeVisible()
  await request()
  await expect(dialog).toHaveCount(0)
  await expect(settingsPanel(page)).toBeVisible()
  await request()
  await expect(settingsPanel(page)).toHaveCount(0)
  expect(await page.evaluate(() => history.length)).toBe(entries)
})

test('Enter on a slider asks about the new number and waits for the answer', async ({ page }, info) => {
  test.skip(info.project.name !== 'desktop', 'the keys do not depend on the size')
  await openSession(page, '&profile=host')
  const slider = page.getByRole('slider', { name: 'Host frame limit' })
  const dialog = page.getByRole('alertdialog')
  await slider.focus()
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('Enter')
  await settled(page)
  await expect(dialog.getByRole('listitem')).toHaveText('Host frame limit: 60 → 70')
  await expect(dialog.getByRole('button', { name: 'Cancel' })).toBeFocused()
  await page.keyboard.press('Tab')
  await page.keyboard.press('Enter')
  await expect(dialog).toHaveCount(0)
  await expect(slider).toHaveValue('70')
  await expect(slider).toBeFocused()
})

test('the view-only banner takes the danger colours', async ({ page }) => {
  await openSession(page, '&access=view')
  const banner = page.getByRole('status').filter({ hasText: 'View only' })
  await expect(banner).toHaveCSS('color', 'rgb(255, 176, 167)')
  await expect(banner).toHaveCSS('background-color', 'rgb(74, 39, 38)')
  await expect(page.getByRole('switch', { name: 'Freeze background on host' })).toBeDisabled()
})

for (const [variant, query] of [['Spanish', '&labels=es'], ['Chinese', '&labels=zh'], ['unbroken', '&profile=short']] as const) {
  test(`${variant} labels stay whole at 200% text inside the safe areas`, async ({ page }, info) => {
    await safeArea(page)
    await openSession(page, query, true)
    const { width, height } = page.viewportSize()!
    const ids = await page.getByRole('tab').evaluateAll(tabs => tabs.map(tab => tab.getAttribute('data-tab')!))
    for (const id of ids) {
      const tab = page.locator(`[data-tab="${id}"]`)
      await tab.click()
      await settled(page)
      await expectInside(tab, page.locator('.panel-tabs'))
      // The long value of the stepper.
      const textures = page.locator('[data-setting-key="textures"]')
      if (await textures.isVisible()) {
        for (let step = 0; step < 3; step++) await textures.getByRole('button', { name: 'Next' }).click()
        await settled(page)
        if (variant === 'Spanish') await expect(textures.locator('output')).toContainText('Originales sin comprimir')
      }
      expect(await layoutFaults(page), id).toEqual([])
      await expectReachable(page)
      if (variant === 'Spanish' && id === ids[1]) await capture(page, info, 'text-200')
    }
    // Contents stay clear of the insets; the panel's ground runs to the edges.
    const panel = (await settingsPanel(page).boundingBox())!
    expect(panel.x + panel.width).toBeCloseTo(width, 0)
    expect(panel.y + panel.height).toBeCloseTo(height, 0)
    const controls = await settingsPanel(page).locator('button:visible, .settings-scroll, .stats-strip').all()
    for (const control of controls) {
      if (await control.evaluate(element => !!element.closest('.settings-scroll, .panel-tabs') &&
        !element.matches('.settings-scroll'))) continue
      const box = (await control.boundingBox())!
      expect(box.x).toBeGreaterThanOrEqual(insets.left - 0.5)
      expect(box.x + box.width).toBeLessThanOrEqual(width - insets.right + 0.5)
      expect(box.y).toBeGreaterThanOrEqual(insets.top - 0.5)
      expect(box.y + box.height).toBeLessThanOrEqual(height - insets.bottom + 0.5)
    }
  })
}

test('a very long range number stays whole at 200% text inside the safe areas', async ({ page }) => {
  await safeArea(page)
  await openSession(page, '&profile=tiny', true)
  const row = page.locator('[data-setting-key="tiny"]')
  await row.scrollIntoViewIfNeeded()
  await expect(row.locator('output')).toHaveText('0.00000000000')
  await settled(page)
  expect(await layoutFaults(page)).toEqual([])
  await expectTouchTargets(settingsPanel(page))
  await expectReachable(page)
})

test('a resize brings the focused row back into the list', async ({ page }, info) => {
  test.skip(info.project.name !== 'desktop', 'the sizes are set by the test')
  await openSession(page)
  const slider = page.getByRole('slider', { name: 'Host frame limit' })
  await slider.focus()
  await expect(slider).toBeInViewport({ ratio: 1 })
  for (const [width, height] of [[889, 400], [400, 889], [889, 400]] as const) {
    await page.setViewportSize({ width, height })
    await settled(page)
    await expect(slider).toBeFocused()
    await expectInside(page.locator('[data-setting-key="host_rate"]'), list(page))
  }
})

test('segments give way to a stepper when they do not fit beside the label', async ({ page }, info) => {
  test.skip(info.project.name !== 'desktop', 'one row width is enough')
  await page.setViewportSize({ width: 451, height: 889 })
  await openSession(page, '&profile=wide')
  const wideRow = page.locator('[data-setting-key="wide"]')
  const narrowRow = page.locator('[data-setting-key="narrow"]')
  // The wide glyphs' segments fit the row, though not beside its label.
  const { room, segments } = await wideRow.evaluate(row => ({
    room: row.clientWidth - parseFloat(getComputedStyle(row).paddingLeft) - parseFloat(getComputedStyle(row).paddingRight),
    segments: row.querySelector<HTMLElement>('.segment-measure > div')!.offsetWidth,
  }))
  expect(segments).toBeLessThanOrEqual(room)
  expect(segments).toBeGreaterThan(room - 140)
  await expect(wideRow.locator('.stepper')).toBeVisible()
  await expect(narrowRow.locator('.segments')).toBeVisible()
  for (const row of [wideRow, narrowRow]) {
    const label = (await row.locator('.setting-label').boundingBox())!
    const control = (await row.locator('.setting-control').boundingBox())!
    expect(control.y).toBeLessThan(label.y + label.height)
    expect(control.x).toBeGreaterThanOrEqual(label.x + label.width)
  }
  await expectTouchTargets(settingsPanel(page))
  expect(await layoutFaults(page)).toEqual([])
})

for (const large of [false, true]) {
  test(`a long unbroken help wraps and can be read at ${large ? 200 : 100}% text`, async ({ page }) => {
    await openSession(page, '&profile=word', large)
    const strip = page.locator('.panel-help')
    await expect(strip).toContainText('n'.repeat(200))
    const size = () => strip.evaluate(element => ({
      sideways: element.scrollWidth - element.clientWidth, down: element.scrollHeight - element.clientHeight,
    }))
    expect((await size()).sideways).toBeLessThanOrEqual(0)
    if ((await size()).down > 0) {
      await expect(strip).toHaveAttribute('tabindex', '0')
      await strip.focus()
      await page.keyboard.press('End')
      await expect.poll(() => strip.evaluate(element =>
        element.scrollHeight - element.clientHeight - element.scrollTop)).toBeLessThanOrEqual(1)
    } else await expect(strip).not.toHaveAttribute('tabindex')
  })
}

test('one page is chosen only while it fits beside the help that is showing', async ({ page }, info) => {
  test.skip(info.project.name !== 'desktop', 'the heights are swept at one width')
  const state = async () => ({
    single: (await tabNames(page)).includes('Settings'),
    overflow: await list(page).evaluate(scroll => scroll.scrollHeight > scroll.clientHeight),
  })
  await openSession(page, '&profile=help')
  const single: number[] = []
  const faults: number[] = []
  let paged = 0
  for (let height = 1000; height >= 400; height -= 8) {
    await page.setViewportSize({ width: 1280, height })
    await settled(page)
    const found = await state()
    if (found.single) single.push(height)
    else paged++
    if (found.single && found.overflow) faults.push(height)
  }
  expect(faults, 'one page that has to scroll').toEqual([])
  expect(single.length).toBeGreaterThan(0)
  expect(paged).toBeGreaterThan(0)
  // The same answers when the panel is opened at the boundary.
  const least = single.at(-1)!
  for (const [height, expected] of [[least, true], [least - 8, false]] as const) {
    await page.setViewportSize({ width: 1280, height })
    await openSession(page, '&profile=help')
    expect(await state()).toMatchObject({ single: expected, ...expected ? { overflow: false } : {} })
  }
})

test('turning the screen keeps focus on a category tab', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-landscape', 'one phone is turned both ways')
  await openSession(page, '&profile=short')
  await page.getByRole('tab', { name: 'Display' }).focus()
  await page.keyboard.press('Enter')
  const focused = () => page.evaluate(() => (document.activeElement as HTMLElement).dataset.tab)
  const current = () => page.locator('[role="tab"][aria-selected="true"]').getAttribute('data-tab')
  expect(await focused()).toBe('display')
  const seen = new Set<string>()
  for (const [width, height] of [[400, 889], [889, 400], [1280, 1100], [889, 400], [400, 889]] as const) {
    const before = (await focused())!
    await page.setViewportSize({ width, height })
    await settled(page)
    const ids = await page.getByRole('tab').evaluateAll(tabs => tabs.map(tab => tab.getAttribute('data-tab')!))
    await expect.poll(focused).toBe(ids.includes(before) ? before : await current())
    seen.add(ids.join())
  }
  expect([...seen].sort()).toEqual(['session,performance,display,controls,sound', 'session,settings'])
})

/** The focused element, and whether a focus ring is drawn on it or on its segment. */
function focused(page: Page) {
  return page.evaluate(() => {
    const element = document.activeElement as HTMLElement
    const ring = [element, ...element.querySelectorAll('span')].some(part => {
      const style = getComputedStyle(part)
      return style.outlineStyle === 'solid' && parseFloat(style.outlineWidth) >= 2
    })
    return {
      ring, tab: element.dataset.tab, key: element.closest<HTMLElement>('[data-setting-key]')?.dataset.settingKey,
      name: element.getAttribute('aria-label') ?? element.textContent!.trim(),
    }
  })
}

/** Presses a key until the focused element answers, checking the ring on every stop. */
async function pressUntil(page: Page, key: string, found: (at: Awaited<ReturnType<typeof focused>>) => boolean) {
  for (let presses = 0; presses < 40; presses++) {
    await page.keyboard.press(key)
    const at = await focused(page)
    expect(at.ring, `focus ring on ${at.name}`).toBe(true)
    if (found(at)) return at
  }
  throw new Error(`${key} never reached the control`)
}

test('the keyboard alone covers category, row, value, dialog and close', async ({ page }) => {
  await page.goto(`${origin}/fixture.html?session`)
  const gear = page.getByRole('button', { name: 'Settings', exact: true })
  await expect(gear).toBeVisible()
  await pressUntil(page, 'Tab', at => at.name === 'Settings')
  await page.keyboard.press('Enter')
  await expect(settingsPanel(page)).toBeVisible()
  await settled(page)
  expect(await focused(page)).toMatchObject({ ring: true, name: 'Smooth' })

  // Category.
  await pressUntil(page, 'Shift+Tab', at => at.tab === 'performance')
  const [next, previous] = await widePanel(page) ? ['ArrowDown', 'ArrowUp'] : ['ArrowRight', 'ArrowLeft']
  await page.keyboard.press(next!)
  expect(await focused(page)).toMatchObject({ ring: true, tab: 'display' })
  // Row and value.
  await pressUntil(page, 'Tab', at => at.key === 'contrast')
  await page.keyboard.press('Space')
  await expect(page.getByRole('switch', { name: 'High contrast' })).toBeChecked()

  // Dialog.
  await pressUntil(page, 'Shift+Tab', at => at.tab === 'display')
  await page.keyboard.press(previous!)
  await pressUntil(page, 'Tab', at => at.key === 'freeze')
  const freeze = page.getByRole('switch', { name: 'Freeze background on host' })
  const dialog = page.getByRole('alertdialog')
  await page.keyboard.press('Space')
  await expect(dialog).toBeVisible()
  expect(await focused(page)).toMatchObject({ ring: true, name: 'Cancel' })
  await page.keyboard.press('Escape')
  await expect(dialog).toHaveCount(0)
  await expect(settingsPanel(page)).toBeVisible()
  expect(await focused(page)).toMatchObject({ ring: true, key: 'freeze' })
  await page.keyboard.press('Space')
  await pressUntil(page, 'Tab', at => at.name === 'Change')
  await page.keyboard.press('Enter')
  await expect(freeze).toBeChecked()
  expect(await focused(page)).toMatchObject({ ring: true, key: 'freeze' })

  // Close: Resume on the rail, and after it the sheet's own button.
  await pressUntil(page, 'Tab', at => at.name === 'Resume')
  if (!await widePanel(page)) await pressUntil(page, 'Tab', at => at.name === 'Close settings')
  await page.keyboard.press('Enter')
  await expect(settingsPanel(page)).toHaveCount(0)
  await expect(gear).toBeFocused()
  expect((await focused(page)).ring).toBe(true)
})

test('names, roles and states are in the accessibility tree', async ({ page }) => {
  await openSession(page)
  const cdp = await page.context().newCDPSession(page)
  const tree = async () => {
    const { nodes } = await cdp.send('Accessibility.getFullAXTree')
    return nodes.filter(node => !node.ignored).map(node => ({
      ...Object.fromEntries((node.properties ?? []).map(property => [property.name, property.value.value])),
      role: node.role?.value as string, name: node.name?.value as string,
      value: node.value?.value as string | number | undefined, description: node.description?.value as string | undefined,
    }) as Record<string, unknown>)
  }
  let nodes = await tree()
  const node = (role: string, name: string) => {
    const found = nodes.find(item => item.role === role && item.name === name)
    expect(found, `${role} "${name}"`).toBeDefined()
    return found!
  }
  node('dialog', 'Settings')
  expect(node('tablist', 'Categories').orientation).toBe(await widePanel(page) ? 'vertical' : 'horizontal')
  expect(node('tab', 'Performance').selected).toBe(true)
  for (const name of ['Session', 'Display', 'Controls', 'Sound', 'Advanced']) expect(node('tab', name).selected).toBe(false)
  node('tabpanel', 'Performance')
  for (const name of ['Preset', 'Effects quality', 'Texture size', 'Frame pacing']) node('group', name)
  // pressed, checked and disabled come as strings or booleans by role.
  expect(String(node('button', 'Smooth').pressed)).toBe('true')
  expect(String(node('button', 'Quality').pressed)).toBe('false')
  expect(node('button', 'Smooth').description).toBe('This device. Steady frames. Takes effect now.')
  expect(String(node('switch', 'Freeze background on host').checked)).toBe('false')
  expect(node('slider', 'Refresh rate').value).toBe(30)
  expect(node('button', 'Previous').disabled).toBe(true)
  expect(node('button', 'Next').disabled).not.toBe(true)
  node('button', 'Resume')

  await page.getByRole('switch', { name: 'Freeze background on host' }).focus()
  nodes = await tree()
  expect(node('switch', 'Freeze background on host').description)
    .toBe('All seats. Freeze background on host for this game. Reconnects the stream.')
  await page.keyboard.press('Space')
  await expect(page.getByRole('alertdialog')).toBeVisible()
  nodes = await tree()
  expect(node('alertdialog', 'Change this for all seats?').modal).toBe(true)
  node('button', 'Cancel')
  node('button', 'Change')
})

test('commits a refresh rate drag after rendering its preview', async ({ page }) => {
  await openPanel(page)
  const row = page.locator('[data-setting-key="refresh_rate"]')
  const input = row.locator('input')
  const balanced = page.locator('[data-preset-id="balanced"]')
  await expect(input).toHaveValue('30')
  await expect(balanced).toHaveAttribute('aria-pressed', 'true')
  await input.scrollIntoViewIfNeeded()
  const box = (await input.boundingBox())!
  const y = box.y + box.height / 2
  await page.mouse.move(box.x + box.width / 3, y)
  await page.mouse.down()
  await page.mouse.move(box.x + box.width * 2 / 3, y)
  await settled(page)
  await expect(input).toHaveValue('45', { timeout: 1000 })
  await expect(row.locator('output')).toHaveText('45')
  await page.mouse.up()
  await expect(input).toHaveValue('45')
  await expect(balanced).toHaveAttribute('aria-pressed', 'false')
  await page.getByRole('button', { name: 'Resume' }).click()
  await openSettings(page)
  await expect(input).toHaveValue('45')
  await expect(row.locator('output')).toHaveText('45')
})

async function enablePill(page: Page, scenario: string) {
  await openPanel(page, scenario)
  const display = page.getByRole('tab', { name: 'Display' })
  if (await display.count()) await display.click()
  await page.getByRole('switch', { name: 'Show stats pill' }).click()
  await page.getByRole('button', { name: 'Resume' }).click()
  const pill = page.getByRole('button', { name: /Connection health,/ })
  const latency = scenario === 'bad-network' ? 180 : 74
  await expect(pill).toHaveText(new RegExp(`^\\d+ FPS\\s*·\\s*Input ${latency} ms$`))
  return pill
}

test('opt-in stats pill on the game', async ({ page }, info) => {
  const requests: string[] = []
  page.on('request', request => {
    if (request.resourceType() === 'fetch' && new URL(request.url()).pathname.endsWith('couch_client_core_wasm_bg.wasm')) {
      requests.push(request.url())
    }
  })
  const pill = await enablePill(page, 'good')
  expect(requests).toHaveLength(1)
  const box = (await pill.boundingBox())!
  const settingsBox = (await page.getByRole('button', { name: 'Settings', exact: true }).boundingBox())!
  expect(box.height).toBeGreaterThanOrEqual(44)
  expect(box.x + box.width <= settingsBox.x || box.y >= settingsBox.y + settingsBox.height).toBe(true)
  await capture(page, info, 'pill')
})

test('bad-network health card', async ({ page }, info) => {
  const pill = await enablePill(page, 'bad-network')
  await pill.click()
  const card = page.getByRole('dialog', { name: 'Connection health' })
  await expect(card.getByRole('heading')).toHaveText('Your network is the slow link.')
  const network = card.locator('[data-metric="network"]')
  await expect(network).toContainText('132 ms')
  await expect(network).toContainText('p95 134 ms', { timeout: 8_000 })
  const fps = card.locator('[data-metric="fps"]')
  await expect(fps).toContainText('of 30')
  await expect(fps).toContainText(/\d+ samples/)
  await expect(fps).not.toContainText(/p50|p95/)
  await expect(card.locator('.health-fixes')).toHaveCount(0)
  await expect(card.getByText('Move closer to your router or use a more stable connection.')).toBeInViewport()
  await expect(card.getByRole('button', { name: /All settings/ })).toBeInViewport()
  for (const target of await card.getByRole('button').all()) {
    const box = (await target.boundingBox())!
    expect(box.width).toBeGreaterThanOrEqual(44)
    expect(box.height).toBeGreaterThanOrEqual(44)
  }
  await capture(page, info, 'health')
})

test('play controls have bare targets, a focus ring, and a gap for game input', async ({ page }, info) => {
  await page.goto(origin + '/fixture.html')
  const gear = page.getByRole('button', { name: 'Settings', exact: true })
  const full = page.getByRole('button', { name: 'Enter fullscreen' })
  await expect(gear).toBeVisible()
  await expect(full).toBeVisible()
  const overlay = page.locator('.play-controls')
  for (const side of ['top', 'bottom']) {
    for (const alignment of ['left', 'center', 'right']) {
      await overlay.evaluate((el, position) => el.setAttribute('data-anchor', position), side + '-' + alignment)
      const box = (await gear.boundingBox())!
      const other = (await full.boundingBox())!
      const { width, height } = page.viewportSize()!
      expect(box.y).toBe(side === 'top' ? 8 : height - 52)
      expect(box.x).toBe(alignment === 'left' ? 8 : alignment === 'right' ? width - 52 : width / 2 - 22)
      expect(other.x).toBe(box.x + (alignment === 'right' ? -52 : 52))
      expect(await page.evaluate(([x, y]) => !!document.elementFromPoint(x, y)?.closest('.game-view'),
        [Math.min(box.x, other.x) + 48, box.y + 20])).toBe(true)
    }
  }
  await overlay.evaluate(el => el.setAttribute('data-anchor', 'top-center'))
  await capture(page, info, 'controls')
  await page.getByRole('button', { name: 'Select tile 05' }).focus()
  await page.keyboard.press('Tab')
  await expect(gear).toBeFocused()
  await expect(gear).toHaveCSS('outline-style', 'solid')
  for (const icon of [gear, full]) {
    await expect(icon).toHaveText('')
    await icon.hover()
    await expect(icon).toHaveCSS('background-color', 'rgba(0, 0, 0, 0)')
    await page.mouse.down()
    await expect(icon).toHaveCSS('background-color', 'rgba(0, 0, 0, 0)')
    await expect(icon).toHaveCSS('border-width', '0px')
    await page.mouse.move(10, 100)
    await page.mouse.up()
  }
  await full.click()
  const exit = page.getByRole('button', { name: 'Exit fullscreen' })
  await expect(exit).toBeVisible()
  await exit.click()
  await expect(full).toBeVisible()
})

test('fullscreen is omitted when the document cannot enter it', async ({ page }) => {
  await page.addInitScript(() => Object.defineProperty(document, 'fullscreenEnabled', { value: false }))
  await page.goto(origin + '/fixture.html')
  await expect(page.getByRole('button', { name: 'Settings', exact: true })).toBeVisible()
  await expect(page.locator('.play-controls button')).toHaveCount(1)
})

test('install suggestion is on Display and the steps return focus', async ({ browser }, info) => {
  test.skip(info.project.name === 'desktop', 'the two phone orientations cover the card')
  const portrait = info.project.name === 'phone-portrait'
  const viewport = portrait ? { width: 393, height: 700 } : { width: 844, height: 340 }
  const context = await browser.newContext({ ...devices['iPhone 13'], viewport })
  try {
    await context.addInitScript(() => Object.defineProperty(document, 'fullscreenEnabled', { value: false }))
    const page = await context.newPage()
    await openSession(page)
    const card = page.locator('.install-hint')
    for (const tab of await page.getByRole('tab').all()) {
      await tab.click()
      await expect(card).toHaveCount(1)
      if (await tab.getAttribute('data-tab') === 'display') await expect(card).toBeVisible()
      else await expect(card).toBeHidden()
    }
    await page.getByRole('tab', { name: 'Display' }).click()
    const show = card.getByRole('button', { name: 'Show me how' })
    await expect(card).toBeVisible()
    await expectTouchTargets(card)
    expect(await layoutFaults(page)).toEqual([])
    const summary = await localBox(card.locator('.install-summary'))
    const button = await localBox(show)
    if (portrait) {
      expect(button.y).toBeGreaterThanOrEqual(summary.y + summary.height)
      expect(button.width).toBeCloseTo(summary.width, 0)
    } else {
      expect(button.x).toBeGreaterThanOrEqual(summary.x + summary.width)
    }
    const orientation = portrait ? 'portrait' : 'landscape'
    await page.screenshot({ path: join(artifacts, `install-entry-${orientation}.png`) })
    await show.click()
    const dialog = page.getByRole('dialog', { name: 'Play in full screen' })
    await expect(dialog).toBeVisible()
    await expect(dialog.getByRole('listitem')).toHaveCount(4)
    await expect(dialog.locator('.install-note')).toHaveText('The new icon starts empty: you enter your name and the game’s address once more there.')
    await expect(dialog.getByRole('button', { name: 'Close' })).toBeFocused()
    await expect(dialog).toBeInViewport({ ratio: 1 })
    await expectTouchTargets(dialog)
    expect(await dialog.evaluate(element => element.scrollWidth <= element.clientWidth)).toBe(true)
    await page.screenshot({ path: join(artifacts, `install-steps-${orientation}.png`) })
    if (!portrait) {
      await page.setViewportSize({ width: viewport.width, height: 220 })
      expect(await dialog.evaluate(element => element.scrollHeight > element.clientHeight)).toBe(true)
      await dialog.evaluate(element => { element.scrollTop = element.scrollHeight })
      await expectInside(dialog.getByRole('button', { name: 'Close' }), dialog)
      await page.setViewportSize(viewport)
    }
    await page.keyboard.press('Escape')
    await expect(dialog).toBeHidden()
    await expect(settingsPanel(page)).toBeVisible()
    await expect(show).toBeFocused()
    await expect(card).toBeVisible()
    // The fixture has no entry page, so start the same menu gamepad handler here.
    await page.evaluate(async () => {
      const path = '/src/menu-gamepad.ts'
      const { menuGamepad } = await import(path)
      const entry = document.createElement('div')
      entry.hidden = true
      menuGamepad(entry)
    })
    const pad = (index: number) => page.evaluate(async index => {
      const buttons = Array.from({ length: 16 }, (_, i) => ({ pressed: i === index }))
      Object.defineProperty(navigator, 'getGamepads', { configurable: true,
        value: () => [{ mapping: 'standard', buttons }] })
      window.dispatchEvent(new Event('gamepadconnected'))
      await new Promise(requestAnimationFrame)
      buttons[index].pressed = false
      await new Promise(requestAnimationFrame)
    }, index)
    const expectPadFocus = async (button: Locator) => {
      await expect(button).toBeFocused()
      expect(await button.evaluate(element => {
        const style = getComputedStyle(element)
        return style.outlineColor !== style.backgroundColor
      })).toBe(true)
    }
    if (!portrait) {
      await page.setViewportSize({ width: viewport.width, height: 220 })
      await settled(page)
    }
    await show.click()
    const close = dialog.getByRole('button', { name: 'Close' })
    if (!portrait) {
      await settled(page)
      expect(await dialog.evaluate(element => element.scrollTop)).toBe(0)
      await expectInside(dialog.getByRole('listitem').first(), dialog)
      await page.screenshot({ path: join(artifacts, 'install-steps-low.png') })
      // A low window must let the pad read through the note and return to step one.
      await pad(13)
      await pad(13)
      expect(await dialog.evaluate(element => element.scrollTop + element.clientHeight >= element.scrollHeight - 1)).toBe(true)
      const note = dialog.locator('.install-note')
      await expectInside(note, dialog)
      expect((await note.boundingBox())!.y + (await note.boundingBox())!.height).toBeLessThanOrEqual((await close.boundingBox())!.y)
      await pad(12)
      await pad(12)
      expect(await dialog.evaluate(element => element.scrollTop)).toBe(0)
    } else {
      await pad(13)
    }
    await expectPadFocus(close)
    await pad(1)
    await expect(dialog).toBeHidden()
    await expect(settingsPanel(page)).toBeVisible()
    await expectPadFocus(show)
    if (!portrait) await page.setViewportSize(viewport)
    await pad(1)
    await expect(settingsPanel(page)).toHaveCount(0)
    await openSettings(page)
    await expect(card).toBeVisible()
    await expect(dialog).toBeHidden()
    // A panel closed by its owner while the modal is open must not keep it open.
    await show.click()
    await page.locator('.panel-resume').evaluate((button: HTMLButtonElement) => button.click())
    await expect(settingsPanel(page)).toHaveCount(0)
    await openSettings(page)
    await expect(dialog).toBeHidden()
    if (!portrait) {
      // When categories are on one page, its selected row may be in another group.
      await page.setViewportSize({ width: 1600, height: 1400 })
      await openSession(page, '&profile=short')
      await expect(page.getByRole('tab', { name: 'Settings' })).toBeVisible()
      await expect(card.locator('..')).toHaveAttribute('data-group', 'display')
      const selected = await page.locator('[data-selected]').getAttribute('data-setting-key')
      await show.click()
      expect(await page.locator('[data-selected]').getAttribute('data-setting-key')).toBe(selected)
      await page.setViewportSize(viewport)
      await expect(page.locator('[data-tab="display"]')).toHaveAttribute('aria-selected', 'true')
      await expect(dialog).toBeVisible()
      await page.keyboard.press('Escape')
      await expect(show).toBeFocused()
    }
  } finally {
    await context.close()
  }
})

test('safe area keeps both controls within the visible edges', async ({ page }) => {
  await page.goto(origin + '/fixture.html')
  const cdp = await page.context().newCDPSession(page)
  await cdp.send('Emulation.setSafeAreaInsetsOverride', { insets })
  const bar = page.locator('.play-controls')
  await expect(bar).toHaveCSS('right', '54px')
  await expect(bar).toHaveCSS('left', '26px')
  await expect(bar).toHaveCSS('top', '39px')
  await expect(bar).toHaveCSS('bottom', '32px')
  await bar.evaluate(el => el.setAttribute('data-anchor', 'bottom-right'))
  const { width, height } = page.viewportSize()!
  const gear = page.getByRole('button', { name: 'Settings', exact: true })
  expect(await gear.boundingBox()).toMatchObject({ x: width - 98, y: height - 76 })
})

test('touches follow the sideways picture and a turn releases a held finger', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-portrait', 'the portrait touch page draws sideways')
  await page.goto(`${origin}/fixture.html?session=live`)
  const canvas = page.locator('canvas.stream')
  await expect(canvas).toBeVisible()
  const actions = () => page.evaluate(() => (window as unknown as {
    fixtureSent: { action?: { kind: string; x: number; y: number; pressed?: boolean } }[]
  }).fixtureSent.flatMap(event => event.action ? [event.action] : []))
  const { width, height } = page.viewportSize()!
  const scale = Math.min(height / 1280, width / 720)
  const at = (x: number, y: number) => ({ x: width / 2 + (360 - y) * scale, y: height / 2 + (x - 640) * scale })
  for (const [x, y] of [[160, 180], [896, 480], [1120, 290]]) {
    const point = at(x, y)
    await page.touchscreen.tap(point.x, point.y)
    const edges = (await actions()).filter(action => action.kind === 'button').slice(-2)
    expect(edges.map(edge => edge.pressed)).toEqual([true, false])
    for (const edge of edges) {
      expect(Math.abs(edge.x - x)).toBeLessThan(2)
      expect(Math.abs(edge.y - y)).toBeLessThan(2)
    }
  }
  const cdp = await page.context().newCDPSession(page)
  const start = (await actions()).length
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [at(520, 300)] })
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [at(540, 310)] })
  await page.setViewportSize({ width: height, height: width })
  await settled(page)
  const turned = (await actions()).slice(start)
  expect(turned.filter(action => action.kind === 'button').map(action => action.pressed)).toEqual([true, false])
  expect(turned.at(-1)?.pressed).toBe(false)
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: 450, y: 200 }] })
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] })
  await settled(page)
  expect((await actions()).slice(start)).toEqual(turned)
})

// A finger moves in page coordinates, which are swapped by the turned settings.
async function touchDrag(page: Page, x: number, y: number, dx: number, dy: number) {
  const cdp = await page.context().newCDPSession(page)
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y }] })
  for (let step = 1; step <= 6; step++) {
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{
      x: x + dx * step / 6, y: y + dy * step / 6,
    }] })
  }
  await settled(page)
  return async (type: 'touchEnd' | 'touchCancel' = 'touchEnd', move?: { x: number; y: number }) => {
    if (move) await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [move] })
    await cdp.send('Input.dispatchTouchEvent', { type, touchPoints: [] })
    await cdp.detach()
  }
}

test('a touch drag changes a sideways slider along its track', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-portrait', 'the settings are turned on this touch page')
  await openSession(page)
  const slider = page.getByRole('slider', { name: 'Refresh rate' })
  await slider.scrollIntoViewIfNeeded()
  await expect(slider).toHaveValue('30')
  const range = (await slider.boundingBox())!
  // Its track runs down the page. Start on the thumb, a third of the way along.
  const lift = await touchDrag(page, range.x + range.width / 2, range.y + range.height * 0.35, 0, range.height * 0.6)
  const during = await slider.inputValue()
  await lift()
  expect(during).toBe('60')
  await expect(slider).toHaveValue('60')

  // The track can also be tapped away from the thumb.
  await page.touchscreen.tap(range.x + range.width / 2, range.y + range.height * 0.05)
  await expect(slider).toHaveValue('15')
  const towardsMax = () => touchDrag(page, range.x + range.width / 2, range.y + range.height * 0.05, 0, range.height * 0.9)
  const cancel = await towardsMax()
  await expect(slider).toHaveValue('60')
  await cancel('touchCancel')
  await expect(slider).toHaveValue('15')

  const endAfterTurn = await towardsMax()
  await expect(slider).toHaveValue('60')
  await page.setViewportSize({ width: 889, height: 400 })
  await settled(page)
  await expect(slider).toHaveValue('15')
  await endAfterTurn()
  await expect(slider).toHaveValue('15')

  // With the track upright again, Chromium handles the horizontal drag itself.
  await slider.scrollIntoViewIfNeeded()
  const upright = (await slider.boundingBox())!
  const nativeLift = await touchDrag(page, upright.x + upright.width * 0.05, upright.y + upright.height / 2, upright.width * 0.9, 0)
  await expect(slider).toHaveValue('60')
  await page.setViewportSize({ width: 400, height: 889 })
  await settled(page)
  await expect(slider).toHaveValue('15')
  await nativeLift('touchEnd', { x: 175, y: 460 })
  await expect(slider).toHaveValue('15')
})

test('touch scrolling works in sideways settings', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-portrait', 'the settings are turned on this touch page')
  await openSession(page)
  const scroll = () => list(page).evaluate(element => element.scrollTop)
  const box = (await list(page).boundingBox())!
  const before = await scroll()
  // Moving right on the page moves up the rows in the turned list.
  const lift = await touchDrag(page, box.x + box.width * 0.2, box.y + 30, box.width * 0.6, 0)
  await lift()
  await expect.poll(scroll).toBeGreaterThan(before + 40)
})

test('swiping across a sideways slider scrolls without changing its saved value', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-portrait', 'the settings are turned on this touch page')
  await openSession(page)
  const slider = page.getByRole('slider', { name: 'Refresh rate' })
  await slider.scrollIntoViewIfNeeded()
  const range = (await slider.boundingBox())!
  const scroll = () => list(page).evaluate(element => element.scrollTop)
  const before = await scroll()
  await expect(slider).toHaveValue('30')
  const lift = await touchDrag(page, range.x + range.width / 2, range.y + range.height * 0.8, 80, 0)
  await lift()
  await expect.poll(scroll).toBeGreaterThan(before + 40)
  await expect(slider).toHaveValue('30')
})

test('a turned slider commits once on touch release', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-portrait', 'the settings are turned on this touch page')
  await openSession(page, '=live')
  const slider = page.getByRole('slider', { name: 'Frame limit' })
  await slider.focus()
  await expect(slider).toHaveValue('60')
  const sent = () => page.evaluate(() => (window as unknown as {
    fixtureSent: { type: string; values?: { refreshRate?: number } }[]
  }).fixtureSent.filter(event => event.type === 'settings' && event.values?.refreshRate !== undefined)
    .map(event => event.values!.refreshRate))
  const before = await sent()
  const range = (await slider.boundingBox())!
  const lift = await touchDrag(page, range.x + range.width / 2, range.y + range.height * 0.95, 0, -range.height * 0.9)
  await expect(slider).toHaveValue('4')
  await page.keyboard.press('ArrowRight')
  expect(await sent()).toEqual(before)
  await lift()
  await expect.poll(sent).toEqual([...before, 4])
  await settled(page)
  expect(await sent()).toEqual([...before, 4])
  await expect(slider).toHaveValue('4')
})

test('a pen on a sideways slider commits on lift and abandons on a turn', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-portrait', 'the settings are turned on this touch page')
  await openSession(page)
  const slider = page.getByRole('slider', { name: 'Refresh rate' })
  await slider.scrollIntoViewIfNeeded()
  const range = (await slider.boundingBox())!
  const cdp = await page.context().newCDPSession(page)
  const pen = (type: 'mousePressed' | 'mouseMoved' | 'mouseReleased', at: number) => cdp.send('Input.dispatchMouseEvent', {
    type, pointerType: 'pen', x: range.x + range.width / 2, y: range.y + range.height * at,
    button: type === 'mouseMoved' ? 'none' : 'left', buttons: type === 'mouseReleased' ? 0 : 1, clickCount: 1,
  })
  await pen('mousePressed', 0.35)
  await pen('mouseMoved', 0.95)
  await expect(slider).toHaveValue('60')
  await pen('mouseReleased', 0.95)
  await expect(slider).toHaveValue('60')
  await pen('mousePressed', 0.95)
  await pen('mouseMoved', 0.05)
  await expect(slider).toHaveValue('15')
  await page.setViewportSize({ width: 889, height: 400 })
  await settled(page)
  await expect(slider).toHaveValue('60')
  await pen('mouseReleased', 0.05)
  await expect(slider).toHaveValue('60')
  await cdp.detach()
})

// The session-backed fixture runs the real stream view and profile: taps reach
// its stub control connection as game positions.
async function pictureUnderSettings(page: Page, safeTop: number) {
  await page.addInitScript(() => {
    const counted = window as unknown as { resizes: number }
    counted.resizes = 0
    window.addEventListener('resize', () => counted.resizes++)
  })
  await page.goto(`${origin}/fixture.html?session`)
  if (safeTop) {
    const cdp = await page.context().newCDPSession(page)
    await cdp.send('Emulation.setSafeAreaInsetsOverride', { insets: { top: safeTop } })
  }
  const canvas = page.locator('canvas.stream')
  await expect(canvas).toBeVisible()
  const gear = page.getByRole('button', { name: 'Settings', exact: true })
  await expect(gear).toBeVisible()
  const size = () => canvas.evaluate((element: HTMLCanvasElement) =>
    [element.width, element.height, element.clientWidth, element.clientHeight])
  const presses = () => page.evaluate(() => (window as unknown as {
    fixtureSent: { type: string; action?: { kind: string; x: number; y: number; pressed: boolean } }[]
  }).fixtureSent.filter(event => event.action?.kind === 'button').map(event => event.action!))
  const resizes = () => page.evaluate(() => (window as unknown as { resizes: number }).resizes)

  const { width, height } = page.viewportSize()!
  const at = { x: width / 2 + 20, y: height / 2 + 10 }
  await page.mouse.click(at.x, at.y)
  const first = await presses()
  expect(first.map(press => press.pressed)).toEqual([true, false])
  const sized = await size()
  const placed = await canvas.boundingBox()
  const resized = await resizes()

  await gear.click()
  const panel = page.getByRole('dialog', { name: 'Settings' })
  await expect(panel).toBeVisible()
  const sheet = (await panel.boundingBox())!
  const moved = (await canvas.boundingBox())!
  expect(await size()).toEqual(sized)
  if (sized[3] > sized[2]) {
    const picture = Math.min(moved.height, moved.width * 720 / 1280)
    const top = moved.y + (moved.height - picture) / 2
    // Under the safe area when taller than the band above the sheet, centred in it otherwise.
    expect(top).toBeCloseTo(safeTop + Math.max(0, (sheet.y - safeTop - picture) / 2), 0)
  } else {
    expect(moved).toEqual(placed)
  }
  // The open panel holds input back.
  await page.mouse.click(20, safeTop + 90)
  expect(await presses()).toEqual(first)

  await page.getByRole('button', { name: 'Resume' }).click()
  await expect(panel).toHaveCount(0)
  expect(await canvas.boundingBox()).toEqual(placed)
  expect(await size()).toEqual(sized)
  expect(await resizes()).toBe(resized)
  await page.mouse.click(at.x, at.y)
  expect(await presses()).toEqual([...first, ...first])
}

test('the picture clears the sheet and a tap maps as before once it is closed', async ({ page }) => {
  await pictureUnderSettings(page, 0)
})

test('the picture stays under the top safe area while the sheet is open', async ({ page }, info) => {
  if (info.project.name === 'desktop') await page.setViewportSize({ width: 400, height: 889 })
  await pictureUnderSettings(page, 31)
})

test('a short picture is centred in the band above the sheet', async ({ page }, info) => {
  test.skip(info.project.name !== 'desktop', 'a narrow mouse window keeps the upright sheet')
  await page.setViewportSize({ width: 400, height: 1200 })
  await pictureUnderSettings(page, 31)
})

test('reconnecting keeps the drawn picture under the controls', async ({ page }, info) => {
  await safeArea(page)
  await page.goto(`${origin}/fixture.html?session=live&reconnect`)
  const status = page.getByRole('status')
  await expect(status).toHaveText('Reconnecting…')
  // The last picture can have its own text directly behind the message.
  expect(await status.evaluate(node => getComputedStyle(node).backgroundColor)).toMatch(/^rgb\(/)
  await expect(page.locator('[inert] canvas.stream')).toBeVisible()
  const leave = page.getByRole('button', { name: 'Leave', exact: true })
  await expect(leave).toBeInViewport({ ratio: 1 })
  await expect(page.getByRole('button', { name: 'Settings', exact: true })).toBeVisible()
  await capture(page, info, 'join-reconnecting')
  const gear = page.getByRole('button', { name: 'Settings', exact: true })
  await gear.click()
  await expect(settingsPanel(page)).toHaveId('settings-panel')
  expect(await tabNames(page)).toEqual(['Performance', 'Display', 'Controls', 'Sound'])
  await page.keyboard.press('Escape')
  await expect(gear).toBeFocused()
  await leave.click()
  await expect(page.locator('canvas.stream')).toHaveCount(0)
})

test('the whole session turns inside the safe areas on an upright phone and tablet', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-portrait', 'the two upright touch sizes are set here')
  await safeArea(page)
  for (const [width, height, device] of [[400, 889, 'phone'], [820, 1180, 'tablet']] as const) {
    await page.setViewportSize({ width, height })
    const safe = async (element: Locator) => {
      await expect(element).toBeVisible()
      const box = (await element.boundingBox())!
      expect(box.x).toBeGreaterThanOrEqual(insets.left - 1)
      expect(box.y).toBeGreaterThanOrEqual(insets.top - 1)
      expect(box.x + box.width).toBeLessThanOrEqual(width - insets.right + 1)
      expect(box.y + box.height).toBeLessThanOrEqual(height - insets.bottom + 1)
    }
    await page.goto(`${origin}/fixture.html?session`)
    const shell = page.locator('.shell')
    await expect(shell).toHaveClass(/sideways/)
    expect(await shell.boundingBox()).toEqual({ x: 0, y: 0, width, height })
    expect(await shell.evaluate(element => [element.clientWidth, element.clientHeight])).toEqual([height, width])
    await expect(page.locator('canvas.stream')).toBeVisible()
    const gear = page.getByRole('button', { name: 'Settings', exact: true })
    await safe(gear)
    await safe(page.getByRole('button', { name: 'Enter fullscreen' }))
    await capture(page, info, `sideways-game-${device}`)

    await openSettings(page)
    await expect(settingsPanel(page)).toHaveClass(/wide/)
    await safe(page.locator('.panel-tabs'))
    await safe(list(page))
    await safe(page.locator('.panel-resume'))
    await capture(page, info, `sideways-settings-${device}`)
    await page.getByRole('tab', { name: 'Display' }).click()
    const stats = page.getByRole('switch', { name: 'Show stats pill' })
    if (!await stats.isChecked()) await stats.click()
    await page.getByRole('button', { name: 'Resume' }).click()
    const pill = page.getByRole('button', { name: /Connection health,/ })
    await safe(pill)
    await pill.click()
    const health = page.getByRole('dialog', { name: 'Connection health' })
    await safe(health)
    await capture(page, info, `sideways-health-${device}`)
    await health.getByRole('button', { name: 'Close health card' }).click()
    await openSettings(page)
    await page.getByRole('tab', { name: 'Performance' }).click()
    await page.getByRole('switch', { name: 'Freeze background on host' }).click()
    const dialog = page.getByRole('alertdialog')
    await safe(dialog)
    expect(await dialog.evaluate(element => getComputedStyle(element).transform)).toMatch(/^matrix\(0, 1, -1, 0,/)
    await capture(page, info, `sideways-dialog-${device}`)

    await page.goto(`${origin}/fixture.html?session=live&reconnect`)
    await expect(page.locator('.reconnect')).toHaveClass(/sideways/)
    await expect(page.getByRole('status')).toHaveText('Reconnecting…')
    await safe(page.getByRole('status'))
    await safe(page.getByRole('button', { name: 'Leave', exact: true }))
    await safe(gear)
    await capture(page, info, `sideways-reconnect-${device}`)
    await openSettings(page)
    await expect(settingsPanel(page)).toHaveClass(/wide/)
    await safe(list(page))
    await capture(page, info, `sideways-reconnect-settings-${device}`)
    await page.setViewportSize({ width: height, height: width })
    await expect(page.locator('.reconnect')).not.toHaveClass(/sideways/)
    await expect(page.locator('.reconnect-settings')).not.toHaveClass(/sideways/)
    await expect(settingsPanel(page)).toBeVisible()
  }
})

test('Controls settings reopen at the last row and scroll', async ({ page }) => {
  await openSession(page)
  await page.addStyleTag({ content: '.settings-scroll { max-height: 140px }' })
  const controls = page.getByRole('tab', { name: 'Controls' })
  await controls.click()
  const row = settingsPanel(page).getByLabel('Local prediction')
  await row.focus()
  const before = await list(page).evaluate(element => {
    return element.scrollTop
  })
  expect(before).toBeGreaterThan(0)
  await page.getByRole('button', { name: 'Resume' }).click()
  await openSettings(page)
  await expect(controls).toHaveAttribute('aria-selected', 'true')
  await expect(row).toBeFocused()
  expect(await list(page).evaluate(element => element.scrollTop)).toBe(before)
})

test('the picture follows rotation after the name keyboard closes', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone-portrait', 'the upright touch page draws sideways')
  for (const intermediate of [false, true]) {
    await page.setViewportSize({ width: 400, height: 889 })
    await openSession(page, '=live')
    await page.getByRole('tab', { name: 'Controls' }).click()
    await page.getByLabel('Player name').focus()
    await page.setViewportSize({ width: 400, height: 325 })
    await settled(page)
    const viewport = await page.evaluate(() => [innerWidth, innerHeight, document.documentElement.scrollWidth])
    if (intermediate) {
      await page.setViewportSize({ width: 889, height: 150 })
      await settled(page)
    }
    await page.setViewportSize({ width: 889, height: 400 })
    await page.getByRole('button', { name: 'Resume' }).click()
    await expect(page.locator('.shell')).not.toHaveClass(/sideways/)
    expect(await page.locator('canvas.stream').evaluate(canvas => [canvas.clientWidth, canvas.clientHeight])).toEqual([889, 400])
    expect(viewport).toEqual([400, 325, 400])
  }
})
