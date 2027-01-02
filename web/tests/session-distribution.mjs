import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash, X509Certificate } from 'node:crypto'
import { once } from 'node:events'
import { cpSync, mkdirSync, readFileSync, readdirSync, symlinkSync, writeFileSync } from 'node:fs'
import { createServer as createHttpServer } from 'node:http'
import { createServer } from 'node:https'
import { networkInterfaces } from 'node:os'
import { extname, join, relative } from 'node:path'
import { chromium, expect } from '@playwright/test'
import { photoFrame, writeCamera } from './fake-camera.ts'
import { siteHeaders } from './site-headers.mjs'

const [out, site] = process.argv.slice(2)
// The full Chromium build puts a socket under TMPDIR, whose path a deep scratch directory makes too long.
const browserTmp = out.startsWith('/dev/shm/') ? out : '/tmp'
const tls = { cert: readFileSync(join(out, 'cert.pem')), key: readFileSync(join(out, 'key.pem')) }
const contentTypes = new Map([
  ['.css', 'text/css'], ['.html', 'text/html'], ['.js', 'text/javascript'],
  ['.json', 'application/json'], ['.wasm', 'application/wasm'],
  ['.png', 'image/png'], ['.webmanifest', 'application/manifest+json'], ['.txt', 'text/plain'],
])
const inventory = root => new Map(readdirSync(root, { recursive: true, withFileTypes: true })
  .filter(entry => entry.isFile() && entry.name !== '_headers')
  .map(entry => {
    const file = join(entry.parentPath, entry.name)
    const path = relative(root, file)
    return [path === 'index.html' ? '/' : '/' + path, contentTypes.get(extname(file))]
  }))
const next = join(out, 'release')
const headersOnly = join(out, 'headers')
const recovery = join(out, 'recovery')
const releases = new Map([site, next, headersOnly, recovery].map(root => [root, inventory(root)]))
const assets = releases.get(site)
const policies = new Map([...releases.keys()].map(root => [root, siteHeaders(join(root, '_headers'))]))
const web = join(import.meta.dirname, '..')
const languageScript = (files, tag) => [...files.keys()].find(path => new RegExp(`^/assets/texts-${tag}-[\\w-]+\\.js$`).test(path))

// Until the real translations land, build two distinguishable catalogues from
// a copy of the production source under the test's temporary directory. The
// normal dist and source tree never contain these fixtures.
function languageRelease() {
  const messages = new Map()
  const fixtures = new Map([
    ['de', { 'hosts.title': 'Test: Gastgeber', 'hosts.connect': 'Test: Verbinden' }],
    ['tr', { 'hosts.title': 'Test: Sunucular', 'hosts.connect': 'Test: Bağlan' }],
  ])
  const english = JSON.parse(readFileSync(join(web, '../design/texts/en.json')))
  let root = site
  for (const [tag, overrides] of fixtures) {
    if (languageScript(assets, tag)) {
      messages.set(tag, JSON.parse(readFileSync(join(web, `../design/texts/${tag}.json`))))
    } else {
      messages.set(tag, { ...english, ...overrides })
      root = join(out, 'languages/build/web')
    }
  }
  if (root !== site) {
    const fixture = join(out, 'languages')
    const copy = join(fixture, 'web')
    mkdirSync(copy, { recursive: true })
    for (const path of ['src', 'core', 'public', 'deploy', 'package.json', 'index.html', 'vite.config.ts', 'receiver-version.ts']) {
      cpSync(join(web, path), join(copy, path), { recursive: true })
    }
    symlinkSync(join(web, 'node_modules'), join(copy, 'node_modules'), 'dir')
    for (const [tag, catalogue] of messages) {
      if (!languageScript(assets, tag)) {
        writeFileSync(join(copy, `src/texts/texts-${tag}.ts`), `export default ${JSON.stringify(catalogue)}\n`)
      }
    }
    execFileSync(process.execPath, [join(web, 'node_modules/vite/bin/vite.js'), 'build'], { cwd: copy, stdio: 'inherit' })
    mkdirSync(join(fixture, 'scripts'))
    cpSync(join(web, '../scripts/prepare-web.py'), join(fixture, 'scripts/prepare-web.py'))
    execFileSync('python3', [join(fixture, 'scripts/prepare-web.py')], { stdio: 'inherit' })
    releases.set(root, inventory(root))
    policies.set(root, siteHeaders(join(root, '_headers')))
  }
  return { root, messages }
}
const siteRequests = []
const icon = '/icons/icon-512.png'
let stalledIcon
let corruptPath
let unavailable = false
let current = site
const offerPath = '/client/session/offer.json?minor=1&lang=en'
const controlPath = '/client/session/control'
const offer = JSON.stringify({
  sessionVersion: 1, gameId: 'example', streamVersions: [24], autoSeat: true, hostLobby: false,
  layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }],
    fallback: 'Live view required', requires: ['stream'] }],
})
const legacyWorker = `
  self.addEventListener('fetch', event => {
    if (event.request.mode === 'navigate') {
      event.respondWith(new Response('Legacy cached entry', { headers: { 'Content-Type': 'text/html' } }))
    }
  })
`

const servers = []
async function listen(handler) {
  const server = createServer(tls, handler)
  servers.push(server)
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  return [server, 'https://127.0.0.1:' + server.address().port]
}

function checkPolicy(headers, path) {
  assert.equal(headers['referrer-policy'], 'no-referrer', path)
  assert.equal(headers['x-content-type-options'], 'nosniff', path)
  assert.equal(headers['cache-control'], 'no-cache', path)
  assert.equal(headers['permissions-policy'], 'camera=(self)', path)
  const csp = headers['content-security-policy']?.split(';').map(directive => directive.trim())
  for (const directive of ["default-src 'self'", "script-src 'self' 'wasm-unsafe-eval'",
    "worker-src 'self' blob:", "connect-src 'self' https: wss: http: ws:", "media-src 'self' blob:", "img-src 'self' blob:",
    "object-src 'none'", "base-uri 'none'", "frame-ancestors 'none'", "form-action 'none'"]) {
    assert(csp?.includes(directive), path + ' is missing CSP directive ' + directive)
  }
}

async function verifyAssets(page) {
  const [redirect] = await Promise.all([
    page.waitForResponse(new URL('/index.html', page.url()).href),
    page.evaluate(async () => { await fetch('/index.html', { redirect: 'manual' }) }),
  ])
  assert.equal(redirect.status(), 308)
  assert.equal(await redirect.headerValue('location'), '/')
  for (const [path, type] of assets) {
    assert(type, 'Unexpected staged file ' + path)
  }
  const resources = await page.evaluate(async paths => Promise.all(paths.map(async path => {
    const response = await fetch(path)
    return { path, status: response.status, headers: Object.fromEntries(response.headers),
      bytes: (await response.arrayBuffer()).byteLength }
  })), [...assets.keys(), '/assets/missing.wasm', '/old-worker.js'])
  for (const { path, status, headers, bytes } of resources) {
    checkPolicy(headers, path)
    const type = assets.get(path)
    if (type) {
      assert.equal(status, 200, path)
      assert.equal(headers['content-type'], type, path)
      assert(bytes > 0, path + ' is empty')
    } else {
      assert.equal(status, 404, path)
    }
  }
}

async function verifyEntry(browser, mode, origin, hostOrigin, hostTraffic) {
  const context = await browser.newContext()
  context.setDefaultTimeout(10000)
  try {
    let legacy
    if (mode === 'returning') {
      legacy = await context.newPage()
      await legacy.goto(hostOrigin)
      await legacy.evaluate(async () => {
        await navigator.serviceWorker.register('/sw.js')
        await navigator.serviceWorker.ready
      })
      assert((await legacy.reload()).fromServiceWorker(), 'Legacy entry must be controlled')
      await expect(legacy.locator('body')).toHaveText('Legacy cached entry')
    }
    hostTraffic.length = 0
    // Chromium also rechecks a worker script shortly after a controlled load. Force
    // that request here so its timing cannot decide the result.
    await legacy?.evaluate(async () => { await (await navigator.serviceWorker.getRegistration()).update() })
    const requests = [], sockets = [], errors = []
    context.on('request', request => requests.push([request.url(), request.resourceType()]))
    const qrLink = origin + '/#host=' + hostOrigin
    const remote = () => requests.filter(([url]) => new URL(url).origin !== origin)
    const assertOfferOnly = () => assert.deepEqual(remote(), [[hostOrigin + offerPath, 'fetch']])

    async function openQrLink(fromWorker) {
      const expectedRequests = remote().length
      const expectedSockets = sockets.length
      const page = await context.newPage()
      page.on('websocket', socket => sockets.push(socket.url()))
      page.on('pageerror', error => errors.push(error.message))
      const response = await page.goto(qrLink)
      assert.equal(response.status(), 200)
      assert.equal(response.fromServiceWorker(), fromWorker)
      checkPolicy(await response.allHeaders(), '/')
      const address = page.getByLabel('Host address')
      await expect(address).toHaveValue(hostOrigin)
      await expect(address).toBeEditable()
      await expect(page).toHaveURL(origin + '/')
      await expect(page.getByRole('button', { name: 'Connect', exact: true })).toBeVisible()
      await page.waitForFunction(() => !!navigator.serviceWorker.controller)
      assert.deepEqual(await page.evaluate(async () => {
        const { active, scope, updateViaCache } = await navigator.serviceWorker.ready
        if (active.state !== 'activated') {
          await new Promise(resolve => active.addEventListener('statechange', resolve, { once: true }))
        }
        return { controlled: navigator.serviceWorker.controller === active, scope, updateViaCache }
      }), { controlled: true, scope: origin + '/', updateViaCache: 'none' })
      assert.equal(await page.getByRole('status').textContent(), '')
      assert.equal(remote().length, expectedRequests, 'Opening the link must not fetch from a host')
      assert.equal(sockets.length, expectedSockets, 'Opening the link must not open a socket')
      return page
    }

    const page = await openQrLink(false)
    const button = name => page.getByRole('button', { name, exact: true })
    if (mode === 'clean') {
      await verifyAssets(page)
      const cdp = await context.newCDPSession(page)
      const manifest = await cdp.send('Page.getAppManifest')
      assert.equal(manifest.url, origin + '/manifest.webmanifest')
      assert.deepEqual(manifest.errors, [])
      assert.deepEqual(JSON.parse(manifest.data), JSON.parse(readFileSync(join(site, 'manifest.webmanifest'))))
      assert.deepEqual((await cdp.send('Page.getInstallabilityErrors')).installabilityErrors, [])
      await cdp.detach()
    }
    await expect(page.getByLabel('Player name')).toBeHidden()
    assert.equal(await page.getByRole('status').textContent(), '')
    assert.deepEqual(remote(), [])
    assert.deepEqual(sockets, [])
    assert.deepEqual(hostTraffic, [])
    await button('Connect').click()
    await expect(page.locator('h1')).toHaveText('Choose a player')
    await expect(button('Join')).toBeVisible()
    assertOfferOnly()
    assert.deepEqual(sockets, [])
    assert.deepEqual(hostTraffic, ['GET ' + offerPath])

    // Refuse the control upgrade after recording it. A stream is not needed to test Join.
    await page.getByLabel('Player name').fill('Alex')
    await button('Join').click()
    await expect(page.getByRole('status')).toHaveText('Session ended. Check the host and try again.')
    assert.deepEqual(sockets, [hostOrigin.replace('https:', 'wss:') + controlPath])
    await page.close()
    await openQrLink(true)
    assertOfferOnly()
    assert.deepEqual(hostTraffic, ['GET ' + offerPath, 'UPGRADE ' + controlPath])
    assert.deepEqual(errors, [])
    if (legacy) assert((await legacy.reload()).fromServiceWorker(), 'Legacy worker must still control its origin')
    console.log(`Distribution ${mode}: 2 QR opens, 1 confirmed offer fetch, 1 confirmed control attempt, 0 host script requests`)
  } finally {
    await context.close()
  }
}

// A new browser requests only the selected language script even though the
// Website worker installs all languages for a later offline start.
async function verifyLanguage(launch, origin) {
  const { root, messages } = languageRelease()
  const files = releases.get(root)
  const profile = join(out, 'language-profile')
  const options = { ...launch, channel: 'chromium', locale: 'tr-TR', env: { ...process.env, TMPDIR: browserTmp } }
  async function check(page, language) {
    const catalogue = messages.get(language)
    await expect(page.locator('html')).toHaveAttribute('lang', language)
    await expect(page.locator('h1')).toHaveText(catalogue['hosts.title'])
    await expect(page.getByRole('button', { name: catalogue['hosts.connect'], exact: true })).toBeVisible()
    const scripts = await page.evaluate(() => [...new Set(performance.getEntriesByType('resource')
      .map(entry => new URL(entry.name).pathname).filter(path => /\/assets\/texts-[\w-]+\.js$/.test(path)))])
    assert(languageScript(files, language), `Missing script for ${language}`)
    assert.deepEqual(scripts, [languageScript(files, language)])
  }
  current = root
  try {
    const install = await chromium.launchPersistentContext(profile, options)
    try {
      const first = install.pages()[0]
      assert(!(await first.goto(origin + '/?lang=de')).fromServiceWorker())
      await check(first, 'de')
      await first.waitForFunction(() => !!navigator.serviceWorker.controller)
      await verifyCache(first, root)
    } finally {
      await install.close()
    }
    const offline = await chromium.launchPersistentContext(profile, options)
    try {
      await offline.setOffline(true)
      const page = offline.pages()[0]
      assert((await page.goto(origin + '/?lang=de')).fromServiceWorker())
      await check(page, 'de')
      // The other catalogue was cached at installation, never loaded by the
      // first page. It must be available when the preferred language changes.
      assert((await page.goto(origin)).fromServiceWorker())
      await check(page, 'tr')
    } finally {
      await offline.close()
    }
    console.log('Distribution language: de first load, de and tr offline in a new browser process, one language script per page')
  } finally {
    current = site
  }
}

async function verifyLocalHost(options, origin) {
  const lan = Object.values(networkInterfaces()).flat().find(entry =>
    !entry.internal && entry.family === 'IPv4' && /^(10|192\.168|172\.(1[6-9]|2\d|3[01])|169\.254)\./.test(entry.address))
  assert(lan, 'The local network check needs a private non-loopback IPv4 address on this machine.')
  let requests = 0
  const fixture = createHttpServer((request, response) => {
    requests++
    if (request.method !== 'GET' || request.url !== offerPath || request.headers.origin !== origin) {
      response.writeHead(403).end()
      return
    }
    response.writeHead(200, { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': origin }).end(offer)
  })
  servers.push(fixture)
  fixture.listen(0, lan.address)
  await once(fixture, 'listening')
  const address = lan.address + ':' + fixture.address().port

  // Only classify the HTTPS site as public. The HTTP target is a real local interface.
  const browser = await chromium.launch({ ...options, args: [
    ...options.args, '--ip-address-space-overrides=' + new URL(origin).host + '=public',
  ] })
  try {
    for (const grant of [false, true]) {
      const context = await browser.newContext()
      if (grant) await context.grantPermissions(['local-network-access'], { origin })
      const page = await context.newPage()
      const response = await page.goto(origin + '/#host=http://' + address)
      assert.equal(response.fromServiceWorker(), false)
      await expect(page.getByLabel('Host address')).toHaveValue('http://' + address)
      assert.equal(requests, 0)
      const check = page.getByRole('button', { name: 'Connect', exact: true })
      const join = page.getByRole('button', { name: 'Join', exact: true })
      await check.click()
      if (!grant) {
        await expect(page.getByRole('status')).toContainText('The game may be out of reach')
        await expect(join).toBeHidden()
        assert.equal(requests, 0, 'Without permission no request should reach the HTTP fixture')
      } else {
        await expect(join).toBeVisible()
        await expect(page.getByText('Unencrypted local connection')).toBeVisible()
        assert.equal(requests, 1)
        await page.evaluate(async () => { await navigator.serviceWorker.ready })
        assert((await page.reload()).fromServiceWorker(), 'The cached client must also reach the HTTP host')
        await page.getByLabel('Host address').fill(address)
        await check.click()
        await expect(join).toBeVisible()
        await expect(page.getByText('Unencrypted local connection')).toBeVisible()
        assert.equal(requests, 2)
      }
      await context.close()
    }
    console.log('Local HTTP: 0 requests without permission, 1 offer each from network and worker-served pages with permission')
  } finally {
    await browser.close()
    fixture.close()
  }
}

async function verifyCache(page, release) {
  const expected = [...releases.get(release).keys()]
    .filter(path => path !== '/sw.js').map(path => new URL(path, page.url()).href).sort()
  const stored = await page.evaluate(async () => {
    const entries = []
    for (const name of await caches.keys()) {
      const cache = await caches.open(name)
      entries.push({ name, urls: (await cache.keys()).map(request => request.url).sort() })
    }
    return entries
  })
  assert.equal(stored.length, 1, 'Only the active app cache should remain')
  assert.match(stored[0].name, /^couch-client-site-[0-9a-f]{64}$/)
  assert.deepEqual(stored[0].urls, expected, 'Cache must contain exactly the staged app files')
}

async function installApp(page, origin) {
  await page.goto(origin)
  await page.evaluate(async () => { await navigator.serviceWorker.ready })
  assert((await page.reload()).fromServiceWorker())
  await expect(page.getByRole('button', { name: 'Update' })).toBeHidden()
}

async function verifyFailedUpdate(browser, origin) {
  const page = await browser.newPage()
  try {
    await installApp(page, origin)
    current = next
    corruptPath = '/'
    const state = await page.evaluate(async () => {
      const registration = await navigator.serviceWorker.ready
      const result = new Promise(resolve => {
        registration.addEventListener('updatefound', () => {
          const worker = registration.installing
          worker.addEventListener('statechange', () => {
            if (worker.state !== 'installing') resolve(worker.state)
          })
        }, { once: true })
      })
      await registration.update()
      return result
    })
    assert.equal(state, 'redundant', 'An update with a mismatched file must fail installation')
    await verifyCache(page, site)
    assert((await page.reload()).fromServiceWorker())
    await expect(page).toHaveTitle('Couch Client')
    await expect(page.getByRole('button', { name: 'Update' })).toBeHidden()
    console.log('Failed update: rejected mismatched bytes and reloaded the original cached app')
  } finally {
    await page.context().close()
    corruptPath = undefined
    current = site
  }
}

async function captureHosts(page) {
  await expect(page.locator('#saved-hosts li')).toHaveCount(3)
  const directory = join(import.meta.dirname, '../../artifacts/web')
  mkdirSync(directory, { recursive: true })
  const cdp = await page.context().newCDPSession(page)
  for (const [name, width, height, deviceScaleFactor] of [
    ['desktop', 1280, 720, 1], ['phone-landscape', 889, 400, 2.7], ['phone-portrait', 400, 889, 2.7],
  ]) {
    await cdp.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor, mobile: deviceScaleFactor > 1 })
    const entry = page.locator('.entry')
    await entry.evaluate(element => { element.scrollTop = 0 })
    async function capture(suffix) {
      const { data } = await cdp.send('Page.captureScreenshot')
      const png = Buffer.from(data, 'base64')
      writeFileSync(join(directory, 'hosts-update-' + name + suffix + '.png'), png)
      assert.equal(png.readUInt32BE(16), Math.round(width * deviceScaleFactor))
      assert.equal(png.readUInt32BE(20), Math.round(height * deviceScaleFactor))
    }
    const scrolls = await entry.evaluate(element => element.scrollHeight > element.clientHeight)
    if (scrolls) {
      await capture('')
      await entry.evaluate(element => { element.scrollTop = element.scrollHeight })
    }
    await expect(page.locator('#saved-hosts')).toBeInViewport({ ratio: 1 })
    await expect(page.locator('#update')).toBeInViewport({ ratio: 1 })
    await capture(scrolls ? '-scrolled' : '')
  }
  await cdp.send('Emulation.clearDeviceMetricsOverride')
  await cdp.detach()
}

async function verifyUpdates(browser, origin) {
  const context = await browser.newContext()
  try {
    // Neither tab requests its receiver until the second release is waiting.
    const navigations = [], receiverRequests = []
    async function openTab(page, fromWorker) {
      page.on('request', request => {
        if (request.isNavigationRequest()) navigations.push(request.url())
        if (new URL(request.url()).pathname.startsWith('/receiver/')) receiverRequests.push(request.url())
      })
      const { response, entry } = await openRelease(page, origin)
      assert.equal(response.fromServiceWorker(), fromWorker)
      return entry
    }
    const other = await context.newPage()
    const firstEntry = await openTab(other, false)
    await other.evaluate(async () => {
      await navigator.serviceWorker.ready
      const hosts = ['lounge', 'office', 'studio'].map((name, lastUse) => ({
        origin: 'https://' + name + '.example:13337', lastUse,
      }))
      localStorage.setItem('couch-client.saved-hosts', JSON.stringify(hosts))
    })
    const page = await context.newPage()
    const secondEntry = await openTab(page, true)
    const update = page.getByRole('button', { name: 'Update', exact: true })
    async function offerUpdate(release) {
      current = release
      await page.evaluate(async () => { await (await navigator.serviceWorker.ready).update() })
      await expect(update).toBeVisible()
    }
    async function applyUpdate(title, controlled = true) {
      const [response] = await Promise.all([
        page.waitForResponse(response => response.request().isNavigationRequest()),
        update.click(),
      ])
      assert.equal(response.fromServiceWorker(), controlled)
      await expect(page).toHaveTitle(title)
      await page.waitForLoadState()
      await expect(page.locator('#saved-hosts li')).toHaveCount(3)
      await expect(update).toBeHidden()
      return response
    }
    await offerUpdate(next)
    await captureHosts(page)
    await update.click()
    await expect(page.locator('#update-message')).toHaveText('Close the other Couch Client windows and try again.')
    await expect(page).toHaveTitle('Couch Client')
    await expect(other).toHaveTitle('Couch Client')
    assert.deepEqual(navigations, [origin + '/', origin + '/'], 'Activation must not reload open tabs')
    assert.deepEqual(receiverRequests, [], 'Both receivers must be cold before the update')
    await verifyReceiver(other, firstEntry, site)
    await verifyReceiver(page, secondEntry, site)
    assert(await page.evaluate(async () => !!(await navigator.serviceWorker.ready).waiting))
    console.log('Waiting update: both open tabs loaded the original receiver for the first time')
    await other.close()
    const upgraded = await applyUpdate('Next release')
    assert.equal(await upgraded.headerValue('x-release'), null)
    await verifyCache(page, next)
    console.log('Update: refused with two tabs, then activated and reloaded the new release')

    await offerUpdate(headersOnly)
    const updated = await applyUpdate('Next release')
    assert.equal(await updated.headerValue('x-release'), 'updated')
    await verifyCache(page, headersOnly)
    console.log('Header-only update: cached page uses the new response headers')

    await offerUpdate(site)
    await applyUpdate('Couch Client')
    await verifyCache(page, site)
    console.log('Rollback: restored the original release and retired the newer cache')

    await page.evaluate(async () => { await caches.open('unrelated') })
    await offerUpdate(recovery)
    await applyUpdate('Next release', false)
    assert.deepEqual(await page.evaluate(() => caches.keys()), ['unrelated'])
    // The network entry registers the recovery worker once more on startup.
    // Wait for that activation to finish before checking its unregister call.
    assert.equal(await page.evaluate(async () => {
      const registration = await navigator.serviceWorker.getRegistration()
      const worker = registration?.installing ?? registration?.waiting ?? registration?.active
      if (worker && worker.state !== 'activated' && worker.state !== 'redundant') {
        await new Promise(resolve => worker.addEventListener('statechange', () => {
          if (worker.state === 'activated' || worker.state === 'redundant') resolve()
        }))
      }
      return (await navigator.serviceWorker.getRegistrations()).length
    }), 0)
    console.log('Recovery: unregistered and removed only the app cache')
  } finally {
    await context.close()
    current = site
  }
}

async function openRelease(page, origin) {
  const [entry, response] = await Promise.all([
    page.waitForResponse(response => /^\/assets\/index-[\w-]+\.js$/.test(new URL(response.url()).pathname)),
    page.goto(origin),
  ])
  assert.equal(entry.url(), await page.locator('script[type=module]').evaluate(script => script.src))
  return { response, entry }
}

async function verifyReceiver(page, entry, release) {
  // Use the receiver directory referenced by the running entry, even while
  // the previous service worker still controls the page.
  const urls = [...releases.get(release).keys()].filter(path => path.startsWith('/receiver/')).sort()
  assert.equal(urls.length, 5)
  assert(entry?.ok(), 'Missing entry module response')
  const [base] = (await entry.text()).match(/\/receiver\/[0-9a-f]{64}\//) ?? []
  assert(base, 'Entry must reference a versioned receiver')
  const actual = await page.evaluate(async ({ base, names }) => {
    return Promise.all(names.map(async name => {
      const response = await fetch(base + name, { cache: 'no-store' })
      if (!response.ok) throw new Error('Cannot load ' + response.url)
      const hash = await crypto.subtle.digest('SHA-256', await response.arrayBuffer())
      return [new URL(response.url).pathname, new Uint8Array(hash).toHex()]
    }))
  }, { base, names: urls.map(url => url.split('/').at(-1)) })
  const expected = urls.map(path => [path, createHash('sha256').update(readFileSync(join(release, path))).digest('hex')])
  assert.deepEqual(actual, expected, 'Each page must load every receiver file from its own release')
}

async function verifyEviction(browser, origin, hostOrigin, release) {
  const page = await browser.newPage()
  try {
    await installApp(page, origin)
    const [name] = await page.evaluate(() => caches.keys())
    assert(await page.evaluate(name => caches.delete(name), name))
    current = release
    const { response, entry } = await openRelease(page, origin)
    assert(response.ok() && response.fromServiceWorker())
    await expect(page).toHaveTitle(release === site ? 'Couch Client' : 'Next release')
    await page.getByLabel('Host address').fill(hostOrigin)
    await page.getByRole('button', { name: 'Connect' }).click()
    await expect(page.locator('h1')).toHaveText('Choose a player')
    if (release === next) {
      await page.getByRole('button', { name: 'Cancel', exact: true }).click()
      await expect(page.getByRole('button', { name: 'Update' })).toBeVisible()
    }
    await verifyReceiver(page, entry, release)
    assert.equal(await page.evaluate(name => caches.has(name), name), false, 'Fetch recreated an evicted cache')
    console.log('Eviction: checked the host and loaded the ' + (release === site ? 'same' : 'new') + ' receiver')
  } finally {
    await page.context().close()
    current = site
  }
}

async function verifyStalledRequest(browser, origin) {
  const context = await browser.newContext()
  const started = Promise.withResolvers()
  const resume = Promise.withResolvers()
  try {
    const page = await context.newPage()
    await installApp(page, origin)
    stalledIcon = { started, resume }
    await page.evaluate(async path => {
      const cache = await caches.open((await caches.keys())[0])
      if (!await cache.delete(path)) throw Error('Expected cached icon')
      window.iconRequest = fetch(path).then(response => response.status)
    }, icon)
    await started.promise
    const other = await context.newPage()
    siteRequests.length = 0
    const response = await other.goto(origin + '/?pending', { timeout: 10000 })
    assert(response.fromServiceWorker())
    assert(!siteRequests.includes('/?pending'), 'The worker must serve the cached page')
    await expect(other.getByLabel('Host address')).toBeEditable()
    resume.resolve()
    assert.equal(await page.evaluate(() => window.iconRequest), 200)
    console.log('Stalled request: cached hosts screen opened before the icon response')
  } finally {
    resume.resolve()
    stalledIcon = undefined
    await context.close()
  }
}

async function verifyLookupFailure(browser, origin) {
  const page = await browser.newPage()
  try {
    await installApp(page, origin)
    const [worker] = page.context().serviceWorkers()
    await worker.evaluate(() => {
      caches.match = async () => { throw Error('Cache lookup failed') }
    })
    siteRequests.length = 0
    const response = await page.goto(origin + '/?lookup')
    assert(response.ok() && response.fromServiceWorker())
    assert(siteRequests.includes('/?lookup'), 'The network page must keep the query')
    const entry = await page.locator('script[type=module]').getAttribute('src')
    assert(siteRequests.includes(entry), 'The entry must come from the network')
    await expect(page.getByLabel('Host address')).toBeEditable()
    corruptPath = icon
    assert(await page.evaluate(path => fetch(path).then(() => false, () => true), icon),
      'A network file with the wrong digest must fail')
    console.log('Cache error: fetched the page and entry from the site and rejected a mismatched icon')
  } finally {
    corruptPath = undefined
    await page.context().close()
  }
}

async function verifyServerError(browser, origin, hostOrigin) {
  const page = await browser.newPage()
  try {
    await installApp(page, origin)
    await page.getByLabel('Host address').fill(hostOrigin)
    await page.getByRole('button', { name: 'Connect' }).click()
    await expect(page.locator('h1')).toHaveText('Choose a player')
    unavailable = true
    const cached = await page.goto(origin + '/?anything')
    assert.equal(cached.status(), 200, 'A site error must not replace a usable cached page')
    assert(cached.fromServiceWorker())
    await page.getByRole('button', { name: hostOrigin, exact: true }).click()
    await expect(page.getByLabel('Host address')).toHaveValue(hostOrigin)

    await verifyCache(page, site)
    console.log('Server error: opened the cached hosts screen and selected a saved host during a 503')
  } finally {
    unavailable = false
    await page.context().close()
  }
}

async function verifyOffline(launch, server, origin, hostOrigin, hostTraffic) {
  // The scan needs a camera, which the headless shell does not have.
  const video = join(out, 'camera.y4m')
  writeCamera(video, photoFrame())
  const options = { ...launch, channel: 'chromium', env: { ...process.env, TMPDIR: browserTmp }, args: [...launch.args,
    '--use-fake-device-for-media-stream', '--use-file-for-fake-video-capture=' + video] }
  const profile = join(out, 'profile')
  const install = await chromium.launchPersistentContext(profile, options)
  try {
    const page = install.pages()[0]
    await installApp(page, origin)
    await page.getByLabel('Host address').fill(hostOrigin)
    await page.getByRole('button', { name: 'Connect' }).click()
    await expect(page.locator('h1')).toHaveText('Choose a player')
  } finally {
    await install.close()
  }

  await new Promise(resolve => server.close(resolve))
  const offline = await chromium.launchPersistentContext(profile, options)
  try {
    const page = offline.pages()[0]
    hostTraffic.length = 0
    for (const path of ['/', '/?anything']) {
      const response = await page.goto(origin + path)
      assert(response.fromServiceWorker(), path)
      await expect(page.getByLabel('Host address')).toBeEditable()
      await expect(page.getByRole('button', { name: 'Connect' })).toBeVisible()
      // A pick in the cached client immediately checks the restored host.
      await page.getByRole('button', { name: hostOrigin, exact: true }).click()
      await expect(page.getByLabel('Host address')).toHaveValue(hostOrigin)
      await expect(page.locator('h1')).toHaveText('Choose a player')
      assert.deepEqual(hostTraffic, ['GET ' + offerPath])
      hostTraffic.length = 0
    }
    assert((await page.goto(origin + '/#host=' + hostOrigin)).fromServiceWorker())
    await expect(page).toHaveURL(origin + '/')
    await expect(page.getByLabel('Host address')).toHaveValue(hostOrigin)
    assert.deepEqual(hostTraffic, [])
    const [response] = await Promise.all([
      page.waitForResponse(hostOrigin + offerPath),
      page.getByRole('button', { name: 'Connect' }).click(),
    ])
    assert.equal(response.fromServiceWorker(), false)
    await expect(page.locator('h1')).toHaveText('Choose a player')
    assert.deepEqual(hostTraffic, ['GET ' + offerPath])
    await page.getByRole('button', { name: 'Cancel', exact: true }).click()
    await verifyOfflineScan(offline, page, origin)
    await verifyCache(page, site)
    console.log('Offline host: saved link, explicit HTTPS offer and exact app-only cache')
    console.log('Offline restart: / and /?anything loaded in a new browser process with the site stopped')
  } finally {
    await offline.close()
  }
}

// The scanner and its decoder were never opened while the site was up.
async function verifyOfflineScan(context, page, origin) {
  const scanned = 'http://192.168.0.1'
  const requests = [], blocked = []
  await context.grantPermissions(['camera', 'local-network-access'], { origin })
  await context.route(scanned + '/**', route => {
    requests.push(route.request().url())
    return route.fulfill({ contentType: 'application/json', headers: { 'Access-Control-Allow-Origin': origin }, body: offer })
  })
  page.on('console', message => { if (/Content.Security.Policy|Permissions.Policy/i.test(message.text())) blocked.push(message.text()) })
  await page.getByLabel('Host address').fill('')
  await page.getByRole('button', { name: 'Scan QR code', exact: true }).click()
  await expect(page.getByLabel('Host address')).toHaveValue(scanned)
  await expect(page.locator('h1')).toHaveText('Choose a player')
  await expect(page.getByRole('dialog')).toBeHidden()
  await expect(page.getByText('Unencrypted local connection')).toBeVisible()
  assert.deepEqual(requests, [scanned + offerPath])
  assert.deepEqual(blocked, [])
  console.log('Offline scan: read the photographed code with the cached decoder under the site policy')
}

let browser
try {
  const [server, origin] = await listen(async (request, response) => {
    siteRequests.push(request.url)
    const policy = policies.get(current)
    if (unavailable) {
      response.writeHead(503, { ...policy, 'Content-Type': 'text/plain' }).end('Unavailable')
      return
    }
    const path = new URL(request.url, 'https://localhost').pathname
    if (path === '/index.html') {
      response.writeHead(308, { Location: '/' }).end()
      return
    }
    if (path === icon && stalledIcon) {
      stalledIcon.started.resolve()
      await stalledIcon.resume.promise
    }
    const type = releases.get(current).get(path)
    if (!type) {
      response.writeHead(404, policy).end()
      return
    }
    const file = join(current, path === '/' ? 'index.html' : path)
    const body = path === corruptPath ? 'Incomplete release' : readFileSync(file)
    response.writeHead(200, { ...policy, 'Content-Type': type }).end(body)
  })
  const hostTraffic = []
  const [host, hostOrigin] = await listen((request, response) => {
    // Only the host's own origin can update its worker. The browser sets this header.
    if (request.url !== '/sw.js' || request.headers['service-worker'] !== 'script')
      hostTraffic.push(request.method + ' ' + request.url)
    switch (request.url) {
      case '/':
        response.writeHead(200, { 'Content-Type': 'text/html' }).end('Legacy entry')
        break
      case '/sw.js':
        response.writeHead(200, { 'Content-Type': 'text/javascript' }).end(legacyWorker)
        break
      case offerPath:
        response.writeHead(200, { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': origin }).end(offer)
        break
      default:
        response.writeHead(404).end()
    }
  })
  host.on('upgrade', (request, socket) => {
    socket.on('error', () => {}) // The browser may reset the refused connection.
    hostTraffic.push('UPGRADE ' + request.url)
    socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n')
  })
  // Service worker registration needs the test certificate accepted by the browser process.
  const publicKey = new X509Certificate(tls.cert).publicKey.export({ type: 'spki', format: 'der' })
  const pin = createHash('sha256').update(publicKey).digest('base64')
  const options = { headless: true, args: ['--ignore-certificate-errors-spki-list=' + pin] }
  await verifyLocalHost(options, origin)
  browser = await chromium.launch(options)
  await verifyLanguage(options, origin)
  for (const mode of ['clean', 'returning']) await verifyEntry(browser, mode, origin, hostOrigin, hostTraffic)
  for (const release of [site, next]) await verifyEviction(browser, origin, hostOrigin, release)
  await verifyStalledRequest(browser, origin)
  await verifyLookupFailure(browser, origin)
  await verifyFailedUpdate(browser, origin)
  await verifyUpdates(browser, origin)
  await verifyServerError(browser, origin, hostOrigin)
  await verifyOffline(options, server, origin, hostOrigin, hostTraffic)
  console.log(`Distribution: 19 passed, 0 failed, 0 skipped; ${assets.size} staged files and 2 missing paths checked`)
} finally {
  await browser?.close()
  await Promise.all(servers.filter(server => server.listening).map(server => new Promise(resolve => server.close(resolve))))
}
