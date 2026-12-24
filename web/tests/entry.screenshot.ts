import { expect, test, type Page } from '@playwright/test'
import { preview, type PreviewServer } from 'vite'
import { fileURLToPath } from 'node:url'
import { receiverVersion } from '../receiver-version'

let server: PreviewServer
let origin: string

test.beforeAll(async () => {
  server = await preview({
    root: fileURLToPath(new URL('../', import.meta.url)),
    preview: { host: '127.0.0.1', port: 0, strictPort: true },
  })
  const address = server.httpServer?.address()
  if (!address || typeof address === 'string') throw new Error('No local client origin')
  origin = 'http://127.0.0.1:' + address.port
})
test.afterAll(async () => { await server?.close() })

test('dedicated entry requests the offer without loading the host application', async ({ page }, info) => {
  const requests: string[] = []
  await page.route('https://host.example/**', async route => {
    requests.push(route.request().url())
    await route.fulfill({ headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
    } })
  })
  await page.goto(origin)
  const version = receiverVersion(fileURLToPath(new URL('../public/receiver', import.meta.url)))
  const files = await page.evaluate(async version => {
    const names = ['build.json', 'rs_gsw_wasm_client.js', 'rs_gsw_wasm_bg.wasm', 'basis-worker.js', 'basis_transcoder.wasm']
    return Promise.all(names.map(async name => {
      const response = await fetch('/receiver/' + version + '/' + name)
      return response.ok && !response.headers.get('Content-Type')?.includes('html') && (await response.arrayBuffer()).byteLength > 0
    }))
  }, version)
  expect(files).toEqual([true, true, true, true, true])
  await page.getByLabel('Host address').fill('https://host.example')
  await page.getByRole('button', { name: 'Check host' }).click()
  await expect(page.getByRole('status')).toHaveText('Live view')
  expect(requests).toEqual(['https://host.example/client/session/offer.json?minor=1'])
  await page.screenshot({ path: fileURLToPath(new URL('../../artifacts/web/entry-' + info.project.name + '.png', import.meta.url)) })
})

test('submits bare local addresses with and without a port', async ({ page }, info) => {
  const requests: string[] = []
  await page.route('http://192.168.1.5:*/**', async route => {
    requests.push(route.request().url())
    await route.fulfill({ headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [
        { layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] },
        { layer: 'B', features: [{ id: 'controls', label: 'Controls' }], fallback: 'Live view only',
          requires: ['profile', 'movement'], schema: 1, bytes: 1, sha256: '0'.repeat(64) },
      ],
    } })
  })
  await page.goto(origin)
  const join = page.getByRole('button', { name: 'Join', exact: true })
  const warning = page.getByText('Unencrypted local connection')
  for (const address of ['192.168.1.5', '192.168.1.5:13338']) {
    await page.getByLabel('Host address').fill(address)
    await expect(warning).toBeHidden()
    await page.getByRole('button', { name: 'Check host' }).click()
    await expect(join).toBeVisible()
    await expect(warning).toBeVisible()
  }
  expect(requests).toEqual([13337, 13338].map(port => 'http://192.168.1.5:' + port + '/client/session/offer.json?minor=1'))
  const capture = (suffix: string) => page.screenshot({
    path: fileURLToPath(new URL('../../artifacts/web/entry-http-' + info.project.name + suffix + '.png', import.meta.url)),
  })
  const entry = page.locator('.entry')
  await entry.evaluate(element => { element.scrollTop = 0 })
  await expect(warning).toBeInViewport({ ratio: 1 })
  await expect(join).toBeInViewport({ ratio: 1 })
  await capture('')
  if (await entry.evaluate(element => element.scrollHeight > element.clientHeight)) {
    await entry.evaluate(element => { element.scrollTop = element.scrollHeight })
    await capture('-scrolled')
  }
})

test('keeps the unencrypted warning beside Join at every scroll position', async ({ page }) => {
  await page.route('http://192.168.1.5:13337/**', route => route.fulfill({
    headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
    },
  }))
  await page.addInitScript(() => localStorage.setItem('couch-client.saved-hosts', JSON.stringify(
    Array.from({ length: 20 }, (_, i) => ({ origin: 'https://host' + i + '.example', lastUse: i })))))
  await page.goto(origin)
  await page.getByLabel('Host address').fill('192.168.1.5')
  await page.getByLabel('Player name').fill('Alex')
  const check = page.getByRole('button', { name: 'Check host' })
  // A tall screen scrolls as one page. A wide one scrolls the form's own side, which takes little height.
  const wide = page.viewportSize()!.width > page.viewportSize()!.height
  if (wide) await page.setViewportSize({ width: page.viewportSize()!.width, height: 200 })
  const scroller = page.locator(wide ? '.hosts-form' : '.entry')
  if (wide) await scroller.evaluate(element => { element.scrollTop = element.scrollHeight })
  else {
    await check.evaluate(button => {
      button.closest('.entry')!.scrollTop += button.getBoundingClientRect().top - 4
    })
    expect((await check.boundingBox())!.y).toBeCloseTo(4, 0)
  }
  // A DOM click avoids Playwright moving the button into view first.
  await check.evaluate(button => (button as HTMLButtonElement).click())
  const join = page.getByRole('button', { name: 'Join', exact: true })
  const warning = page.getByText('Unencrypted local connection')
  await expect(join).toBeInViewport({ ratio: 1 })
  await expect(warning).toBeInViewport({ ratio: 1 })
  expect(await scroller.evaluate(element => element.scrollHeight > element.clientHeight)).toBe(true)
  for (const part of [0, 0.25, 0.5, 0.75, 1]) {
    await scroller.evaluate((element, part) => {
      element.scrollTop = part * (element.scrollHeight - element.clientHeight)
    }, part)
    await expect(join).toBeInViewport({ ratio: 1 })
    await expect(warning).toBeInViewport({ ratio: 1 })
  }
})

test('keeps keyboard focus clear of the pinned Join block', async ({ page }) => {
  await page.route('http://192.168.1.5:13337/**', route => route.fulfill({
    headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
    },
  }))
  await page.addInitScript(() => localStorage.setItem('couch-client.saved-hosts', JSON.stringify(
    Array.from({ length: 20 }, (_, i) => ({ origin: 'https://host' + i + '.example', lastUse: i })))))
  await page.goto(origin)
  await page.getByLabel('Host address').fill('192.168.1.5')
  await page.getByLabel('Host address').press('Enter')
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
  // Names the focused control when it is off the screen or under the pinned block.
  const covered = () => page.evaluate(() => {
    const target = document.activeElement!
    if (!target.closest('#hosts') || target.closest('#action')) return null
    const box = target.getBoundingClientRect()
    const cover = document.querySelector('#action')!.getBoundingClientRect()
    const hidden = box.top < 0 || box.bottom > innerHeight ||
      (box.bottom > cover.top && box.top < cover.bottom && box.right > cover.left && box.left < cover.right)
    return hidden ? target.outerHTML : null
  })
  const found: string[] = []
  await page.getByLabel('Host address').focus()
  for (const key of ['Tab', 'Shift+Tab']) {
    for (let press = 0; press < 44; press++) {
      await page.keyboard.press(key)
      const name = await covered()
      if (name) found.push(key + ' ' + name)
    }
  }
  expect(found).toEqual([])
})

// The Hosts page at its limits: 0, 3 and 20 saved hosts, 200% text, inside the safe areas.
const insets = { top: 31, right: 46, bottom: 24, left: 18 }
const localHost = 'http://192.168.1.5:13337'
const longHost = 'https://' + 'a'.repeat(60) + '.' + 'b'.repeat(60) + '.example'
// A feature label holds 256 characters at most.
const longStatus = 'n'.repeat(100) + ' and a long list of features that the host offers'.repeat(3)
const largeText = ':root { font-size: 32px }'

interface Setup { saved: number, large?: boolean, status?: string, long?: boolean }

/** Two frames: a size change has been laid out and observed. */
const settled = (page: Page) => page.evaluate(() => new Promise<void>(done =>
  requestAnimationFrame(() => requestAnimationFrame(() => done()))))

/** The form scrolls on its own beside the saved hosts, and with the whole page above them. */
const scrolls = (page: Page) => page.locator('.hosts-form').evaluate(element =>
  getComputedStyle(element).display === 'contents' ? '.entry' : '.hosts-form')

async function openHosts(page: Page, { saved, large = false, status = 'Live view', long = true }: Setup) {
  const cdp = await page.context().newCDPSession(page)
  await cdp.send('Emulation.setSafeAreaInsetsOverride', { insets })
  await page.route(localHost + '/**', route => route.fulfill({
    headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [
        { layer: 'C', features: [{ id: 'stream', label: status }], fallback: 'Required', requires: ['stream'] },
        { layer: 'B', features: [{ id: 'controls', label: 'Controls' }], fallback: 'Live view only',
          requires: ['profile', 'movement'], schema: 1, bytes: 1, sha256: '0'.repeat(64) },
      ],
    },
  }))
  const hosts = [localHost, ...long ? [longHost] : [],
    ...Array.from({ length: 19 }, (_, i) => 'https://host' + i + '.example')]
    .slice(0, saved).map((host, i) => ({ origin: host, lastUse: 100 - i }))
  await page.addInitScript(hosts => {
    const key = 'couch-client.saved-hosts'
    if (hosts.length) localStorage.setItem(key, JSON.stringify(hosts))
    // With none saved, the checked host must not become one.
    else Storage.prototype.setItem = () => { throw new Error('no storage') }
  }, hosts)
  await page.goto(origin)
  if (large) await page.addStyleTag({ content: largeText })
  await settled(page)
}

/** Checks the local host by keyboard, which shows Join, its warning and a layer choice. */
async function checkHost(page: Page) {
  await page.getByLabel('Player name').fill('Alex')
  await page.getByLabel('Host address').fill('192.168.1.5')
  await page.getByLabel('Host address').press('Enter')
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
  // The offline update needs a second release, so it is shown by hand.
  await page.evaluate(() => {
    document.querySelector<HTMLElement>('#update')!.hidden = false
    const message = document.querySelector<HTMLElement>('#update-message')!
    message.hidden = false
    message.textContent = 'Close the other Couch Client windows and try again.'
  })
  await settled(page)
}

const scrollToTop = (page: Page) => page.evaluate(() => {
  (document.activeElement as HTMLElement).blur()
  for (const box of document.querySelectorAll('.entry, .hosts-form, .hosts-saved')) box.scrollTop = 0
})

/** Small targets, cut text, sideways scrolling and overlapping parts, with the page at its top. */
async function hostsFaults(page: Page) {
  // What is scrolled out of a column still has a box, which may lie behind the heading.
  await scrollToTop(page)
  return page.evaluate(insets => {
    const form = document.querySelector<HTMLElement>('#hosts')!
    const action = form.querySelector<HTMLElement>('#action')!
    const faults: string[] = []
    const shown = (element: Element) => element.checkVisibility({ visibilityProperty: true })
    const name = (element: Element) => `${element.tagName.toLowerCase()} "` +
      `${(element.getAttribute('aria-label') ?? element.textContent ?? '').trim().slice(0, 40)}"`
    for (const target of form.querySelectorAll('input:not([type="checkbox"]), button, .extra-controls')) {
      const box = target.getBoundingClientRect()
      if (shown(target) && (box.width < 43.9 || box.height < 43.9))
        faults.push(`small target: ${name(target)} ${box.width}x${box.height}`)
    }
    for (const row of form.querySelectorAll('#saved-hosts li'))
      if (row.getBoundingClientRect().height < 51.9) faults.push(`low row: ${name(row)}`)

    const walker = document.createTreeWalker(form, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const element = node.parentElement!
      if (!node.textContent!.trim() || !shown(element)) continue
      const range = document.createRange()
      range.selectNodeContents(node)
      const button = element.closest('button')?.getBoundingClientRect()
      for (const rect of range.getClientRects()) {
        if (rect.left < insets.left - 1 || rect.right > innerWidth - insets.right + 1)
          faults.push(`text past a safe side: ${name(element)}`)
        if (button && (rect.left < button.left - 1 || rect.right > button.right + 1 ||
            rect.top < button.top - 1 || rect.bottom > button.bottom + 1))
          faults.push(`text outside its button: ${name(element)}`)
      }
    }
    for (const box of document.querySelectorAll('.entry, .hosts-form, .hosts-saved, #saved-hosts ul'))
      if (getComputedStyle(box).display !== 'contents' && box.scrollWidth > box.clientWidth + 1)
        faults.push(`scrolls sideways: ${box.className} by ${box.scrollWidth - box.clientWidth}`)

    // The pinned block covers what scrolls under it on purpose, so the layout is compared unpinned.
    action.style.position = 'static'
    const parts = [...form.querySelectorAll('h1, legend, label, input, button, strong, output, p, li')].filter(shown)
    parts.forEach((first, index) => {
      for (const second of parts.slice(index + 1)) {
        if (first.contains(second) || second.contains(first)) continue
        const a = first.getBoundingClientRect(), b = second.getBoundingClientRect()
        if (Math.min(a.right, b.right) - Math.max(a.left, b.left) > 1.5 &&
            Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > 1.5)
          faults.push(`overlap: ${name(first)} and ${name(second)}`)
      }
    })
    action.style.position = ''
    return faults
  }, insets)
}

/** What is wrong with the focused control: no ring, off the safe screen, or covered or cut off. */
function focusFaults(page: Page) {
  return page.evaluate(insets => {
    const target = document.activeElement as HTMLElement
    if (!target.closest('#hosts')) return [`focus left the page: ${target.tagName}`]
    const what = `${target.tagName} "${(target.getAttribute('aria-label') ?? target.textContent ?? '').slice(0, 40)}" ${target.id}`
    const marked = target.closest<HTMLElement>('.extra-controls') ?? target
    const style = getComputedStyle(marked)
    const faults: string[] = []
    if (style.outlineStyle === 'none' || parseFloat(style.outlineWidth) < 2) faults.push(`no focus ring: ${what}`)
    let { top, bottom, left, right } = marked.getBoundingClientRect()
    // A row taller than its scrolling box shows from its top.
    for (let scroller = marked.parentElement; scroller; scroller = scroller.parentElement) {
      const view = scroller.getBoundingClientRect()
      if (getComputedStyle(scroller).overflowY === 'auto' && bottom - top > view.height)
        bottom = Math.min(bottom, view.bottom, innerHeight - insets.bottom)
    }
    const box = { top, bottom, left, right }
    if (box.top < insets.top - 1 || box.bottom > innerHeight - insets.bottom + 1 ||
        box.left < insets.left - 1 || box.right > innerWidth - insets.right + 1)
      faults.push(`outside the safe screen: ${what} ${Math.round(box.top)}..${Math.round(box.bottom)} of ${innerHeight}`)
    for (const x of [box.left + 6, box.right - 6])
      for (const y of [box.top + 6, box.bottom - 6])
        if (!marked.contains(document.elementFromPoint(x, y))) {
          faults.push(`covered or cut off: ${what} at ${Math.round(x)},${Math.round(y)}`)
          return faults
        }
    return faults
  }, insets)
}

/** Tab reaches every control in order, both ways, each in view with its ring. */
async function expectKeyboardReach(page: Page, faultsOf = focusFaults) {
  const controls = page.locator('#hosts :is(input, button):visible')
  const count = await controls.count()
  const faults: string[] = []
  await controls.first().focus()
  const visit = async (index: number) => {
    await expect(controls.nth(index)).toBeFocused()
    faults.push(...await faultsOf(page))
  }
  await visit(0)
  for (let index = 1; index < count; index++) {
    await page.keyboard.press('Tab')
    await visit(index)
  }
  for (let index = count - 2; index >= 0; index--) {
    await page.keyboard.press('Shift+Tab')
    await visit(index)
  }
  expect(faults).toEqual([])
}

/** Join and its warning stay whole and uncovered wherever the page is scrolled. */
async function expectWarningBesideJoin(page: Page) {
  const scroller = page.locator(await scrolls(page))
  for (const part of [0, 0.25, 0.5, 0.75, 1]) {
    await scroller.evaluate((element, part) => {
      element.scrollTop = part * (element.scrollHeight - element.clientHeight)
    }, part)
    const faults = await page.evaluate(insets => [...document.querySelectorAll('#action > *')].filter(element => {
      const box = element.getBoundingClientRect()
      return box.top < insets.top - 1 || box.bottom > innerHeight - insets.bottom + 1 ||
        !element.contains(document.elementFromPoint(box.left + box.width / 2, box.top + 6)) ||
        !element.contains(document.elementFromPoint(box.left + box.width / 2, box.bottom - 6))
    }).map(element => element.textContent), insets)
    expect(faults, 'scrolled to ' + part).toEqual([])
  }
  await scroller.evaluate(element => { element.scrollTop = 0 })
}

for (const saved of [0, 3, 20]) {
  for (const large of [false, true]) {
    const text = large ? 200 : 100
    test(`${saved} saved hosts at ${text}% text stay whole and reachable inside the safe areas`, async ({ page }, info) => {
      await openHosts(page, { saved, large })
      await expect(page.locator('#saved-hosts li')).toHaveCount(saved)
      expect(await hostsFaults(page)).toEqual([])
      await expectKeyboardReach(page)
      await checkHost(page)
      expect(await hostsFaults(page)).toEqual([])
      await expectKeyboardReach(page)
      await expectWarningBesideJoin(page)
      await scrollToTop(page)
      await page.screenshot({ path: fileURLToPath(new URL(
        `../../artifacts/web/hosts-${saved}${large ? '-text-200' : ''}-${info.project.name}.png`, import.meta.url)) })
    })
  }
}

test('a long address and a long status text wrap inside the page', async ({ page }, info) => {
  await openHosts(page, { saved: 3, large: true, status: longStatus })
  await checkHost(page)
  await page.getByLabel('Host address').evaluate((input, value) => { (input as HTMLInputElement).value = value }, longHost)
  await expect(page.getByRole('status')).toContainText(longStatus)
  expect(await hostsFaults(page)).toEqual([])
  await expectKeyboardReach(page)
  await expectWarningBesideJoin(page)
  await page.getByRole('status').scrollIntoViewIfNeeded()
  await page.screenshot({ path: fileURLToPath(new URL(
    `../../artifacts/web/hosts-long-${info.project.name}.png`, import.meta.url)) })
})

// Choosing a saved host takes the offer off the page above the list, with no scroll or new focus.
test('choosing a saved address by keyboard keeps it in view as the offer goes', async ({ page }) => {
  await openHosts(page, { saved: 20, large: true, status: longStatus })
  const first = page.locator('.host-choose').first()
  for (const size of [page.viewportSize()!, { width: 568, height: 320 }]) {
    await page.setViewportSize(size)
    await checkHost(page)
    // With no update offered, less of the page follows the list to hold the row in place.
    await page.evaluate(() => {
      document.querySelector<HTMLElement>('#update')!.hidden = true
      document.querySelector<HTMLElement>('#update-message')!.hidden = true
    })
    await page.getByLabel('Host address').focus()
    for (let press = 0; press < 6 && !await first.evaluate(row => row === document.activeElement); press++)
      await page.keyboard.press('Tab')
    await expect(first).toBeFocused()
    await page.keyboard.press('Enter')
    await expect(page.getByRole('button', { name: 'Check host' })).toBeVisible()
    await settled(page)
    await expect(first).toBeFocused()
    expect(await focusFaults(page), `${size.width}x${size.height}`).toEqual([])
  }
})

// A short screen with large text has little more height than the pinned block. A row that wraps to
// more lines than what is left cannot show whole, so no saved address is a long one.
for (const size of [{ width: 889, height: 200 }, { width: 568, height: 320 }]) {
  test(`${size.width}x${size.height} at 200% text keeps the warning, Join and the focused control apart`, async ({ page }, info) => {
    await page.setViewportSize(size)
    await openHosts(page, { saved: 20, large: true, long: false })
    await checkHost(page)
    expect(await hostsFaults(page)).toEqual([])
    await expectWarningBesideJoin(page)
    await expectKeyboardReach(page)
    await scrollToTop(page)
    await page.locator('.extra-controls input').focus()
    await settled(page)
    expect(await focusFaults(page)).toEqual([])
    await page.screenshot({ path: fileURLToPath(new URL(
      `../../artifacts/web/hosts-short-${size.width}x${size.height}-${info.project.name}.png`, import.meta.url)) })
  })
}

/**
 * As focusFaults, for a screen where a wrapped line can be taller than what the pinned block leaves.
 * Such a line cannot show whole, so the control itself must: its box, or the middle of its row.
 */
async function narrowFocusFaults(page: Page) {
  const tall = await page.evaluate(insets => {
    const target = document.activeElement as HTMLElement
    if (target.matches('input:not([type="checkbox"]), .host-forget') || target.closest('#action')) return false
    const marked = target.closest<HTMLElement>('.extra-controls') ?? target
    const room = innerHeight - insets.top - insets.bottom - document.querySelector('#action')!.getBoundingClientRect().height
    return marked.getBoundingClientRect().height > room
  }, insets)
  if (!tall) return focusFaults(page)
  return page.evaluate(insets => {
    const target = document.activeElement as HTMLElement
    const box = target.getBoundingClientRect()
    const x = box.left + box.width / 2, y = box.top + box.height / 2
    const seen = y > insets.top && y < innerHeight - insets.bottom && target.contains(document.elementFromPoint(x, y))
    return seen ? [] : [`covered or off the screen: ${target.outerHTML.slice(0, 80)} at ${Math.round(x)},${Math.round(y)}`]
  }, insets)
}

test('375x200 at 200% text leaves each focused control in sight beside Join and its warning', async ({ page }, info) => {
  await page.setViewportSize({ width: 375, height: 200 })
  await openHosts(page, { saved: 3, large: true, long: false })
  await checkHost(page)
  await expectWarningBesideJoin(page)
  // The address field keeps focus from the check, and focusing it again would not bring it into view.
  await scrollToTop(page)
  await expectKeyboardReach(page, narrowFocusFaults)
  await scrollToTop(page)
  await page.locator('.extra-controls input').focus()
  await settled(page)
  expect(await narrowFocusFaults(page)).toEqual([])
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeInViewport({ ratio: 1 })
  await expect(page.getByText('Unencrypted local connection')).toBeInViewport({ ratio: 1 })
  await page.screenshot({ path: fileURLToPath(new URL(
    `../../artifacts/web/hosts-short-375x200-${info.project.name}.png`, import.meta.url)) })
  // Narrower, the checkbox's line is more than twice what is left, so showing part of it can miss the box.
  await page.setViewportSize({ width: 320, height: 200 })
  await scrollToTop(page)
  await page.locator('#player').focus()
  await page.keyboard.press('Tab')
  await expect(page.locator('.extra-controls input')).toBeFocused()
  expect(await narrowFocusFaults(page)).toEqual([])
})

// An offer adds controls above Join and pins it, with no scroll, resize or new focus to follow it.
for (const [scheme, from] of [['http', 'Player name'], ['https', 'Check host']] as const) {
  test(`an offer over ${scheme} keeps the focused ${from} control clear`, async ({ page }) => {
    await openHosts(page, { saved: 3, large: true })
    if (scheme === 'https') await page.route('https://host.example/**', route => route.fulfill({
      headers: { 'Access-Control-Allow-Origin': origin }, json: {
        gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
        layers: [
          { layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] },
          { layer: 'B', features: [{ id: 'controls', label: 'Controls' }], fallback: 'Live view only',
            requires: ['profile', 'movement'], schema: 1, bytes: 1, sha256: '0'.repeat(64) },
        ],
      },
    }))
    await page.getByLabel('Host address').fill(scheme === 'http' ? '192.168.1.5' : 'https://host.example')
    await page.getByLabel('Player name').fill('Alex')
    if (from === 'Check host') await page.keyboard.press('Tab')
    const focused = from === 'Player name' ? page.locator('#player') : page.locator('#action button')
    await expect(focused).toBeFocused()
    await page.keyboard.press('Enter')
    await expect(page.locator('.extra-controls')).toBeVisible()
    await settled(page)
    await expect(focused).toBeFocused()
    expect(await focusFaults(page)).toEqual([])
  })
}

test('toggling the layer checkbox by keyboard leaves focus on it once the host is checked again', async ({ page }) => {
  await openHosts(page, { saved: 20, large: true })
  await checkHost(page)
  const box = page.locator('.extra-controls input')
  await box.focus()
  for (const checked of [false, true]) {
    await page.keyboard.press('Space')
    await expect(box).toBeChecked({ checked })
    await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
    await settled(page)
    await expect(box).toBeFocused()
    expect(await focusFaults(page)).toEqual([])
  }
})

// Controls that the pinned Join block can come to lie over.
const underJoin = (page: Page) => [
  page.locator('#player'),
  page.locator('.extra-controls input'),
  page.locator('#update'),
  page.locator('.host-choose').nth(0),
  page.locator('.host-choose').nth(9),
  page.locator('.host-forget').nth(19),
]

test('a new text size keeps the focused control clear of the pinned Join block', async ({ page }) => {
  await openHosts(page, { saved: 20 })
  await checkHost(page)
  const faults: string[] = []
  for (const control of underJoin(page)) {
    await control.focus()
    // As close under the block as scrolling can bring it, so that a taller block would cover it.
    await control.evaluate(element => {
      let box = element.parentElement!
      while (box.parentElement && !(box.scrollHeight > box.clientHeight && getComputedStyle(box).overflowY === 'auto'))
        box = box.parentElement
      const action = document.querySelector('#action')!.getBoundingClientRect()
      const own = element.getBoundingClientRect()
      if (own.left < action.right && own.right > action.left) box.scrollTop += own.top - action.bottom - 2
    })
    const style = await page.addStyleTag({ content: largeText })
    await settled(page)
    await expect(control).toBeFocused()
    faults.push(...await focusFaults(page))
    await style.evaluate(element => (element as Element).remove())
    await settled(page)
    faults.push(...await focusFaults(page))
  }
  expect(faults).toEqual([])
})

for (const large of [false, true]) {
  test(`turning the screen keeps the focused control in view at ${large ? 200 : 100}% text`, async ({ page }) => {
    await openHosts(page, { saved: 20, large })
    await checkHost(page)
    const { width, height } = page.viewportSize()!
    const faults: string[] = []
    for (const control of underJoin(page)) {
      await control.focus()
      for (const size of [{ width: height, height: width }, { width, height }]) {
        await page.setViewportSize(size)
        await settled(page)
        await expect(control).toBeFocused()
        faults.push(...(await focusFaults(page)).map(fault => `${size.width}x${size.height} ${fault}`))
      }
    }
    expect(faults).toEqual([])
  })
}

test('Forget by keyboard moves focus to a heading, never to another Forget button', async ({ page }) => {
  await openHosts(page, { saved: 20 })
  await checkHost(page)
  const rows = page.locator('#saved-hosts li')
  const heading = page.locator('#saved-hosts legend')
  await page.locator('.host-forget').nth(17).focus()
  await page.keyboard.press('Enter')
  await expect(rows).toHaveCount(19)
  await expect(heading).toBeFocused()
  expect(await focusFaults(page)).toEqual([])
  // A repeated key acts on nothing.
  await page.keyboard.press('Enter')
  await page.keyboard.press('Space')
  await expect(rows).toHaveCount(19)
  await page.keyboard.press('Tab')
  await expect(page.locator('.host-choose').first()).toBeFocused()
  for (let left = 19; left > 0; left--) {
    await page.locator('.host-forget').first().focus()
    await page.keyboard.press(left % 2 ? 'Enter' : 'Space')
    await expect(rows).toHaveCount(left - 1)
    await expect(left > 1 ? heading : page.getByRole('heading', { name: 'Hosts' })).toBeFocused()
  }
  expect(await focusFaults(page)).toEqual([])
  await page.keyboard.press('Tab')
  await expect(page.getByLabel('Host address')).toBeFocused()
})
