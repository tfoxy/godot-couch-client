import { devices, expect, test, type Page } from '@playwright/test'
import { preview, type PreviewServer } from 'vite'
import { fileURLToPath } from 'node:url'
import { receiverVersion } from '../receiver-version'
// @ts-expect-error The distribution runner's header reader has no types.
import { siteHeaders } from './site-headers.mjs'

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
  await page.getByRole('button', { name: 'Connect' }).click()
  await expect(page.locator('h1')).toHaveText('Choose a player')
  expect(requests).toEqual(['https://host.example/client/session/offer.json?minor=1&lang=en'])
  await page.screenshot({ path: fileURLToPath(new URL('../../artifacts/web/entry-' + info.project.name + '.png', import.meta.url)) })
})

test('submits bare local addresses with and without a port', async ({ page }, info) => {
  const requests: string[] = []
  let secureAddress: string | undefined
  await page.route('http://192.168.1.5:*/**', async route => {
    requests.push(route.request().url())
    await route.fulfill({ headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      ...(secureAddress ? { minor: 1, secure: { address: secureAddress } } : {}),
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
    if (await join.isVisible()) await page.getByRole('button', { name: 'Cancel', exact: true }).click()
    await page.getByLabel('Host address').fill(address)
    await expect(warning).toBeHidden()
    await page.getByRole('button', { name: 'Connect' }).click()
    await expect(join).toBeVisible()
    await expect(warning).toBeVisible()
  }
  expect(requests).toEqual([13337, 13338].map(port => 'http://192.168.1.5:' + port + '/client/session/offer.json?minor=1&lang=en'))
  const capture = (suffix: string) => page.screenshot({
    path: fileURLToPath(new URL('../../artifacts/web/entry-http-' + info.project.name + suffix + '.png', import.meta.url)),
  })
  const entry = page.locator('.entry')
  await entry.evaluate(element => { element.scrollTop = 0 })
  await expect(warning).toBeInViewport({ ratio: 1 })
  const title = (await page.locator('h1').boundingBox())!
  const note = (await warning.boundingBox())!
  const gear = (await page.locator('#hosts .entry-gear').boundingBox())!
  expect(note.x).toBeGreaterThan(title.x + title.width)
  expect(note.x + note.width).toBeLessThan(gear.x)
  expect(note.y + note.height / 2).toBeCloseTo(gear.y + gear.height / 2)
  expect(title.y + title.height / 2).toBeCloseTo(gear.y + gear.height / 2)
  expect(note.height).toBeLessThanOrEqual(44)
  const line = await warning.evaluate(node => parseFloat(getComputedStyle(node).lineHeight))
  expect(note.height).toBeCloseTo(line * (info.project.name === 'phone-portrait' ? 2 : 1), 0)
  expect(await warning.evaluate(node => node.scrollWidth <= node.clientWidth && node.scrollHeight <= node.clientHeight)).toBe(true)
  await expect(join).toBeInViewport({ ratio: 1 })
  await capture('')
  if (await entry.evaluate(element => element.scrollHeight > element.clientHeight)) {
    await entry.evaluate(element => { element.scrollTop = element.scrollHeight })
    await capture('-scrolled')
  }

  if (info.project.name === 'desktop') return
  const cdp = await page.context().newCDPSession(page)
  await cdp.send('Network.setUserAgentOverride', { userAgent: devices['iPhone 13'].userAgent })
  const ordinary = 'https://192-168-1-5.' + 'a'.repeat(32) + '.example.net:13337/'
  const long = ordinary + 'x'.repeat(251 - ordinary.length)
  for (const address of [ordinary, long]) {
    secureAddress = address
    await page.route(address, route => route.fulfill({ body: 'OK' }))
    await page.goto(origin)
    await page.addStyleTag({ content: ':root { font-size: 32px }' })
    await page.getByLabel('Host address').fill('192.168.1.5')
    await page.getByRole('button', { name: 'Connect' }).click()
    await expect(page.locator('#hosts .secure-hint')).toContainText(address)
    const gear = page.locator('#hosts .entry-gear')
    await gear.click()
    const panel = page.locator('#settings-panel')
    const list = panel.locator('#settings-list')
    const copy = panel.getByRole('button', { name: 'Copy', exact: true })
    const row = list.locator('.setting-row:visible').first()
    await expect(copy).toBeVisible()
    await expect(panel.locator('.panel-resume')).toBeInViewport({ ratio: 1 })
    const listBox = (await list.boundingBox())!
    const rowBox = (await row.boundingBox())!
    expect(listBox.height, `${address.length}-character address leaves a full row`).toBeGreaterThanOrEqual(rowBox.height)
    await row.evaluate(element => element.scrollIntoView({ block: 'center' }))
    // Fractional CSS pixels can clip the edge of an otherwise reachable control.
    await expect(row).toBeInViewport({ ratio: 0.99 })
    await copy.evaluate(element => element.scrollIntoView({ block: 'center' }))
    await expect(copy).toBeInViewport({ ratio: 0.99 })
    await page.screenshot({ path: fileURLToPath(new URL(
      `../../artifacts/web/entry-http-https-hint-${address.length}-${info.project.name}.png`, import.meta.url)) })
  }
})

test('an HTTPS client with an HTTP host never offers or probes HTTPS ways', async ({ page }) => {
  const client = 'https://client.example'
  const host = 'http://192.168.1.5:13337'
  const address = 'https://192-168-1-5.example:13337/'
  let probes = 0
  await page.route(client + '/**', async route => {
    const response = await route.fetch({ url: route.request().url().replace(client, origin) })
    await route.fulfill({ response })
  })
  await page.route(address, route => { probes++; return route.abort() })
  await page.route(host + '/client/session/offer.json*', route => route.fulfill({
    headers: { 'Access-Control-Allow-Origin': client }, json: {
      gameId: 'example', sessionVersion: 1, minor: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      secure: { address, site: client + '/#host=' + host, way: 'Domain name' },
      layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
    },
  }))
  await page.context().grantPermissions(['local-network-access'], { origin: client })
  await page.goto(client)
  await page.getByLabel('Host address').fill(host)
  await page.getByRole('button', { name: 'Connect' }).click()
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
  await expect(page.getByText('Unencrypted local connection')).toBeVisible()
  await expect(page.locator('.secure-hint')).toHaveCount(0)
  await page.locator('#hosts .entry-gear').click()
  await expect(page.locator('#settings-panel .connection-warning')).toBeVisible()
  await expect(page.locator('.secure-hint')).toHaveCount(0)
  expect(probes).toBe(0)
})

test('a host without players gets a single scrolling name page', async ({ page }) => {
  await page.setViewportSize({ width: 889, height: 240 })
  await openHosts(page, { saved: 20 })
  await checkHost(page)
  await expect(page.locator('h1')).toHaveText('Choose a player')
  await expect(page.locator('#saved-hosts')).toBeHidden()
  await expect(page.getByLabel('Host address')).toBeHidden()
  await expect(page.locator('#players')).toHaveCount(0)
  await scrollToTop(page)
  const warning = page.getByText('Unencrypted local connection')
  await expect(warning).toBeInViewport({ ratio: 1 })
  await expect(page.locator('.cancel-selection')).not.toBeInViewport()
  await page.locator('.cancel-selection').focus()
  await expect(warning).not.toBeInViewport()
  await expect(page.locator('.cancel-selection')).toBeInViewport({ ratio: 1 })
  await expectKeyboardReach(page)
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

/** Checks the local host by keyboard, which shows Join, its warning and automatic join. */
async function checkHost(page: Page) {
  await page.getByLabel('Host address').fill('192.168.1.5')
  await page.getByLabel('Host address').press('Enter')
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
  await page.getByLabel('Player name').fill('Alex')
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
    const faults: string[] = []
    const shown = (element: Element) => element.checkVisibility({ visibilityProperty: true })
    const name = (element: Element) => `${element.tagName.toLowerCase()} "` +
      `${(element.getAttribute('aria-label') ?? element.textContent ?? '').trim().slice(0, 40)}"`
    for (const target of form.querySelectorAll('input:not([type="checkbox"]), button, .automatic')) {
      const box = target.getBoundingClientRect()
      if (shown(target) && (box.width < 43.9 || box.height < 43.9))
        faults.push(`small target: ${name(target)} ${box.width}x${box.height}`)
    }
    for (const row of form.querySelectorAll('#saved-hosts li'))
      if (shown(row) && row.getBoundingClientRect().height < 51.9) faults.push(`low row: ${name(row)}`)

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
    return faults
  }, insets)
}

/** What is wrong with the focused control: no ring, off the safe screen, or covered or cut off. */
function focusFaults(page: Page) {
  return page.evaluate(insets => {
    const target = document.activeElement as HTMLElement
    if (!target.closest('#hosts')) return [`focus left the page: ${target.tagName}`]
    const what = `${target.tagName} "${(target.getAttribute('aria-label') ?? target.textContent ?? '').slice(0, 40)}" ${target.id}`
    const marked = target.closest<HTMLElement>('.automatic') ?? target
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

for (const saved of [0, 3, 20]) {
  for (const large of [false, true]) {
    const text = large ? 200 : 100
    test(`${saved} saved hosts at ${text}% text stay whole and reachable inside the safe areas`, async ({ page }, info) => {
      await openHosts(page, { saved, large })
      await expect(page.locator('#saved-hosts li')).toHaveCount(saved)
      expect(await hostsFaults(page)).toEqual([])
      await expectKeyboardReach(page)
      await scrollToTop(page)
      await page.screenshot({ path: fileURLToPath(new URL(
        `../../artifacts/web/hosts-${saved}${large ? '-text-200' : ''}-${info.project.name}.png`, import.meta.url)) })
      await checkHost(page)
      expect(await hostsFaults(page)).toEqual([])
      await expectKeyboardReach(page)
    })
  }
}

test('a long address and a long status text wrap inside the page', async ({ page }, info) => {
  await openHosts(page, { saved: 3, large: true, status: longStatus })
  await page.getByLabel('Host address').evaluate((input, value) => { (input as HTMLInputElement).value = value }, longHost)
  await page.getByRole('status').evaluate((output, text) => { output.textContent = text }, longStatus)
  expect(await hostsFaults(page)).toEqual([])
  await expectKeyboardReach(page)
  await page.getByRole('status').scrollIntoViewIfNeeded()
  await page.screenshot({ path: fileURLToPath(new URL(
    `../../artifacts/web/hosts-long-${info.project.name}.png`, import.meta.url)) })
})

test('a keyboard pick returns focus to the saved host after the list is rebuilt', async ({ page }) => {
  await openHosts(page, { saved: 20, large: true })
  const first = page.locator('.host-choose').first()
  for (const size of [page.viewportSize()!, { width: 568, height: 320 }]) {
    await page.setViewportSize(size)
    await first.focus()
    await page.keyboard.press('Enter')
    await expect(page.getByLabel('Player name')).toBeFocused()
    await page.keyboard.press('Escape')
    await expect(first).toBeFocused()
    expect(await focusFaults(page), `${size.width}x${size.height}`).toEqual([])
  }
})

for (const size of [{ width: 889, height: 200 }, { width: 568, height: 320 }]) {
  test(`${size.width}x${size.height} at 200% text keeps the warning, Join and the focused control apart`, async ({ page }, info) => {
    await page.setViewportSize(size)
    await openHosts(page, { saved: 20, large: true, long: false })
    await checkHost(page)
    expect(await hostsFaults(page)).toEqual([])
    await expectKeyboardReach(page)
    await scrollToTop(page)
    await page.locator('.automatic input').focus()
    await settled(page)
    expect(await focusFaults(page)).toEqual([])
    await page.screenshot({ path: fileURLToPath(new URL(
      `../../artifacts/web/hosts-short-${size.width}x${size.height}-${info.project.name}.png`, import.meta.url)) })
  })
}

/**
 * As focusFaults, for a screen where a wrapped line can be taller than what the safe area allows.
 * Such a line cannot show whole, so the control itself must: its box, or the middle of its row.
 */
async function narrowFocusFaults(page: Page) {
  const tall = await page.evaluate(insets => {
    const target = document.activeElement as HTMLElement
    if (target.matches('input:not([type="checkbox"]), .host-forget') || target.closest('#action')) return false
    const marked = target.closest<HTMLElement>('.automatic') ?? target
    const room = innerHeight - insets.top - insets.bottom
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
  await scrollToTop(page)
  await expectKeyboardReach(page, narrowFocusFaults)
  await scrollToTop(page)
  await page.locator('.automatic input').focus()
  await settled(page)
  expect(await narrowFocusFaults(page)).toEqual([])
  await page.screenshot({ path: fileURLToPath(new URL(
    `../../artifacts/web/hosts-short-375x200-${info.project.name}.png`, import.meta.url)) })
  // Narrower, the checkbox's line is more than twice what is left, so showing part of it can miss the box.
  await page.setViewportSize({ width: 320, height: 200 })
  await scrollToTop(page)
  await page.locator('#player').focus()
  await page.keyboard.press('Tab')
  await expect(page.locator('.automatic input')).toBeFocused()
  expect(await narrowFocusFaults(page)).toEqual([])
})

// Both paths into selection put the name field in reach.
for (const [scheme, from] of [['http', 'Player name'], ['https', 'Connect']] as const) {
  test(`an offer over ${scheme} moves focus from ${from} to the name field`, async ({ page }) => {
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
    if (from === 'Connect') await page.locator('#action button').focus()
    const focused = from === 'Player name' ? page.locator('#player') : page.locator('#action button')
    await expect(focused).toBeFocused()
    await page.keyboard.press('Enter')
    await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
    await settled(page)
    await expect(page.locator('#player')).toBeFocused()
    expect(await focusFaults(page)).toEqual([])
  })
}

test('toggling automatic join leaves keyboard focus on it and waits for the next host pick', async ({ page }) => {
  await openHosts(page, { saved: 20, large: true })
  await checkHost(page)
  const box = page.locator('.automatic input')
  await box.focus()
  for (const checked of [true, false]) {
    await page.keyboard.press('Space')
    await expect(box).toBeChecked({ checked })
    await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
    await settled(page)
    await expect(box).toBeFocused()
    expect(await focusFaults(page)).toEqual([])
  }
})

const selectionControls = (page: Page) => [
  page.locator('#player'),
  page.locator('.automatic input'),
  page.locator('#action button'),
  page.locator('.cancel-selection'),
]

test('a new text size keeps the focused player control in view', async ({ page }) => {
  await openHosts(page, { saved: 20 })
  await checkHost(page)
  const faults: string[] = []
  for (const control of selectionControls(page)) {
    await control.focus()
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
    for (const control of selectionControls(page)) {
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
  await expect(page.getByRole('button', { name: 'Settings' })).toBeFocused()
})

async function captureJoin(page: Page, state: string) {
  const name = `join-${state}-${test.info().project.name}.png`
  const image = await page.screenshot({ path: fileURLToPath(new URL('../../artifacts/web/' + name, import.meta.url)) })
  const viewport = page.viewportSize()!
  const scale = test.info().project.use.deviceScaleFactor ?? 1
  expect([image.readUInt32BE(16), image.readUInt32BE(20)]).toEqual([
    Math.round(viewport.width * scale), Math.round(viewport.height * scale),
  ])
}

test('device settings work before a host and persist on the later screen', async ({ page }) => {
  const capture = (state: string) => captureJoin(page, state)
  const settings = page.getByRole('button', { name: 'Settings', exact: true })
  const panel = page.getByRole('dialog', { name: 'Settings' })
  await page.goto(origin)
  await expect(page.getByLabel('Player name')).toBeHidden()
  await expect(page.getByLabel('Join automatically next time')).toBeHidden()
  await expect(page.getByRole('button', { name: 'Connect' })).toBeVisible()
  await capture('first')
  await settings.focus()
  await page.keyboard.press('Enter')
  await expect(panel).toBeVisible()
  await expect(page.locator('dialog.entry-settings')).toHaveCount(0)
  await expect(panel).toHaveId('settings-panel')
  await expect(panel.locator('.tab-name')).toHaveText(['Performance', 'Display', 'Controls', 'Sound'])
  await expect(panel.locator('.stats-strip, .connection-warning')).toHaveCount(0)
  const resolution = panel.getByRole('group', { name: 'Picture resolution' })
  await expect(resolution.getByRole('button', { name: '100%' })).toBeFocused()
  await expect(panel.locator('.panel-help')).toContainText('Takes effect next session.')
  await resolution.getByRole('button', { name: '75%' }).click()
  const motion = ['Moving effects', 'Moving particles', 'Moving background']
  for (const name of motion) {
    await expect(panel.getByLabel(name)).toBeChecked()
    await panel.getByLabel(name).click()
  }
  await panel.getByRole('tab', { name: 'Display' }).click()
  for (const name of ['Keep screen on', 'Show stats pill'])
    await panel.getByRole('switch', { name }).click()
  await panel.getByRole('tab', { name: 'Controls' }).click()
  await expect(panel.locator('[data-group=controls] .setting-label')).toHaveText([
    'Player name', 'Join automatically next time', 'Extra controls', 'Local prediction',
  ])
  await expect(panel.getByRole('switch', { name: 'Local prediction' })).toBeChecked()
  await expect(panel.getByRole('switch', { name: 'Extra controls' })).toBeChecked()
  await panel.getByLabel('Player name').fill('Alex')
  await panel.getByRole('switch', { name: 'Join automatically next time' }).click()
  await panel.getByRole('switch', { name: 'Extra controls' }).click()
  await expect(panel.getByRole('switch', { name: 'Local prediction' })).toBeDisabled()
  await panel.getByLabel('Player name').focus()
  await expect(panel.locator('.panel-help')).toHaveText('This device. Takes effect next session.')
  await capture('settings')
  await page.keyboard.press('Escape')
  await expect(settings).toBeFocused()
  await expect(page.locator('#player')).toHaveValue('Alex')
  await expect(page.locator('#automatic')).toBeChecked()
  await page.evaluate(saved => localStorage.setItem('couch-client.saved-hosts', JSON.stringify(saved)),
    [localHost, 'https://host.example'].map((origin, lastUse) => ({ origin, lastUse })))
  await page.reload()
  await expect(page.getByLabel('Player name')).toHaveValue('Alex')
  await expect(page.getByLabel('Join automatically next time')).toBeChecked()
  await expect(page.locator('.host-choose')).toHaveCount(2)
  await capture('later')
  await settings.click()
  await expect(resolution.getByRole('button', { name: '75%' })).toHaveAttribute('aria-pressed', 'true')
  for (const name of motion) await expect(panel.getByLabel(name)).not.toBeChecked()
  await panel.getByRole('tab', { name: 'Display' }).click()
  await expect(panel.getByLabel('Keep screen on')).toBeChecked()
  await expect(panel.getByLabel('Show stats pill')).toBeChecked()
  await panel.getByRole('tab', { name: 'Controls' }).click()
  await expect(panel.getByRole('switch', { name: 'Extra controls' })).not.toBeChecked()
  await panel.getByRole('button', { name: 'Close', exact: true }).click()
  await expect(settings).toBeFocused()
  await expect(panel).toBeHidden()
  for (const damaged of ['0.8', 'broken', '"0.5"']) {
    await page.evaluate(value => localStorage.setItem('picture-resolution', value), damaged)
    await page.reload()
    await settings.click()
    await expect(resolution.getByRole('button', { name: '100%' })).toHaveAttribute('aria-pressed', 'true')
    await panel.getByRole('button', { name: 'Close', exact: true }).click()
  }
})

test('settings show the local warning and recheck a changed layer without automatically joining', async ({ page }) => {
  await openHosts(page, { saved: 3 })
  await checkHost(page)
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  const panel = page.getByRole('dialog', { name: 'Settings' })
  await expect(panel.getByText('Unencrypted local connection')).toBeVisible()
  await panel.getByRole('tab', { name: 'Controls' }).click()
  await panel.getByRole('switch', { name: 'Join automatically next time' }).click()
  const extra = panel.getByLabel('Extra controls')
  await extra.focus()
  await Promise.all([page.waitForResponse(localHost + '/client/session/offer.json?minor=1&lang=en'), page.keyboard.press('Space')])
  await expect(extra).toBeFocused()
  await expect(extra).not.toBeChecked()
  // A close request outside the panel takes the same path as Android Back.
  await extra.evaluate(el => (el as HTMLElement).blur())
  await page.keyboard.press('Escape')
  await expect(panel).toBeHidden()
  await expect(page.locator('#hosts .entry-gear')).toBeFocused()
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
  await expect(page.locator('output')).toBeEmpty()
})

function pressPad(page: Page, index: number) {
  return page.evaluate(async index => {
    const buttons = Array.from({ length: 16 }, (_, i) => ({ pressed: i === index }))
    Object.defineProperty(navigator, 'getGamepads', { configurable: true, value: () => [{ mapping: 'standard', buttons }] })
    window.dispatchEvent(new Event('gamepadconnected'))
    await new Promise(requestAnimationFrame)
    buttons[index].pressed = false
    await new Promise(requestAnimationFrame)
  }, index)
}

test('a standard gamepad reaches the host and device settings controls', async ({ page }) => {
  await page.goto(origin)
  const press = (index: number) => pressPad(page, index)
  const gear = page.getByRole('button', { name: 'Settings', exact: true })
  await press(13)
  await expect(gear).toBeFocused()
  await press(0)
  const panel = page.getByRole('dialog', { name: 'Settings' })
  const resolution = panel.getByRole('group', { name: 'Picture resolution' })
  await expect(resolution.getByRole('button', { name: '100%' })).toBeFocused()
  await press(13)
  await expect(resolution.getByRole('button', { name: '75%' })).toBeFocused()
  await press(0)
  await expect(resolution.getByRole('button', { name: '75%' })).toHaveAttribute('aria-pressed', 'true')
  await press(13)
  await expect(resolution.getByRole('button', { name: '50%' })).toBeFocused()
  await press(13)
  await expect(panel.getByLabel('Moving effects')).toBeFocused()
  await press(13)
  await expect(panel.getByLabel('Moving particles')).toBeFocused()
  await press(13)
  await expect(panel.getByLabel('Moving background')).toBeFocused()
  await press(5)
  await expect(panel.getByRole('tab', { name: 'Display' })).toBeFocused()
  await press(5)
  await expect(panel.getByRole('tab', { name: 'Controls' })).toBeFocused()
  await press(13)
  await expect(panel.getByLabel('Player name')).toBeFocused()
  await press(13)
  await press(0)
  await expect(panel.getByLabel('Join automatically next time')).toBeChecked()
  await press(13)
  await press(14)
  await expect(panel.getByLabel('Extra controls')).not.toBeChecked()
  await press(13)
  await expect(panel.getByRole('button', { name: 'Close', exact: true })).toBeFocused()
  await press(1)
  await expect(gear).toBeFocused()
  await press(12)
  await expect(page.getByRole('button', { name: 'Connect' })).toBeFocused()
})

async function expectNameSpacing(page: Page) {
  const { gap, touch, below, indent, offered, fits } = await page.evaluate(() => {
    const box = (selector: string) => document.querySelector(selector)!.getBoundingClientRect()
    const check = box('#automatic')
    const label = box('.automatic')
    const offered = !!document.querySelector('#hosts.offered')
    const next = box(offered ? '#action button' : '#saved-hosts legend')
    return {
      offered,
      indent: check.left - box('#player').left,
      gap: check.top - box('#player').bottom,
      touch: label.height,
      fits: label.top >= box('#player').bottom && label.bottom <= next.top,
      below: next.top - check.bottom,
    }
  })
  console.log('visible gaps in CSS px', offered ? 'selection' : 'hosts', { gap, below, indent })
  expect.soft(indent).toBe(0)
  expect.soft(gap).toBe(8)
  expect(fits).toBe(true)
  expect(touch).toBeGreaterThanOrEqual(44)
  if (offered) expect.soft(below).toBe(16)
  else expect.soft(below).toBeGreaterThanOrEqual(24)
}

test('a changing player list keeps text, focus and scroll until a gamepad picks a player', async ({ page }, info) => {
  const cdp = await page.context().newCDPSession(page)
  await cdp.send('Emulation.setSafeAreaInsetsOverride', { insets })
  const headers = { 'Access-Control-Allow-Origin': origin }
  // Exercise icon decoding with the installed site's content policy.
  const policy = siteHeaders(new URL('../deploy/_headers', import.meta.url))
  await page.route(origin + '/', async route => {
    const response = await route.fetch()
    await route.fulfill({ response, headers: { ...response.headers(), ...policy } })
  })
  let joined!: (message: object) => void
  const request = new Promise<object>(resolve => { joined = resolve })
  const icon = '/client/session/icons/test.png'
  let revision = 1
  let icons = 0
  await page.routeWebSocket(localHost.replace('http:', 'ws:') + '/client/session/control', socket => {
    socket.onMessage(raw => joined(JSON.parse(raw.toString())))
  })
  await page.route(localHost + '/**', async route => {
    const path = new URL(route.request().url()).pathname
    if (path === icon) {
      icons++
      return route.fulfill({ headers, path: fileURLToPath(new URL('../public/icons/icon-192.png', import.meta.url)) })
    }
    if (path === icon + '.broken') return route.fulfill({ headers, body: Buffer.from('89504e470d0a1a0a', 'hex') })
    if (path === '/client/session/players.json') {
      const players = Array.from({ length: 64 }, (_, i) => ({
        id: 'p' + i, name: i === 2 ? 'N'.repeat(64) : 'Player ' + i,
        host: i === 0, devices: i === 30 ? revision : 0,
        joinable: i !== 31, reason: i === 31 ? 'Away' : undefined,
        icon: i === 0 ? icon : i === 1 ? icon + '.broken' : undefined,
      }))
      return route.fulfill({ headers, json: { revision, players, nameEntry: true } })
    }
    return route.fulfill({ headers, json: {
      gameId: 'example', sessionVersion: 1, minor: 1, players: true, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
    } })
  })
  await page.addInitScript(() => {
    localStorage.setItem('couch-client.join', JSON.stringify({ name: 'Alex' }))
    localStorage.setItem('couch-client.saved-hosts', JSON.stringify([{ origin: 'https://host.example', lastUse: 1 }]))
  })
  const capture = (state: string) => page.screenshot({ path: fileURLToPath(new URL(
    '../../artifacts/web/spacing-' + state + '-' + info.project.name + '.png', import.meta.url)) })
  await page.goto(origin)
  await expect(page.locator('#player')).toHaveValue('Alex')
  await expectNameSpacing(page)
  await capture('hosts')
  await page.getByLabel('Host address').fill(localHost)
  await page.keyboard.press('Enter')
  const rows = page.getByRole('group', { name: 'Players' }).getByRole('button')
  await expect(rows).toHaveCount(64)
  await expect(rows.first().locator('img')).toBeVisible()
  await rows.first().evaluate(row => row.scrollIntoView({ block: 'nearest' }))
  await expect(rows.first()).toBeInViewport({ ratio: 0.99 })
  await expectNameSpacing(page)
  await expect(page.getByRole('heading', { name: 'Players' })).toBeVisible()
  const spacing = await page.evaluate(() => {
    const box = (selector: string) => document.querySelector(selector)!.getBoundingClientRect()
    return {
      cancel: box('.cancel-selection').top - box('#action button').bottom,
      title: box('#players-title').top - box('.cancel-selection').bottom,
      rows: box('#players button:nth-child(2)').top - box('#players button').bottom,
    }
  })
  console.log('selection gaps in CSS px', spacing)
  expect(spacing.cancel).toBe(16)
  expect(spacing.title).toBeGreaterThanOrEqual(24)
  expect(spacing.rows).toBeGreaterThanOrEqual(16)
  await capture('players')
  await page.locator('#player').fill('Not finished ')
  await rows.nth(29).focus()
  await page.keyboard.press('Tab')
  await expect(rows.nth(30)).toBeFocused()
  await settled(page)
  const container = page.locator(await scrolls(page))
  const offset = () => container.evaluate(e => e.scrollTop)
  const before = await offset()
  expect(before).toBeGreaterThan(0)
  revision++
  await expect(rows.nth(30)).toContainText('2 devices')
  await expect(rows.nth(30)).toBeFocused()
  await expect(page.locator('#player')).toHaveValue('Not finished ')
  await expect(page.locator('#players img')).toHaveCount(1)
  expect(icons).toBe(1)
  expect(await offset()).toBe(before)
  expect(await focusFaults(page)).toEqual([])
  await pressPad(page, 13)
  await expect(rows.nth(32)).toBeFocused()
  expect(await focusFaults(page)).toEqual([])
  await pressPad(page, 0)
  await expect(page.getByRole('button', { name: 'Cancel', exact: true })).toBeVisible()
  expect(await request).toMatchObject({ name: 'Player 32', playerId: 'p32' })
})

async function openPicker(page: Page, count: number, nameEntry: boolean, saved = true) {
  await openHosts(page, { saved: 3, long: false })
  const headers = { 'Access-Control-Allow-Origin': origin }
  const players = Array.from({ length: count }, (_, index) => ({
    id: String(index), name: index === 3 ? 'N'.repeat(64) : ['Alex', 'Sam', 'Pat'][index] ?? 'Player ' + (index + 1),
    icon: index === 0 ? '/client/session/icons/alex.png' : undefined,
    host: !index, devices: index ? 0 : 2, joinable: index !== 2, reason: index === 2 ? 'Waiting for access' : undefined,
  }))
  await page.route(localHost + '/client/session/icons/alex.png', route => route.fulfill({
    headers, path: fileURLToPath(new URL('../public/icons/icon-192.png', import.meta.url)),
  }))
  await page.route(localHost + '/client/session/offer.json*', route => route.fulfill({ headers, json: {
    gameId: 'example', sessionVersion: 1, minor: 1, players: true, streamVersions: [24], autoSeat: true, hostLobby: false,
    layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
  } }))
  let requests = 0
  await page.route(localHost + '/client/session/players.json', route => {
    requests++
    return route.fulfill({ headers, json: { players, revision: 1, nameEntry } })
  })
  if (saved) await page.locator('.host-choose').first().click()
  else {
    await page.getByLabel('Host address').fill(localHost)
    await page.keyboard.press('Enter')
  }
  await expect(page.locator('#players button')).toHaveCount(count)
  await expect(page.locator('#players img')).toBeVisible()
  return () => requests
}

test('player page replaces Hosts and omits the layer description', async ({ page }) => {
  await openPicker(page, 8, true)
  await expect(page.locator('h1')).toHaveText('Choose a player')
  await expect(page.locator('#saved-hosts')).toBeHidden()
  await expect(page.getByLabel('Host address')).toBeHidden()
  await expect(page.getByText('Live view', { exact: true })).toBeHidden()
  await expect(page.getByRole('button', { name: 'Settings' })).toBeVisible()
  await expect(page.getByRole('button', { name: 'Cancel', exact: true })).toBeVisible()
})

for (const method of ['Cancel', 'Back', 'Escape']) {
  test('player page returns focus and stops list requests on ' + method, async ({ page }) => {
    const saved = method !== 'Escape'
    await page.clock.install()
    const requests = await openPicker(page, 1, false, saved)
    // Hold the next refresh open. Returning must abort the fetch as well as
    // stopping the timer, even on a host that never answers.
    await page.evaluate(() => {
      const fetch = window.fetch
      window.fetch = (url, init) => {
        if (!String(url).endsWith('/players.json')) return fetch(url, init)
        window.fetch = fetch
        return new Promise<Response>((_, reject) => {
          init!.signal!.addEventListener('abort', () => {
            sessionStorage.setItem('stopped', 'yes')
            reject(init!.signal!.reason)
          })
        })
      }
    })
    await page.clock.fastForward(1500)
    if (method === 'Back') await page.goBack()
    else if (method === 'Escape') await page.keyboard.press('Escape')
    else await page.getByRole('button', { name: 'Cancel', exact: true }).click({ timeout: 2000 })
    await expect(page.locator('h1')).toHaveText('Hosts')
    await expect(saved ? page.locator('.host-choose').first() : page.locator('#address')).toBeFocused()
    await expect(page.locator('#players')).toHaveCount(0)
    expect(await page.evaluate(() => sessionStorage.getItem('stopped'))).toBe('yes')
    const stopped = requests()
    await page.clock.fastForward(1500)
    expect(requests()).toBe(stopped)
  })
}

for (const count of [1, 8, 64]) {
  test(`choosing among ${count} players on one scrolling page`, async ({ page }) => {
    const nameEntry = count !== 8
    await openPicker(page, count, nameEntry)
    const rows = page.locator('#players button')
    const cancel = page.locator('.cancel-selection')
    await expect(rows.first()).toContainText('Host · 2 devices')
    await expect(page.locator('#player')).toBeVisible({ visible: nameEntry })
    await expect(page.locator('#players-title')).toBeVisible({ visible: nameEntry })
    await expect(page.locator('#automatic')).toBeVisible()
    if (nameEntry) {
      await page.locator('#player').fill('Charlie')
      await expectNameSpacing(page)
    }
    await page.locator('.entry').evaluate(element => { element.scrollTop = 0 })
    expect(await page.locator('.entry').evaluate(box => box.scrollWidth <= box.clientWidth)).toBe(true)
    await captureJoin(page, 'players-' + count)
    if (count > 1) {
      await expect(rows.nth(1).locator('img')).toHaveCount(0)
      await expect(rows.nth(2)).toBeDisabled()
      await expect(rows.nth(2)).toContainText('Waiting for access')
      await expect(rows.nth(3)).toHaveText('N'.repeat(64))
      await rows.nth(2).evaluate(row => row.scrollIntoView({ block: 'center' }))
      await expect(rows.nth(3)).toBeInViewport({ ratio: 1 })
      if (count === 64) await captureJoin(page, 'players-long')
    }
    if (!nameEntry) {
      const spacing = await page.evaluate(() => {
        const box = (selector: string) => document.querySelector(selector)!.getBoundingClientRect()
        const last = box('#players button:last-child')
        return {
          rows: last.top - box('#players button:nth-last-child(2)').bottom,
          cancel: box('.cancel-selection').top - last.bottom,
          automatic: box('.automatic').top - box('.cancel-selection').bottom,
        }
      })
      console.log('list gaps in CSS px', spacing)
      expect(spacing.rows).toBeGreaterThanOrEqual(16)
      expect(Math.abs(spacing.cancel - 2 * spacing.rows)).toBeLessThanOrEqual(1)
      expect(spacing.automatic).toBeGreaterThanOrEqual(0)
      await page.locator('.entry').evaluate(element => { element.scrollTop = element.scrollHeight })
      await captureJoin(page, 'players-end')
    }
    const order = nameEntry ? [...selectionControls(page), rows.first()] : [rows.last(), cancel, page.locator('#automatic')]
    for (const advance of [() => page.keyboard.press('Tab'), () => pressPad(page, 13)]) {
      await order[0].focus()
      for (const control of order.slice(1)) {
        await advance()
        await expect(control).toBeFocused()
        await expect(control).toBeInViewport({ ratio: 1 })
      }
    }
  })
}

test('an occupied player is retried once by name without displaying place-taken', async ({ page }) => {
  const joins: { playerId?: string; name: string }[] = []
  await page.routeWebSocket(localHost.replace('http:', 'ws:') + '/client/session/control', socket => {
    socket.onMessage(raw => {
      const message = JSON.parse(raw.toString())
      if (message.type !== 'join') return
      joins.push(message)
      socket.send(JSON.stringify({ type: 'denied', viewGeneration: message.viewGeneration,
        code: 'place-taken', text: 'That place is taken.' }))
    })
  })
  await openPicker(page, 1, true)
  await page.locator('#players button').click()
  await expect(page.locator('#players button')).toBeVisible()
  expect(joins).toHaveLength(2)
  expect(joins[0]).toMatchObject({ name: 'Alex', playerId: '0' })
  expect(joins[1]).toMatchObject({ name: 'Alex' })
  expect(joins[1]).not.toHaveProperty('playerId')
  await expect(page.locator('.join-notice')).toHaveCount(0)
  await expect(page.getByText('That place is taken.')).toHaveCount(0)
})

for (const [code, text] of [
  ['name-unknown', 'No player has that name.'],
  ['access-off', 'The host is not sharing this screen. Turn sharing on in the game on the host, or join as a player.'],
  ['picture-unsupported', 'The picture could not be started. Try again. If it keeps happening, restart the game on the host.'],
  ['other', 'The host is unavailable.'],
]) {
  test('joining answers the host refusal for ' + code, async ({ page }) => {
    await page.routeWebSocket(localHost.replace('http:', 'ws:') + '/client/session/control', socket => {
      socket.onMessage(raw => {
        const { viewGeneration } = JSON.parse(raw.toString())
        socket.send(JSON.stringify({ type: 'denied', viewGeneration, code, text }))
      })
    })
    await openPicker(page, 1, true)
    const select = code === 'name-unknown'
    if (select) {
      await page.getByLabel('Player name').fill('Charlie')
      // A new offer marks the selection that follows the refusal.
      const again = page.waitForRequest(request => request.url().includes('/client/session/offer.json'))
      await page.getByRole('button', { name: 'Join', exact: true }).click()
      await again
    } else await page.locator('#players button').click()
    await expect(page.locator('h1')).toHaveText(select ? 'Choose a player' : 'Hosts')
    if (select) {
      await expect(page.locator('#players img')).toBeVisible()
      await expect(page.locator('.join-notice')).toHaveCount(0)
      await expect(page.getByText(text, { exact: true })).toHaveCount(0)
    } else {
      await expect(page.getByText(text, { exact: true })).toBeVisible()
      await page.getByText(text, { exact: true }).scrollIntoViewIfNeeded()
    }
    if (code === 'picture-unsupported') await expect(page.getByRole('button', { name: 'Try again' })).toBeVisible()
    await captureJoin(page, code)
  })
}

test('the join steps keep Cancel in place, and the ring stands still with reduced motion', async ({ page }) => {
  await page.routeWebSocket(localHost.replace('http:', 'ws:') + '/client/session/control', socket => {
    socket.onMessage(raw => {
      const { type, viewGeneration } = JSON.parse(raw.toString())
      if (type !== 'join') return
      socket.send(JSON.stringify({ type: 'seat', viewGeneration, seatId: 'seat', playerId: '0' }))
      socket.send(JSON.stringify({ type: 'progress', viewGeneration, text: 'Starting', stage: 'starting' }))
    })
  })
  await page.clock.install()
  await openPicker(page, 1, true)
  await page.locator('#players button').click()
  const cancel = page.locator('.steps-cancel')
  const ring = () => page.locator('.step.running .step-mark').evaluate(mark => getComputedStyle(mark).animationName)
  await expect(cancel).toBeFocused()
  // The join goes out while the ring is read, and ends the first step.
  await expect.poll(ring).toBe('step-turn')
  await page.emulateMedia({ reducedMotion: 'reduce' })
  expect(await ring()).toBe('none')
  const before = await cancel.boundingBox()
  await page.clock.fastForward(11_000)
  const note = page.locator('.steps-note')
  await expect(note).toHaveText('This can take up to a minute. Keep this page open.')
  expect(await cancel.boundingBox()).toEqual(before)
  // The line is over Cancel with room between them, on every screen.
  const [line, button] = await Promise.all([note.boundingBox(), cancel.boundingBox()])
  expect(button!.y - (line!.y + line!.height)).toBeGreaterThanOrEqual(16)
  await captureJoin(page, 'steps-slow')
})

test('an unreadable list offers a retry on the player page', async ({ page }) => {
  await page.clock.install()
  await openPicker(page, 1, true)
  await page.route(localHost + '/client/session/players.json', route => route.fulfill({
    headers: { 'Access-Control-Allow-Origin': origin }, body: 'unreadable',
  }))
  await page.clock.fastForward(1500)
  await expect(page.getByRole('status')).toHaveText('Invalid player list.')
  await expect(page.getByRole('button', { name: 'Try again' })).toBeVisible()
  await captureJoin(page, 'players-error')
})

for (const key of ['Enter', 'gamepad']) {
  test('reordered players stay visible and require a separate reveal before ' + key, async ({ page }) => {
    let joined!: (message: object) => void
    const request = new Promise<object>(resolve => { joined = resolve })
    await page.routeWebSocket(localHost.replace('http:', 'ws:') + '/client/session/control', socket => {
      socket.onMessage(raw => joined(JSON.parse(raw.toString())))
    })
    await openPicker(page, 64, true)
    const rows = page.locator('#players button')
    await rows.first().focus()
    await page.keyboard.press('Tab')
    const sam = rows.filter({ hasText: 'Sam' })
    await expect(sam).toBeFocused()
    await expect(sam).toBeInViewport({ ratio: 1 })
    const players = Array.from({ length: 64 }, (_, index) => ({
      id: String(index), name: index === 1 ? 'Sam' : 'Player ' + index, devices: 0, joinable: true,
    }))
    let revision = 2
    await page.route(localHost + '/client/session/players.json', route => route.fulfill({
      headers: { 'Access-Control-Allow-Origin': origin }, json: { players, revision, nameEntry: true },
    }))
    // Move the other rows ahead of Sam without detaching Sam's button.
    players.push(...players.splice(1, 1))
    await expect(rows.last()).toHaveText('Sam')
    await expect(sam).toBeFocused()
    expect(await focusFaults(page)).toEqual([])

    // The player then scrolls away. A subsequent reorder must respect that scroll.
    const entry = page.locator('.entry')
    const offset = await entry.evaluate(element => {
      element.scrollTop = element.scrollHeight / 2
      return element.scrollTop
    })
    players.splice(1, 0, players.pop()!)
    revision++
    await expect(rows.nth(1)).toHaveText('Sam')
    await expect(sam).toBeFocused()
    expect(await entry.evaluate(element => element.scrollTop)).toBe(offset)
    await expect(sam).not.toBeInViewport()
    const press = () => key === 'Enter' ? page.keyboard.press(key) : pressPad(page, 0)
    await press()
    await expect(sam).toBeFocused()
    expect(await focusFaults(page)).toEqual([])
    await expect(rows).toHaveCount(64)
    await press()
    expect(await request).toMatchObject({ name: 'Sam', playerId: '1' })
  })
}

test('device settings reopen at the last row and scroll', async ({ page }) => {
  await page.goto(origin)
  const panel = page.getByRole('dialog', { name: 'Settings' })
  const settings = page.getByRole('button', { name: 'Settings', exact: true })
  await settings.click()
  await page.addStyleTag({ content: '.settings-scroll { max-height: 140px }' })
  await panel.getByRole('tab', { name: 'Controls' }).click()
  const row = panel.getByLabel('Local prediction')
  await row.focus()
  const scroll = panel.locator('.settings-scroll')
  const before = await scroll.evaluate(element => {
    element.scrollTop = element.scrollHeight
    return element.scrollTop
  })
  await page.keyboard.press('Escape')
  await expect(panel).toBeHidden()
  await settings.click()
  await expect(row).toBeFocused()
  expect(before).toBeGreaterThan(0)
  expect(await scroll.evaluate(element => element.scrollTop)).toBe(before)
})
