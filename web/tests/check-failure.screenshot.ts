import { chromium, expect, test, type Browser, type BrowserContext, type Page } from '@playwright/test'
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { networkInterfaces } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { preview, type PreviewServer } from 'vite'
import { codeFrame, writeCamera } from './fake-camera'

let server: PreviewServer
let origin: string
let browser: Browser
let videoDirectory: string
let context: BrowserContext

test.beforeAll(async () => {
  server = await preview({
    root: fileURLToPath(new URL('../', import.meta.url)),
    preview: { host: '127.0.0.1', port: 0, strictPort: true },
  })
  const address = server.httpServer?.address()
  if (!address || typeof address === 'string') throw new Error('No local client origin')
  origin = 'http://127.0.0.1:' + address.port
  const scratch = fileURLToPath(new URL('../../.local/', import.meta.url))
  mkdirSync(scratch, { recursive: true })
  videoDirectory = mkdtempSync(join(scratch, 'fake-camera-'))
  const video = join(videoDirectory, 'camera.y4m')
  // A code that is no join link, so that the scanner stays open until it is cancelled.
  writeCamera(video, codeFrame('second.txt'))
  browser = await chromium.launch({ channel: 'chromium',
    args: ['--use-fake-device-for-media-stream', '--use-file-for-fake-video-capture=' + video] })
})
test.afterAll(async () => {
  await browser?.close()
  await server?.close()
  if (videoDirectory) rmSync(videoDirectory, { recursive: true, force: true })
})
test.afterEach(async () => { await context.close() })

const sizes: Record<string, { width: number, height: number }> = {
  'phone-landscape': { width: 890, height: 400 }, 'phone-portrait': { width: 400, height: 890 },
}
const agents = {
  safari: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 ' +
    '(KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1',
  firefox: 'Mozilla/5.0 (X11; Linux x86_64; rv:143.0) Gecko/20100101 Firefox/143.0',
  android: 'Mozilla/5.0 (Linux; Android 15; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0 Mobile Safari/537.36',
}

const game = 'http://192.168.1.5:13337'
const elsewhere = 'This device 192.168.0.7. The third number differs. Game 192.168.1.5. The third number differs.'
const otherWifi = 'You\u2019re probably on a different Wi-Fi than the game'
const outOfReach = 'The game may be out of reach'
const offer = {
  gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
  layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
}

interface Setup {
  /** What the browser says this device's addresses are. Left as the browser's own when absent. */
  own?: string[]
  userAgent?: string
  host?: string
  /** The player refused this site the local network. */
  refused?: boolean
  /** The browser has not had the player's answer about the local network. */
  undecided?: boolean
}

/** The hosts page with a host that does not answer. */
async function open({ own, userAgent, host = game, refused, undecided }: Setup = {}) {
  const { viewport, deviceScaleFactor, isMobile, hasTouch } = test.info().project.use
  context = await browser.newContext({
    viewport: sizes[test.info().project.name] ?? viewport, deviceScaleFactor, isMobile, hasTouch, userAgent,
  })
  // Chromium refuses whatever a grant leaves out.
  await context.grantPermissions(['camera', 'clipboard-read', 'clipboard-write',
    ...refused ? [] : ['local-network-access']], { origin })
  // A grant settles every permission, so an undecided one has to be stood in for.
  if (undecided) await context.addInitScript(() => {
    const query = navigator.permissions.query.bind(navigator.permissions)
    navigator.permissions.query = async descriptor => /network/.test(descriptor.name)
      ? Object.assign(new EventTarget(), { state: 'prompt' }) as PermissionStatus : query(descriptor)
  })
  if (own) await context.addInitScript(addresses => {
    // A connection that reports these addresses and then ends.
    window.RTCPeerConnection = class {
      onicecandidate: ((event: unknown) => void) | null = null
      createDataChannel() {}
      async createOffer() { return {} }
      async setLocalDescription() {
        for (const address of addresses)
          this.onicecandidate?.({ candidate: { candidate: `candidate:1 1 udp 1 ${address} 5000 typ host` } })
        this.onicecandidate?.({ candidate: null })
      }
      close() {}
    } as unknown as typeof RTCPeerConnection
  }, own)
  const page = await context.newPage()
  await page.route(host + '/**', route => route.abort('connectionrefused'))
  await page.goto(origin)
  return page
}

const status = (page: Page) => page.getByRole('status')
const button = (page: Page, name: string) => page.getByRole('button', { name, exact: true })
const capture = (page: Page, state: string) => page.screenshot({ path: fileURLToPath(new URL(
  `../../artifacts/web/failed-${state}-${test.info().project.name}.png`, import.meta.url)) })

/** Opens and cancels the scanner, which is when the page learns its own address. */
async function scanOnce(page: Page) {
  await button(page, 'Scan QR code').click()
  const video = page.locator('#scanner video')
  await expect.poll(() => video.evaluate((element: HTMLVideoElement) => element.videoWidth)).toBeGreaterThan(0)
  await button(page, 'Cancel').click()
}

async function check(page: Page, host = game) {
  await page.getByLabel('Host address').fill(host)
  await button(page, 'Connect').click()
  await expect(button(page, 'Try again')).toBeVisible()
}

/** The cause is in view, and the two offers can be reached. */
async function expectOffers(page: Page) {
  await expect(status(page).locator('.failure-title')).toBeInViewport({ ratio: 1 })
  await expect(button(page, 'Join')).toHaveCount(0)
  for (const name of ['Try again', 'Copy report']) {
    await button(page, name).scrollIntoViewIfNeeded()
    await expect(button(page, name)).toBeInViewport({ ratio: 1 })
  }
  await status(page).locator('.failure-title').scrollIntoViewIfNeeded()
}

test('compares the addresses of a device that is on another network', async () => {
  const page = await open({ own: ['172.17.0.1', '192.168.0.7'] })
  await scanOnce(page)
  await check(page)
  await expect(status(page).locator('.failure-title')).toHaveText(otherWifi)
  await expect(status(page).locator('.failure-compare')).toContainText(elsewhere)
  await expect(status(page)).toContainText('These should start the same.')
  await expect(status(page)).toContainText('Guest Wi-Fi and mobile data won\u2019t work.')
  await expect(status(page).locator('b')).toHaveText(['0', '1'])
  await expect(button(page, 'Open the game\u2019s page')).toBeHidden()
  await capture(page, 'other-network')
  await expectOffers(page)

  await button(page, 'Copy report').click()
  await expect(button(page, 'Report copied')).toBeVisible()
  const report = await page.evaluate(() => navigator.clipboard.readText())
  expect(report).toContain(`Couch Client web\n${otherWifi}\nThis device: 192.168.0.7\nGame: 192.168.1.5, port 13337, HTTP.\n`)
  expect(report).not.toMatch(/172\.17|127\.0\.0\.1/)

  await page.getByLabel('Host address').press('End')
  await page.getByLabel('Host address').press('Backspace')
  await expect(status(page)).toHaveText('')
  await expect(button(page, 'Connect')).toBeVisible()
  await expect(button(page, 'Report copied')).toBeHidden()
})

test('looks past the Wi-Fi when the device shares the game\u2019s network', async () => {
  const page = await open({ own: ['10.8.0.2', '192.168.1.20'] })
  await scanOnce(page)
  await check(page)
  await expect(status(page).locator('.failure-title')).toHaveText(outOfReach)
  await expect(status(page).getByRole('listitem')).toHaveText([/firewall/, /game is open/])
  await expect(status(page)).not.toContainText('This device')
  await capture(page, 'same-network')
  await expectOffers(page)
})

for (const [why, own, scan] of [
  ['the page never had the camera', ['192.168.0.7'], false],
  ['the browser shows only an mDNS name', ['a8b1c2d3-0000-4000-8000-000000000000.local'], true],
] as const) {
  test(`lists the three likeliest checks when ${why}`, async () => {
    const page = await open({ own: [...own] })
    if (scan) await scanOnce(page)
    await check(page)
    await expect(status(page).locator('.failure-title')).toHaveText(outOfReach)
    await expect(status(page).getByRole('listitem')).toHaveText([/^Use the same Wi-Fi/, /game is open/, /firewall/])
    await expect(status(page).locator('.failure-compare')).toHaveCount(0)
    await capture(page, 'unknown')
    await expectOffers(page)
  })
}

test('puts the browser\u2019s question first while it is undecided', async () => {
  const page = await open({ own: [], undecided: true })
  await check(page)
  await expect(status(page).locator('.failure-title')).toHaveText(outOfReach)
  await expect(status(page).getByRole('listitem')).toHaveText(
    [/^If your browser asks about your local network, allow it\.$/, /^Use the same Wi-Fi/, /game is open/, /firewall/])
  await capture(page, 'unknown-undecided')
  await expectOffers(page)
})

test('says that the browser refuses the local network, before anything about Wi-Fi', async () => {
  const page = await open({ own: ['192.168.0.7'], refused: true })
  await scanOnce(page)
  expect(await page.evaluate(async () =>
    (await navigator.permissions.query({ name: 'local-network' as PermissionName })).state)).toBe('denied')
  await check(page)
  await expect(status(page).locator('.failure-title')).toHaveText('This browser is blocking your home network')
  await expect(status(page)).toContainText('allow local network access, then try again.')
  await expect(status(page)).not.toContainText('Wi-Fi')
  await expect(status(page).locator('.failure-compare')).toHaveCount(0)
  await capture(page, 'denied')
  await expectOffers(page)
})

for (const [name, userAgent, refused] of [
  ['WebKit', agents.safari, false], ['Firefox', agents.firefox, false],
  ['WebKit that refused the local network', agents.safari, true],
] as const) {
  test(`sends ${name} to the game\u2019s page, before anything about Wi-Fi`, async () => {
    const page = await open({ own: ['192.168.0.7'], userAgent, refused })
    await scanOnce(page)
    await check(page)
    await expect(status(page)).toHaveText('This browser can\u2019t connect from here')
    await expect(button(page, 'Open the game\u2019s page')).toBeInViewport({ ratio: 1 })
    await capture(page, 'blocked')
    await expectOffers(page)
    await page.unroute(game + '/**')
    await page.route(game + '/**', route => route.fulfill({ contentType: 'text/html', body: 'The game' }))
    await button(page, 'Open the game\u2019s page').click()
    await expect(page).toHaveURL(game + '/')
  })
}

test('gives WebKit the Wi-Fi comparison for a secure host, which it does not block', async () => {
  const host = 'https://192.168.1.5'
  const page = await open({ own: ['192.168.0.7'], userAgent: agents.safari, host })
  await scanOnce(page)
  await check(page, host)
  await expect(status(page).locator('.failure-title')).toHaveText(otherWifi)
  await expect(button(page, 'Open the game\u2019s page')).toBeHidden()
})

test('mentions the Android app, and checks again on Try again', async () => {
  const page = await open({ own: ['192.168.0.7'], userAgent: agents.android })
  await scanOnce(page)
  await check(page)
  await expect(status(page)).toContainText('You can also use the Couch Client app for Android.')
  await capture(page, 'android')
  await expectOffers(page)
  await page.unroute(game + '/**')
  await page.route(game + '/**', route =>
    route.fulfill({ headers: { 'Access-Control-Allow-Origin': origin }, json: offer }))
  await button(page, 'Try again').click()
  await expect(page.locator('h1')).toHaveText('Choose a player')
  await expect(button(page, 'Join')).toBeVisible()
  await expect(button(page, 'Copy report')).toBeHidden()
})

test('compares the browser\u2019s real address with a game on another network', async () => {
  const own = Object.values(networkInterfaces()).flat().filter(entry => entry && !entry.internal &&
    entry.family === 'IPv4' && /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(entry.address))
    .map(entry => entry!.address)
  const third = (address: string) => address.split('.').slice(0, 3).join('.')
  const other = ['192.168.231', '192.168.232'].find(network => !own.some(address => third(address) === network))
  test.skip(!own.length || !other, 'This machine has no address to compare')
  const host = `http://${other}.5:13337`
  const page = await open({ host })
  await scanOnce(page)
  await check(page, host)
  await expect(status(page).locator('.failure-title')).toHaveText(otherWifi)
  // All but the words for a screen reader.
  expect(own).toContain(await status(page).locator('.compare-address').first()
    .evaluate(element => [...element.childNodes].slice(0, -1).map(node => node.textContent).join('')))
})
