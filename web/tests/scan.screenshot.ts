import { chromium, expect, test, type Browser, type BrowserContext, type Page } from '@playwright/test'
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { networkInterfaces } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { preview, type PreviewServer } from 'vite'
import { codeFrame, photoFrame, writeCamera } from './fake-camera'

let server: PreviewServer
let origin: string
let browser: Browser
let videoDirectory: string
let video: string
let context: BrowserContext

interface Recorded {
  cameraRequests: unknown[]
  cameraTracks: MediaStreamTrack[]
  vibrations: unknown[]
  warnings: [shown: boolean, time: number][]
}
declare global { interface Window { recorded: Recorded } }

/** Records what the page asks of the camera and the phone, and when the warning shows. */
function record() {
  const recorded: Recorded = window.recorded = { cameraRequests: [], cameraTracks: [], vibrations: [], warnings: [] }
  navigator.vibrate = pattern => { recorded.vibrations.push(pattern); return true }
  const media = navigator.mediaDevices
  const open = media.getUserMedia.bind(media)
  media.getUserMedia = async constraints => {
    recorded.cameraRequests.push(constraints)
    const stream = await open(constraints)
    recorded.cameraTracks.push(...stream.getTracks())
    return stream
  }
  addEventListener('DOMContentLoaded', () => {
    const warning = document.querySelector<HTMLElement>('.scan-warning')!
    new MutationObserver(() => {
      const last = recorded.warnings.at(-1)
      if (!warning.hidden !== Boolean(last?.[0])) recorded.warnings.push([!warning.hidden, performance.now()])
    }).observe(warning, { attributeFilter: ['hidden'] })
  })
}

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
  video = join(videoDirectory, 'camera.y4m')
  // The file is read again each time the camera opens, so one browser serves every case. The
  // headless shell has no camera support, so this is the full build's headless mode.
  browser = await chromium.launch({ channel: 'chromium',
    args: ['--use-fake-device-for-media-stream', '--use-file-for-fake-video-capture=' + video] })
})
test.afterAll(async () => {
  await browser?.close()
  await server?.close()
  if (videoDirectory) rmSync(videoDirectory, { recursive: true, force: true })
})
test.afterEach(async () => { await context.close() })

// The phone sizes the unit's pictures are wanted at.
const sizes: Record<string, { width: number, height: number }> = {
  'phone-landscape': { width: 890, height: 400 }, 'phone-portrait': { width: 400, height: 890 },
}

interface Setup { frame?: Uint8Array, allow?: boolean, userAgent?: string, prepare?: (context: BrowserContext) => Promise<unknown> }

async function open({ frame = codeFrame('second.txt'), allow = true, userAgent, prepare }: Setup = {}) {
  writeCamera(video, frame)
  const { viewport, deviceScaleFactor, isMobile, hasTouch } = test.info().project.use
  context = await browser.newContext({
    viewport: sizes[test.info().project.name] ?? viewport, deviceScaleFactor, isMobile, hasTouch, userAgent,
  })
  if (allow) await context.grantPermissions(['camera'], { origin })
  await context.addInitScript(record)
  await prepare?.(context)
  const page = await context.newPage()
  await page.goto(origin)
  return page
}

const offer = {
  gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
  layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
}

async function hostAt(page: Page, host: string) {
  const requests: string[] = []
  await page.route(host + '/**', route => {
    requests.push(route.request().url())
    return route.fulfill({ headers: { 'Access-Control-Allow-Origin': origin }, json: offer })
  })
  return requests
}

const scanButton = (page: Page) => page.getByRole('button', { name: 'Scan QR code', exact: true })
const scanner = (page: Page) => page.getByRole('dialog', { name: 'Scan QR code' })
const cancel = (page: Page) => scanner(page).getByRole('button', { name: 'Cancel', exact: true })
const warning = (page: Page) => scanner(page).getByRole('alert')
const recorded = (page: Page) => page.evaluate(() => ({
  requests: window.recorded.cameraRequests.length,
  tracks: window.recorded.cameraTracks.map(track => track.readyState),
  vibrations: window.recorded.vibrations.length,
  warnings: window.recorded.warnings,
}))
const tracks = async (page: Page) => (await recorded(page)).tracks

/** Opens the scanner and waits for its picture. */
async function startScan(page: Page) {
  const before = (await tracks(page)).length
  await scanButton(page).click()
  await expect(scanner(page)).toBeVisible()
  await expect(cancel(page)).toBeFocused()
  await expect.poll(() => scanner(page).locator('video').evaluate((element: HTMLVideoElement) => element.videoWidth))
    .toBeGreaterThan(0)
  await expect.poll(async () => (await tracks(page)).slice(before)).toEqual(['live'])
}

async function expectClosed(page: Page, states: string[]) {
  await expect(scanner(page)).toBeHidden()
  expect(await tracks(page)).toEqual(states)
}

const capture = (page: Page, state: string) => page.screenshot({ path: fileURLToPath(new URL(
  `../../artifacts/web/scan-${state}-${test.info().project.name}.png`, import.meta.url)) })

/** Holds the decoder's module back until released. */
function lateDecoder() {
  let release = () => {}
  const held = new Promise<void>(done => { release = done })
  const requests: string[] = []
  return {
    requests,
    release: () => release(),
    prepare: (context: BrowserContext) => context.route(/\/assets\/qr_decoder_bg-[\w-]+\.wasm$/, async route => {
      requests.push(route.request().url())
      await held
      await route.continue()
    }),
  }
}

test('reads the photographed code, checks the host and leaves Join to the player', async () => {
  const loaded: string[] = []
  const page = await open({ frame: photoFrame(), prepare: async context => {
    context.on('request', request => loaded.push(new URL(request.url()).pathname))
  } })
  const requests = await hostAt(page, 'http://192.168.0.1')
  await expect(scanButton(page)).toBeVisible()
  await capture(page, 'hosts')
  // The camera and the decoder wait for the tap.
  expect((await recorded(page)).requests).toBe(0)
  expect(loaded.filter(path => /scan-worker|qr_decoder/.test(path))).toEqual([])
  await scanButton(page).click()
  await expect(page.locator('h1')).toHaveText('Choose a player')
  await expect(page.getByLabel('Host address')).toHaveValue('http://192.168.0.1')
  await expectClosed(page, ['ended'])
  await expect(page.getByLabel('Player name')).toBeFocused()
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
  await expect(page.getByText('Unencrypted local connection')).toBeVisible()
  expect(requests).toEqual(['http://192.168.0.1/client/session/offer.json?minor=1&lang=en'])
  expect(loaded.filter(path => /scan-worker|qr_decoder/.test(path))).toHaveLength(2)
  const { vibrations } = await recorded(page)
  expect(vibrations).toBe(1)
  expect(await page.evaluate(() => window.recorded.cameraRequests)).toEqual([{
    audio: false, video: { facingMode: { ideal: 'environment' }, width: { ideal: 1280 }, height: { ideal: 720 } },
  }])
  await capture(page, 'checked')
})

test('warns once about a code that is not a join link, for 3 seconds, and keeps scanning', async () => {
  const page = await open()
  await startScan(page)
  await expect(warning(page)).toContainText('This isn’t a game code')
  await expect(warning(page)).toContainText('Scan the code shown on the game’s screen.')
  await capture(page, 'warning')
  await expect(warning(page)).toBeHidden({ timeout: 10_000 })
  // Still in view, the same code says nothing more.
  await page.waitForTimeout(2500)
  const { warnings, vibrations } = await recorded(page)
  expect(warnings.map(([shown]) => shown)).toEqual([true, false])
  expect(warnings[1][1] - warnings[0][1]).toBeGreaterThan(2900)
  expect(vibrations).toBe(1)
  expect(await tracks(page)).toEqual(['live'])
  await cancel(page).click()
  await expectClosed(page, ['ended'])
  await expect(scanButton(page)).toBeFocused()
  await expect(page.getByLabel('Host address')).toHaveValue('')
})

test('stops the camera on Cancel, Escape, a hidden page and a page that goes away', async () => {
  const page = await open()
  const ways: [name: string, leave: () => Promise<unknown>][] = [
    ['Cancel', () => cancel(page).click()],
    // The browser's close request, which Android's Back makes too.
    ['Escape', () => page.keyboard.press('Escape')],
    ['hidden', () => page.evaluate(() => {
      Object.defineProperty(document, 'hidden', { configurable: true, get: () => true })
      document.dispatchEvent(new Event('visibilitychange'))
      Reflect.deleteProperty(document, 'hidden')
    })],
    ['pagehide', () => page.evaluate(() => { dispatchEvent(new PageTransitionEvent('pagehide')) })],
  ]
  const ended: string[] = []
  for (const [name, leave] of ways) {
    await test.step(name, async () => {
      await startScan(page)
      await leave()
      ended.push('ended')
      await expectClosed(page, ended)
      await expect(scanButton(page)).toBeFocused()
      expect(await page.locator('#scanner video').evaluate((element: HTMLVideoElement) => element.srcObject)).toBeNull()
    })
  }
})

test('stops a camera that opens after the scanner was closed', async () => {
  const page = await open({ prepare: context => context.addInitScript(() => {
    const open = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices)
    // The player has not answered the browser's question yet.
    navigator.mediaDevices.getUserMedia = constraints => new Promise(resolve => {
      addEventListener('answer', () => resolve(open(constraints)), { once: true })
    })
  }) })
  await scanButton(page).click()
  await cancel(page).click()
  await expect(scanner(page)).toBeHidden()
  await page.evaluate(() => { dispatchEvent(new Event('answer')) })
  await expect.poll(() => tracks(page)).toEqual(['ended'])
})

test('says how to allow a refused camera, and keeps the address box', async () => {
  const page = await open({ allow: false })
  await scanButton(page).click()
  await expect(scanner(page)).toContainText('The camera is not allowed. Allow the camera for this site')
  await expect(scanner(page).getByText('Point the camera')).toBeHidden()
  await expect(cancel(page)).toBeFocused()
  await capture(page, 'denied')
  await cancel(page).click()
  await expectClosed(page, [])
  await expect(scanButton(page)).toBeFocused()
  await expect(page.getByLabel('Host address')).toBeEditable()
})

test('offers no scanning without a camera', async () => {
  const page = await open({ prepare: context => context.addInitScript(() => {
    navigator.mediaDevices.enumerateDevices = async () => []
  }) })
  await expect(page.getByRole('button', { name: 'Connect' })).toBeVisible()
  await page.waitForLoadState('networkidle')
  await expect(scanButton(page)).toBeHidden()
})

for (const [error, message] of [
  ['NotFoundError', 'No camera was found.'], ['NotReadableError', 'The camera is in use.'],
  ['AbortError', 'The camera did not start.'],
]) {
  test(`says what happened when the camera ends in ${error}`, async () => {
    const page = await open({ prepare: context => context.addInitScript(name => {
      navigator.mediaDevices.getUserMedia = async () => { throw new DOMException('', name) }
    }, error) })
    await scanButton(page).click()
    await expect(scanner(page)).toContainText(message)
    await cancel(page).click()
    await expectClosed(page, [])
  })
}

test('shows the picture while the decoder loads, and reads once it has', async () => {
  const late = lateDecoder()
  const page = await open({ frame: photoFrame(), prepare: late.prepare })
  const requests = await hostAt(page, 'http://192.168.0.1')
  await startScan(page)
  await expect.poll(() => late.requests.length).toBe(1)
  await page.waitForTimeout(1000)
  expect(requests).toEqual([])
  await capture(page, 'camera')
  late.release()
  await expect(page.locator('h1')).toHaveText('Choose a player')
  await expectClosed(page, ['ended'])
})

test('reads nothing when closed before the decoder has loaded', async () => {
  const late = lateDecoder()
  const page = await open({ frame: photoFrame(), prepare: late.prepare })
  const requests = await hostAt(page, 'http://192.168.0.1')
  await startScan(page)
  await cancel(page).click()
  late.release()
  await page.waitForTimeout(1000)
  await expectClosed(page, ['ended'])
  expect(requests).toEqual([])
  await expect(page.getByLabel('Host address')).toHaveValue('')
})

test('says so when the decoder does not load, and lets the camera go', async () => {
  const page = await open({ prepare: context =>
    context.route(/\/assets\/qr_decoder_bg-[\w-]+\.wasm$/, route => route.abort()) })
  await scanButton(page).click()
  await expect(scanner(page)).toContainText('The scanner did not load.')
  await expect.poll(async () => (await tracks(page)).filter(state => state === 'live')).toEqual([])
})

// Stubbed: this is Chromium with Safari's name, which is all the client goes by.
const safari = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 ' +
  '(KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1'

test('sends a WebKit browser to the page of an unencrypted host, with no check', async () => {
  const page = await open({ frame: codeFrame('address.txt'), userAgent: safari })
  const requests = await hostAt(page, 'http://192.168.1.5:13337')
  await scanButton(page).click()
  await expect(page.getByRole('status')).toHaveText('This browser can’t connect from here')
  await expectClosed(page, ['ended'])
  await expect(scanButton(page)).toBeFocused()
  await expect(page.getByLabel('Host address')).toHaveValue('http://192.168.1.5:13337')
  const game = page.getByRole('button', { name: 'Open the game’s page' })
  await expect(game).toBeInViewport({ ratio: 1 })
  expect(requests).toEqual([])
  await capture(page, 'blocked')
  await page.getByLabel('Host address').press('End')
  await page.getByLabel('Host address').press('Backspace')
  await expect(game).toBeHidden()
  await scanButton(page).click()
  await game.click()
  await expect(page).toHaveURL('http://192.168.1.5:13337/')
})

interface Gathered { configuration: RTCConfiguration, addresses: string[], closed: () => boolean }
declare global { interface Window { gathered: Gathered[] } }

/** Records the connections the page makes to learn its own addresses, and what the browser tells them. */
function watchConnections() {
  window.gathered = []
  window.RTCPeerConnection = class extends RTCPeerConnection {
    constructor(configuration: RTCConfiguration = {}) {
      super(configuration)
      const addresses: string[] = []
      window.gathered.push({ configuration, addresses, closed: () => this.signalingState === 'closed' })
      this.addEventListener('icecandidate', ({ candidate }) => {
        if (candidate) addresses.push(candidate.candidate.split(' ')[4])
      })
    }
  }
}
const gathered = (page: Page) => page.evaluate(() =>
  window.gathered.map(made => ({ configuration: made.configuration, addresses: made.addresses, closed: made.closed() })))

test('learns its own address once while the camera is live, with no server', async () => {
  const own = Object.values(networkInterfaces()).flat().filter(entry => entry && !entry.internal &&
    entry.family === 'IPv4' && /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(entry.address))
    .map(entry => entry!.address)
  test.skip(!own.length, 'This machine has no private IPv4 address')
  const page = await open({ prepare: context => context.addInitScript(watchConnections) })
  expect(await gathered(page)).toEqual([])
  await startScan(page)
  await expect.poll(async () => (await gathered(page)).map(made => made.closed)).toEqual([true])
  const [made] = await gathered(page)
  expect(made.configuration).toEqual({ iceServers: [] })
  expect(made.addresses.filter(address => own.includes(address))).not.toEqual([])
  await cancel(page).click()
  expect(await gathered(page)).toHaveLength(1)
})

test('learns no address when the camera is refused', async () => {
  const page = await open({ allow: false, prepare: context => context.addInitScript(watchConnections) })
  await scanButton(page).click()
  await expect(scanner(page)).toContainText('The camera is not allowed.')
  expect(await gathered(page)).toEqual([])
})

test('reads a code without waiting for its own address', async () => {
  // A browser that never finishes gathering.
  const page = await open({ frame: photoFrame(), prepare: context => context.addInitScript(() => {
    RTCPeerConnection.prototype.createOffer = () => new Promise<never>(() => {})
  }) })
  await hostAt(page, 'http://192.168.0.1')
  await scanButton(page).click()
  await expect(page.locator('h1')).toHaveText('Choose a player', { timeout: 10_000 })
  await expectClosed(page, ['ended'])
})

// A code that names 192.168.1.5 and lists three more addresses of the same game.
const listedCode = () => codeFrame(new URL('listed-code.txt', import.meta.url).href)
const listedOthers = ['10.0.0.3', '172.16.0.4', '10.0.0.5']
const gameAt = (address: string) => `http://${address}:13337`

const front = '192.168.1.5'
const second = listedOthers[0]
const listedAddresses = [front, ...listedOthers]

/** Record each request. A held address waits for release, and only addresses in up serve an offer. */
async function openUnreachable({ frame = listedCode(), userAgent, prepare, up = [], hold, wrong }:
  Setup & { up?: string[], hold?: (address: string, visit: number) => boolean, wrong?: string } = {}) {
  const requests: string[] = []
  let release = () => {}
  const until = new Promise<void>(done => { release = done })
  const page = await open({ frame, userAgent, prepare: async context => {
    await context.grantPermissions(['camera', 'local-network-access'], { origin })
    await prepare?.(context)
    await context.route(/^http:\/\/(?:(192\.168|10|172\.16)\.|127\.0\.0\.1:13337\/)/, async route => {
      const { hostname } = new URL(route.request().url())
      requests.push(hostname)
      if (hold?.(hostname, requests.filter(address => address === hostname).length)) await until
      const headers = { 'Access-Control-Allow-Origin': origin }
      if (hostname === wrong) await route.fulfill({ headers, json: { sessionVersion: 1 } })
      else if (up.includes(hostname)) await route.fulfill({ headers, json: offer })
      else await route.abort('connectionrefused')
    })
  } })
  return { page, requests, release }
}

function expectRace(requests: string[], checked: string) {
  expect(requests.slice(0, 4).sort()).toEqual([...listedAddresses].sort())
  expect(requests.slice(4)).toEqual([checked])
}

const tryButtons = (page: Page) => page.getByRole('button', { name: /^Try \d/ })
const named = (addresses: string[]) => addresses.map(address => 'Try ' + address)
const retry = (page: Page) => page.getByRole('button', { name: 'Try again', exact: true })

test('offers the other addresses after a failed race and tries each pressed address alone', async () => {
  const { page, requests, release } = await openUnreachable({
    hold: (address, visit) => address === '172.16.0.4' && visit === 2,
  })
  await scanButton(page).click()
  await expect(tryButtons(page)).toHaveText(named(listedOthers))
  await page.waitForTimeout(1000)
  expectRace(requests, front)
  const manual = requests.length
  await capture(page, 'others')
  for (const address of listedOthers) {
    const choose = page.getByRole('button', { name: 'Try ' + address, exact: true })
    await choose.scrollIntoViewIfNeeded()
    await expect(choose).toBeInViewport({ ratio: 1 })
  }

  await page.getByRole('button', { name: 'Try 10.0.0.3', exact: true }).click()
  await expect(page.getByLabel('Host address')).toHaveValue(gameAt('10.0.0.3'))
  await expect(tryButtons(page)).toHaveText(named(['192.168.1.5', '172.16.0.4', '10.0.0.5']))
  await expect(page.getByRole('heading', { name: 'Hosts' })).toBeFocused()
  expect(requests.slice(manual)).toEqual([second])

  // The buttons go when a check starts, and come back when it has failed.
  await page.getByRole('button', { name: 'Try 172.16.0.4', exact: true }).click()
  await expect.poll(() => requests.slice(manual)).toEqual([second, '172.16.0.4'])
  await expect(tryButtons(page)).toHaveCount(0)
  release()
  await expect(tryButtons(page)).toHaveText(named(['192.168.1.5', '10.0.0.3', '10.0.0.5']))
  await retry(page).click()
  await expect(tryButtons(page)).toHaveText(named(['192.168.1.5', '10.0.0.3', '10.0.0.5']))
  expect(requests.slice(manual + 2)).toEqual(['172.16.0.4'])

  // The address in front is offered again, and a press asks it once.
  await page.getByRole('button', { name: 'Try 192.168.1.5', exact: true }).click()
  await expect(tryButtons(page)).toHaveText(named(listedOthers))
  expect(requests.slice(manual + 3)).toEqual([front])

  // A typed address is not the code\u2019s, even when it names the same host.
  await page.getByLabel('Host address').fill('192.168.1.5')
  await expect(tryButtons(page)).toHaveCount(0)
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  await expect(retry(page)).toBeVisible()
  await expect(tryButtons(page)).toHaveCount(0)
  expect(requests.slice(manual + 4)).toEqual([front])
})

// Only a test of the race's speed sets a tight limit: a busy machine starts pages slowly.
async function expectOffer(page: Page, host: string, timeout = 10_000) {
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible({ timeout })
  await expect(page.locator('h1')).toHaveText('Choose a player')
  await expect(page.getByLabel('Host address')).toHaveValue(gameAt(host))
  await expect(page.locator('#saved-hosts .host-address')).toHaveText([gameAt(host)])
  await expect(tryButtons(page)).toHaveCount(0)
}

test('finds the second address within 3 s when the front never answers and saves only the second', async () => {
  const { page, requests } = await openUnreachable({ up: [second], hold: address => address === front })
  await scanButton(page).click()
  await expectOffer(page, second, 3000)
  expectRace(requests, second)
})

test('a slow core download leaves the full race for a silent front address', async () => {
  const wasm = /\/assets\/couch_client_core_wasm_bg-[\w-]+\.wasm$/
  const { page, requests } = await openUnreachable({
    up: [second], hold: address => address === front,
    prepare: context => context.route(wasm, async route => {
      await new Promise(resolve => setTimeout(resolve, 2500))
      await route.continue()
    }),
  })
  const loaded = page.waitForResponse(wasm)
  await scanButton(page).click()
  await loaded
  await expectOffer(page, second)
  expectRace(requests, second)
})

function undecidedLan(context: BrowserContext) {
  return context.addInitScript(() => {
    const query = navigator.permissions.query.bind(navigator.permissions)
    navigator.permissions.query = async descriptor => {
      if (!/network/.test(descriptor.name)) return query(descriptor)
      const state = /loopback/.test(descriptor.name) ? 'granted' : 'prompt'
      return Object.assign(new EventTarget(), { state }) as PermissionStatus
    }
  })
}

test('checks an unprobed loopback front after LAN probes fail while undecided', async () => {
  const loopback = '127.0.0.1'
  const { page, requests } = await openUnreachable({
    frame: codeFrame(new URL('loopback-code.txt', import.meta.url).href), up: [loopback], prepare: undecidedLan,
  })
  await scanButton(page).click()
  await expectOffer(page, loopback)
  expect(requests).toEqual([second, loopback])
})

test('keeps the front 404 message and other buttons while undecided without another request', async () => {
  const { page, requests } = await openUnreachable({ prepare: undecidedLan })
  await page.route(gameAt(front) + '/**', route => {
    requests.push(front)
    return route.fulfill({ status: 404, headers: { 'Access-Control-Allow-Origin': origin } })
  })
  await scanButton(page).click()
  await expect(page.getByRole('status')).toHaveText('Use the previous client or update the host.')
  await expect(tryButtons(page)).toHaveText(named(listedOthers))
  expect([...requests].sort()).toEqual([...listedAddresses].sort())
})

test('checks the front address again when all answer', async () => {
  const { page, requests } = await openUnreachable({ up: listedAddresses })
  await scanButton(page).click()
  await expectOffer(page, front)
  expectRace(requests, front)
})

test('ignores a wrong machine that answers first', async () => {
  const { page, requests, release } = await openUnreachable({
    up: [second], wrong: front, hold: address => address === second,
  })
  const wrong = page.waitForResponse(gameAt(front) + '/client/session/offer.json?minor=1&lang=en')
  await scanButton(page).click()
  await (await wrong).finished()
  release()
  await expectOffer(page, second)
  expectRace(requests, second)
})

test('starts over on Allow with a dead front address', async () => {
  const { page, requests } = await openUnreachable({
    up: [second], hold: (address, visit) => visit === 1 || address === front,
    prepare: context => context.addInitScript(() => {
      const query = navigator.permissions.query.bind(navigator.permissions)
      const permission = Object.assign(new EventTarget(), { state: 'prompt' })
      navigator.permissions.query = async descriptor => /network/.test(descriptor.name)
        ? permission as PermissionStatus : query(descriptor)
      window.addEventListener('allow', () => {
        permission.state = 'granted'
        permission.dispatchEvent(new Event('change'))
      })
    }),
  })
  await scanButton(page).click()
  await expect(page.locator('.step.running')).toContainText('If your browser asks, allow local network access.')
  await expect.poll(() => requests.length).toBe(4)
  await page.evaluate(() => window.dispatchEvent(new Event('allow')))
  await expectOffer(page, second)
  expect(requests.slice(0, 4).sort()).toEqual([...listedAddresses].sort())
  expectRace(requests.slice(4), second)
})

test('Try again races again after no offer', async () => {
  const up: string[] = []
  const { page, requests } = await openUnreachable({ up })
  await scanButton(page).click()
  await expect(retry(page)).toBeVisible()
  const before = requests.length
  up.push(second)
  await retry(page).click()
  await expectOffer(page, second)
  expectRace(requests.slice(before), second)
})

test('Connect races again after the front replied without a valid offer', async () => {
  const up: string[] = []
  const { page, requests } = await openUnreachable({ up, wrong: front })
  await scanButton(page).click()
  await expect(page.getByRole('status')).toHaveText('The host offer is invalid or incompatible.')
  const before = requests.length
  up.push(second)
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  await expectOffer(page, second)
  expectRace(requests.slice(before), second)
})

test('editing during a race aborts every probe and drops the list', async () => {
  const { page, requests, release } = await openUnreachable({
    up: listedAddresses, hold: () => true,
    prepare: context => context.addInitScript(() => {
      const fetch = window.fetch
      window.fetch = (input, init) => {
        if (String(input).includes('/client/session/offer.json')) {
          init?.signal?.addEventListener('abort', () => {
            sessionStorage.aborted = Number(sessionStorage.aborted ?? 0) + 1
          })
        }
        return fetch(input, init)
      }
    }),
  })
  // The list of join steps takes the form's place after half a second of this clock,
  // and the address can be edited only until then.
  await page.evaluate(() => {
    const at = performance.now()
    performance.now = () => at
  })
  await scanButton(page).click()
  await expect.poll(() => requests.length).toBe(4)
  const address = page.getByLabel('Host address')
  await address.fill('10.0.0.7')
  expect(await page.evaluate(() => sessionStorage.aborted)).toBe('4')
  release()
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  await expect(retry(page)).toBeVisible()
  await expect(address).toHaveValue('10.0.0.7')
  await expect(tryButtons(page)).toHaveCount(0)
  await expect(page.locator('#saved-hosts .host-address')).toHaveCount(0)
  expect(requests.slice(4)).toEqual(['10.0.0.7'])
})

test('offers no other address for a code without a list', async () => {
  const { page, requests } = await openUnreachable({ frame: codeFrame('address.txt') })
  await scanButton(page).click()
  await expect(retry(page)).toBeVisible()
  await expect(tryButtons(page)).toHaveCount(0)
  expect(requests).toEqual(['192.168.1.5'])
})

test('offers no other address where the browser blocks unencrypted hosts', async () => {
  const { page, requests } = await openUnreachable({ userAgent: safari })
  await scanButton(page).click()
  await expect(page.getByRole('status')).toHaveText('This browser can\u2019t connect from here')
  await expect(tryButtons(page)).toHaveCount(0)
  expect(requests).toEqual([])
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  await expect(retry(page)).toBeVisible()
  await expect(tryButtons(page)).toHaveCount(0)
  expect(requests).toEqual([])
})

test('settings can be opened from the scanner and release the camera', async () => {
  const page = await open()
  await startScan(page)
  await scanner(page).getByRole('button', { name: 'Settings' }).click()
  await expectClosed(page, ['ended'])
  await expect(page.getByRole('dialog', { name: 'Settings' })).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(scanButton(page)).toBeFocused()
})

test('a scanned host joins automatically with the saved name', async () => {
  const joins: object[] = []
  const page = await open({ frame: photoFrame(), prepare: async context => {
    await context.addInitScript(() => {
      localStorage.setItem('couch-client.join', JSON.stringify({ name: 'Alex', automatic: true, layer: 'A' }))
    })
    await context.routeWebSocket('ws://192.168.0.1/client/session/control', socket => {
      socket.onMessage(raw => joins.push(JSON.parse(String(raw))))
    })
  } })
  const requests = await hostAt(page, 'http://192.168.0.1')
  await scanButton(page).click()
  await expect(page.getByRole('heading', { name: 'Joining as Alex' })).toBeVisible()
  await expect.poll(() => joins).toEqual([expect.objectContaining({ type: 'join', name: 'Alex', layer: 'C' })])
  await expectClosed(page, ['ended'])
  await expect(page.getByText('Unencrypted local connection')).toBeVisible()
  expect(requests).toHaveLength(1)
})
