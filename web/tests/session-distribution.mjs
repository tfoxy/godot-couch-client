import assert from 'node:assert/strict'
import { createHash, X509Certificate } from 'node:crypto'
import { once } from 'node:events'
import { readFileSync, readdirSync } from 'node:fs'
import { createServer } from 'node:https'
import { extname, join, relative } from 'node:path'
import { chromium, expect } from '@playwright/test'
import { siteHeaders } from './site-headers.mjs'

const [out, site] = process.argv.slice(2)
const tls = { cert: readFileSync(join(out, 'cert.pem')), key: readFileSync(join(out, 'key.pem')) }
const policy = siteHeaders(join(site, '_headers'))
const contentTypes = new Map([
  ['.css', 'text/css'], ['.html', 'text/html'], ['.js', 'text/javascript'],
  ['.json', 'application/json'], ['.wasm', 'application/wasm'],
])
const assets = new Map(readdirSync(site, { recursive: true, withFileTypes: true })
  .filter(entry => entry.isFile() && entry.name !== '_headers')
  .map(entry => {
    const file = join(entry.parentPath, entry.name)
    return ['/' + relative(site, file), contentTypes.get(extname(file))]
  }))
const offerPath = '/client/session/offer.json'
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
  const csp = headers['content-security-policy']?.split(';').map(directive => directive.trim())
  for (const directive of ["default-src 'self'", "script-src 'self' 'wasm-unsafe-eval'",
    "worker-src 'self' blob:", "connect-src 'self' https: wss:", "media-src 'self' blob:",
    "object-src 'none'", "base-uri 'none'", "frame-ancestors 'none'", "form-action 'none'"]) {
    assert(csp?.includes(directive), path + ' is missing CSP directive ' + directive)
  }
}

async function verifyAssets(page) {
  for (const [path, type] of assets) {
    assert(type, 'Unexpected staged file ' + path)
  }
  const resources = await page.evaluate(async paths => Promise.all(paths.map(async path => {
    const response = await fetch(path)
    return { path, status: response.status, headers: Object.fromEntries(response.headers),
      bytes: (await response.arrayBuffer()).byteLength }
  })), [...assets.keys(), '/assets/missing.wasm', '/sw.js'])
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
    const requests = [], sockets = [], errors = []
    context.on('request', request => requests.push([request.url(), request.resourceType()]))
    const qrLink = origin + '/#host=' + hostOrigin
    const remote = () => requests.filter(([url]) => new URL(url).origin !== origin)
    const assertOfferOnly = () => assert.deepEqual(remote(), [[hostOrigin + offerPath, 'fetch']])

    async function openQrLink(expectedRequests, expectedSockets) {
      const page = await context.newPage()
      page.on('websocket', socket => sockets.push(socket.url()))
      page.on('pageerror', error => errors.push(error.message))
      const response = await page.goto(qrLink)
      assert.equal(response.status(), 200)
      assert.equal(response.fromServiceWorker(), false)
      checkPolicy(await response.allHeaders(), '/')
      const address = page.getByLabel('Host address')
      await expect(address).toHaveValue(hostOrigin)
      await expect(address).toBeEditable()
      await expect(page).toHaveURL(origin + '/')
      await expect(page.getByRole('button', { name: 'Check host', exact: true })).toBeVisible()
      assert.deepEqual(await page.evaluate(async () => ({
        controlled: Boolean(navigator.serviceWorker.controller),
        registrations: (await navigator.serviceWorker.getRegistrations()).length,
      })), { controlled: false, registrations: 0 })
      assert.equal(await page.getByRole('status').textContent(), '')
      assert.equal(remote().length, expectedRequests, 'Opening the link must not fetch from a host')
      assert.equal(sockets.length, expectedSockets, 'Opening the link must not open a socket')
      return page
    }

    const page = await openQrLink(0, 0)
    const button = name => page.getByRole('button', { name, exact: true })
    if (mode === 'clean') await verifyAssets(page)
    await page.getByLabel('Player name').fill('Alex')
    assert.equal(await page.getByRole('status').textContent(), '')
    assert.deepEqual(remote(), [])
    assert.deepEqual(sockets, [])
    assert.deepEqual(hostTraffic, [])
    await button('Check host').click()
    await expect(page.getByRole('status')).toHaveText('Live view')
    await expect(button('Join')).toBeVisible()
    assertOfferOnly()
    assert.deepEqual(sockets, [])
    assert.deepEqual(hostTraffic, ['GET ' + offerPath])

    // Refuse the control upgrade after recording it. A stream is not needed to test Join.
    await button('Join').click()
    await expect(page.getByRole('status')).toHaveText('Session ended. Check the host and try again.')
    assert.deepEqual(sockets, [hostOrigin.replace('https:', 'wss:') + controlPath])
    await page.close()
    await openQrLink(1, 1)
    assertOfferOnly()
    assert.deepEqual(hostTraffic, ['GET ' + offerPath, 'UPGRADE ' + controlPath])
    assert.deepEqual(errors, [])
    if (legacy) assert((await legacy.reload()).fromServiceWorker(), 'Legacy worker must still control its origin')
    console.log(`Distribution ${mode}: 2 QR opens, 1 confirmed offer fetch, 1 confirmed control attempt, 0 host script requests`)
  } finally {
    await context.close()
  }
}

let browser
try {
  const [, origin] = await listen((request, response) => {
    const path = request.url === '/' ? '/index.html' : request.url
    const type = assets.get(path)
    if (!type) {
      response.writeHead(404, policy).end()
      return
    }
    response.writeHead(200, { ...policy, 'Content-Type': type }).end(readFileSync(join(site, path)))
  })
  const hostTraffic = []
  const [host, hostOrigin] = await listen((request, response) => {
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
    hostTraffic.push('UPGRADE ' + request.url)
    socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n')
  })
  // Service worker registration needs the test certificate accepted by the browser process.
  const publicKey = new X509Certificate(tls.cert).publicKey.export({ type: 'spki', format: 'der' })
  const pin = createHash('sha256').update(publicKey).digest('base64')
  browser = await chromium.launch({ headless: true, args: ['--ignore-certificate-errors-spki-list=' + pin] })
  for (const mode of ['clean', 'returning']) await verifyEntry(browser, mode, origin, hostOrigin, hostTraffic)
  console.log(`Distribution: 2 passed, 0 failed, 0 skipped; ${assets.size} staged files and 2 missing paths checked`)
} finally {
  await browser?.close()
  await Promise.all(servers.map(server => new Promise(resolve => server.close(resolve))))
}
