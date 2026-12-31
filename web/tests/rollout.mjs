import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash, X509Certificate } from 'node:crypto'
import { once } from 'node:events'
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs'
import { createServer } from 'node:https'
import { extname, join, relative, resolve } from 'node:path'
import { chromium, expect } from '@playwright/test'
import { siteHeaders } from './site-headers.mjs'

const [oldDir, newDir, ...extra] = process.argv.slice(2)
if (!oldDir || !newDir || extra.length) {
  console.error('Usage: node web/tests/rollout.mjs OLD NEW')
  process.exit(2)
}

const contentTypes = new Map([
  ['.css', 'text/css'], ['.html', 'text/html'], ['.js', 'text/javascript'],
  ['.json', 'application/json'], ['.wasm', 'application/wasm'],
  ['.png', 'image/png'], ['.webmanifest', 'application/manifest+json'], ['.txt', 'text/plain'],
])
const offerPath = '/client/session/offer.json?minor=1&lang=en'
// OLD is a client from before session minors, which a rollback serves again.
const oldOfferPath = '/client/session/offer.json'
const redirectPath = '/redirected-offer.json'
const offer = JSON.stringify({
  sessionVersion: 1, gameId: 'example', streamVersions: [24], autoSeat: true, hostLobby: false,
  layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }],
    fallback: 'Live view required', requires: ['stream'] }],
})

function stagedSite(name, directory) {
  const root = resolve(directory)
  const policy = siteHeaders(join(root, '_headers'))
  assert.equal(policy['Cache-Control'], 'no-cache', `${name} must require cache revalidation`)
  const files = new Map()
  for (const entry of readdirSync(root, { recursive: true, withFileTypes: true })) {
    assert(!entry.isSymbolicLink(), `${name} contains a symlink: ${entry.name}`)
    if (!entry.isFile()) continue
    const file = join(entry.parentPath, entry.name)
    const path = '/' + relative(root, file)
    if (path === '/_headers') continue
    const type = contentTypes.get(extname(path))
    assert(type, `${name} has an unexpected file: ${path}`)
    const body = readFileSync(file)
    assert(body.length > 0, `${name} has an empty file: ${path}`)
    files.set(path, { type, body, etag: '"' + createHash('sha256').update(body).digest('hex') + '"' })
  }
  const entry = files.get('/index.html')?.body.toString().match(/\bsrc="(\/assets\/index-[\w-]+\.js)"/)?.[1]
  assert(entry && files.has(entry), `${name} is missing its hashed entry module`)
  return { name, policy, files, entry }
}

const oldSite = stagedSite('OLD', oldDir)
const newSite = stagedSite('NEW', newDir)
assert.notEqual(oldSite.entry, newSite.entry, 'OLD and NEW must have different entry modules')

const oldEntry = oldSite.files.get(oldSite.entry).body.toString()
const lazyName = oldEntry.match(/\bimport\(\s*["'`]\.\/(guest_validator-[\w-]+\.js)["'`]\s*\)/)?.[1]
const lazyPath = '/assets/' + lazyName
assert(lazyName && oldSite.files.has(lazyPath), 'OLD entry must reference its staged lazy validator')
assert(!newSite.files.has(lazyPath), 'NEW must omit the OLD validator so retention is exercised')
const lazyWasm = [...oldSite.files.keys()].find(path => /^\/assets\/guest_validator_bg-[\w-]+\.wasm$/.test(path))
assert(lazyWasm, 'OLD must contain the lazy validator Wasm')

const servers = []
const retained = new Map()
const siteTraffic = []
let active

function activate(site) {
  // Keep hashed files from any version that could still have an open tab.
  for (const [path, file] of site.files) {
    if (path.startsWith('/assets/')) {
      assert(/^\/assets\/[\w-]+-[\w-]+\.(?:css|js|wasm)$/.test(path), `Cannot retain unhashed asset ${path}`)
    } else if (path.startsWith('/receiver/')) {
      assert(/^\/receiver\/[0-9a-f]{64}\/[\w-]+\.(?:json|js|wasm)$/.test(path), `Cannot retain unversioned receiver ${path}`)
    } else continue
    const earlier = retained.get(path)
    assert(!earlier || earlier.file.body.equals(file.body), `Content changed at hashed URL ${path}`)
    retained.set(path, { file, site })
  }
  active = site
}

function serveSite(request, response) {
  const path = request.url === '/' ? '/index.html' : request.url
  const current = active.files.get(path)
  const { file, site } = current ? { file: current, site: active } : retained.get(path) ?? {}
  const validator = request.headers['if-none-match']
  const status = file ? (validator === file.etag ? 304 : 200) : 404
  siteTraffic.push({ path, validator, status, from: site?.name })
  if (!file) return response.writeHead(status, active.policy).end()
  response.writeHead(status, { ...active.policy, 'Content-Type': file.type, ETag: file.etag })
  response.end(status === 200 ? file.body : undefined)
}

async function listen(tls, handler, recordUpgrade) {
  const server = createServer(tls, handler)
  servers.push(server)
  if (recordUpgrade) server.on('upgrade', (request, socket) => {
    recordUpgrade('UPGRADE ' + request.url)
    socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n')
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  return 'https://127.0.0.1:' + server.address().port
}

function testCertificate(out) {
  const key = join(out, 'key.pem')
  const cert = join(out, 'cert.pem')
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
    '-subj', '/CN=localhost', '-addext', 'subjectAltName=IP:127.0.0.1', '-keyout', key, '-out', cert],
  { stdio: 'pipe' })
  return { key: readFileSync(key), cert: readFileSync(cert) }
}

async function verifyRollout(browser, tls) {
  activate(oldSite)
  const origin = await listen(tls, serveSite)
  const hostTraffic = [], targetTraffic = [], sockets = [], errors = []
  const cors = { 'Access-Control-Allow-Origin': origin, 'Content-Type': 'application/json' }
  const target = await listen(tls, (request, response) => {
    targetTraffic.push(request.method + ' ' + request.url)
    response.writeHead(200, cors).end(offer)
  }, upgrade => targetTraffic.push(upgrade))
  let redirectTo, servedRedirect
  const host = await listen(tls, (request, response) => {
    hostTraffic.push(request.method + ' ' + request.url)
    if (request.url === offerPath && redirectTo) {
      servedRedirect = redirectTo
      response.writeHead(307, { ...cors, Location: redirectTo }).end()
    } else if ([offerPath, oldOfferPath, redirectPath].includes(request.url)) {
      response.writeHead(200, cors).end(offer)
    } else {
      response.writeHead(404).end()
    }
  }, upgrade => hostTraffic.push(upgrade))

  const savedLink = `${origin}/#host=${host}`
  // This rehearsal exercises HTTP revalidation and cold lazy imports. The
  // distribution suite covers installed clients with worker caching enabled.
  const context = await browser.newContext({ serviceWorkers: 'block' })
  context.setDefaultTimeout(10000)
  context.on('page', page => {
    page.on('websocket', socket => sockets.push(socket.url()))
    page.on('pageerror', error => errors.push(error.message))
  })

  async function openSavedLink(site, validator, status) {
    const start = siteTraffic.length
    const hostStart = hostTraffic.length
    const remote = []
    const page = await context.newPage()
    const record = request => {
      if (new URL(request.url()).origin !== origin) remote.push(request.url())
    }
    page.on('request', record)
    const response = await page.goto(savedLink, { timeout: 10000 })
    assert(response?.ok(), `${site.name} navigation did not load`)
    assert.equal(response.fromServiceWorker(), false)
    await expect(page).toHaveURL(origin + '/')
    await expect(page.getByLabel('Host address')).toHaveValue(host)
    await expect(page.getByLabel('Host address')).toBeEditable()
    await expect(page.getByRole('button', { name: /^(Check host|Connect)$/ })).toBeVisible()
    assert.equal(await page.getByRole('status').textContent(), '')
    assert.equal(await page.locator('script[type=module]').getAttribute('src'), site.entry)
    assert.deepEqual(await response.body(), site.files.get('/index.html').body)
    for (const [header, value] of Object.entries(site.policy)) {
      assert.equal(await response.headerValue(header), value, `${site.name} ${header}`)
    }
    assert.deepEqual(siteTraffic.slice(start).filter(({ path }) => path === '/index.html'),
      [{ path: '/index.html', validator, status, from: site.name }])
    assert.deepEqual(remote, [], 'Opening a saved link contacted the host')
    assert.equal(hostTraffic.length, hostStart)
    assert.deepEqual(sockets, [])
    page.off('request', record)
    return page
  }

  const etag = site => site.files.get('/index.html').etag
  try {
    const oldTab = await openSavedLink(oldSite, undefined, 200)
    await (await openSavedLink(oldSite, etag(oldSite), 304)).close()
    console.log(`Warm cache: ${oldSite.entry}, entry HTTP 200 then 304`)

    activate(newSite)
    const newTab = await openSavedLink(newSite, etag(oldSite), 200)
    console.log(`Upgrade: ${newSite.entry}, OLD validator received HTTP 200 with NEW entry`)

    const wasFetched = path => siteTraffic.some(request => request.path === path)
    assert(!wasFetched(lazyPath) && !wasFetched(lazyWasm), 'The OLD validator must be cold before the import')
    const lazyStart = siteTraffic.length
    // Exercise the dependency recorded by OLD's entry without starting a game session.
    assert.equal(await oldTab.evaluate(async path => {
      const module = await import(path)
      await module.default()
      return typeof module.call
    }, lazyPath), 'function')
    assert.deepEqual(siteTraffic.slice(lazyStart).filter(({ path }) => [lazyPath, lazyWasm].includes(path)), [
      { path: lazyPath, validator: undefined, status: 200, from: 'OLD' },
      { path: lazyWasm, validator: undefined, status: 200, from: newSite.files.has(lazyWasm) ? 'NEW' : 'OLD' },
    ])
    console.log(`Old tab: fetched ${lazyPath} and initialized ${lazyWasm} after upgrade`)

    const receiver = [...oldSite.files.keys()].filter(path => path.startsWith('/receiver/'))
    assert.equal(receiver.length, 5)
    assert(receiver.every(path => !newSite.files.has(path)), 'Use different receiver versions to exercise retention')
    assert(receiver.every(path => !wasFetched(path)), 'The OLD receiver must be cold before the upgrade')
    for (const path of receiver) {
      const [response] = await Promise.all([
        oldTab.waitForResponse(origin + path),
        oldTab.evaluate(async path => { await (await fetch(path)).arrayBuffer() }, path),
      ])
      assert.equal(response.status(), 200, path)
      assert.deepEqual(await response.body(), oldSite.files.get(path).body, path)
    }
    console.log('Old tab: loaded all five receiver files after upgrade without a service worker')

    const expectedHostTraffic = []
    assert.deepEqual(hostTraffic, expectedHostTraffic, 'Saved links contacted the host before connecting')
    for (const [location, check] of [[host + redirectPath, 'Connect'], [target + redirectPath, 'Try again']]) {
      redirectTo = location
      servedRedirect = undefined
      const requests = []
      const record = request => {
        if (new URL(request.url()).origin !== origin) requests.push(request.url())
      }
      newTab.on('request', record)
      try {
        // The second time, the button offers the failed check again.
        await newTab.getByRole('button', { name: check, exact: true }).click()
        await expect(newTab.getByRole('button', { name: 'Try again', exact: true })).toBeVisible()
        await expect(newTab.getByRole('status')).toContainText('The game may be out of reach')
        await expect(newTab.getByRole('button', { name: 'Join', exact: true })).toHaveCount(0)
        assert.equal(servedRedirect, location)
        assert.deepEqual(requests, [host + offerPath])
        expectedHostTraffic.push('GET ' + offerPath)
        assert.deepEqual(hostTraffic, expectedHostTraffic)
        assert.deepEqual(targetTraffic, [])
        assert.deepEqual(sockets, [])
      } finally {
        newTab.off('request', record)
      }
    }
    console.log('Redirect refusal: 2 HTTP 307 offers, 0 target requests and 0 control sockets')

    activate(oldSite)
    redirectTo = undefined
    const rolledBack = await openSavedLink(oldSite, etag(newSite), 200)
    await rolledBack.getByRole('button', { name: /^(Check host|Connect)$/ }).click()
    await expect(rolledBack.getByRole('status')).toHaveText('Live view')
    await expect(rolledBack.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
    expectedHostTraffic.push('GET ' + oldOfferPath)
    assert.deepEqual(hostTraffic, expectedHostTraffic)
    assert.deepEqual(sockets, [])
    assert.deepEqual(errors, [])
    console.log(`Rollback: ${oldSite.entry}, NEW validator received HTTP 200 with OLD entry and explicit host check succeeded`)
    console.log('Rollout: 6 passed, 0 failed, 0 skipped; 4 saved-link opens and 2 redirect refusals')
  } finally {
    await context.close()
  }
}

const scratch = resolve(import.meta.dirname, '../../.local')
mkdirSync(scratch, { recursive: true })
const out = mkdtempSync(join(scratch, 'web-rollout.'))
let browser
try {
  process.env.TMPDIR = out
  const tls = testCertificate(out)
  const publicKey = new X509Certificate(tls.cert).publicKey.export({ type: 'spki', format: 'der' })
  const pin = createHash('sha256').update(publicKey).digest('base64')
  browser = await chromium.launch({ headless: true, args: ['--ignore-certificate-errors-spki-list=' + pin] })
  await verifyRollout(browser, tls)
} finally {
  try {
    await browser?.close()
    await Promise.all(servers.map(server => new Promise(resolve => server.close(resolve))))
  } finally {
    rmSync(out, { recursive: true, force: true })
  }
}
