import assert from 'node:assert/strict'
import { createHash, X509Certificate } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { chromium, expect, firefox, webkit } from '@playwright/test'
import { launch, startHub, stopFixtures } from './session-fixture.mjs'
import { serve } from './hosted-server.mjs'

const [out, rs, fixture, assembly, display] = process.argv.slice(2)
assert(display && display === process.env.DISPLAY, 'Run scripts/test-hosted-web.sh for a private display')
// Chrome also checks the worker script's certificate outside the page context.
const key = new X509Certificate(readFileSync(out + '/cert.pem')).publicKey.export({ type: 'spki', format: 'der' })
const pin = createHash('sha256').update(key).digest('base64')

async function installLegacy(context, site) {
  const old = await context.newPage()
  await old.goto(site.origin)
  await old.evaluate(async () => {
    await navigator.serviceWorker.register('/sw.js', { updateViaCache: 'none' })
  })
  await old.waitForFunction(() => !!navigator.serviceWorker.controller)
  const names = await old.evaluate(() => caches.keys())
  assert.deepEqual(names.sort(), ['couchcoop-old', 'couchcoop-static', 'unrelated'])
  // Keep the old page open. The new worker must take control without waiting for it to close.
  await old.evaluate(() => {
    navigator.serviceWorker.addEventListener('controllerchange', () => { window.replaced = true }, { once: true })
  })
  site.state.legacy = false
  return old
}

async function verifyOffline(page, site) {
  const inventory = await page.evaluate(async () => {
    const result = {}
    for (const key of await caches.keys())
      result[key] = (await (await caches.open(key)).keys()).map(request => new URL(request.url).pathname)
    return result
  })
  assert.deepEqual(inventory, { unrelated: ['/'], 'hosted-client-offline': ['/offline.html'] })
  site.state.offline = true
  await page.goto(site.origin + '/unreachable')
  await expect(page.getByRole('heading', { name: 'Host unavailable' })).toBeVisible()
  site.state.offline = false
  await page.getByRole('link', { name: 'Try again' }).click()
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeVisible()
  await expect(page.locator('meta[name=host-request]')).toHaveAttribute('content', String(site.state.pages))
}

async function confirmChoice(control, confirm) {
  // The host accepts only its latest revision. A newer grant can overtake the click.
  for (let attempt = 1; attempt <= 3; attempt++) {
    await expect(confirm).toBeEnabled()
    await control.waitForEvent('framereceived', {
      predicate: ({ payload }) => {
        const message = JSON.parse(payload)
        return message.type === 'choices' && message.actions.includes('confirm')
      },
    })
    let requestId
    const action = control.waitForEvent('framesent', {
      predicate: ({ payload }) => {
        const message = JSON.parse(payload)
        if (message.action?.id !== 'confirm') return false
        requestId = message.requestId
        return true
      },
    })
    const result = control.waitForEvent('framereceived', {
      predicate: ({ payload }) => {
        const message = JSON.parse(payload)
        return message.type === 'result' && requestId !== undefined && message.requestId === requestId
      },
    })
    const [, received] = await Promise.all([action, result, confirm.click()])
    const { outcome } = JSON.parse(received.payload)
    if (outcome === 'refused' && attempt < 3) continue
    assert.equal(outcome, 'ok')
    return
  }
}

async function exercise(context, site, host, secure) {
  const { origin, state } = site
  const old = secure && await installLegacy(context, site)
  const page = await context.newPage()
  const errors = [], joins = []
  let control
  page.on('pageerror', error => errors.push(error.message))
  page.on('websocket', ws => {
    if (!ws.url().endsWith('/control')) return
    control = ws
    ws.on('framesent', ({ payload }) => {
      const message = JSON.parse(payload)
      if (message.type === 'join') joins.push(message.layer)
    })
  })
  const button = name => page.getByRole('button', { name, exact: true })
  const gear = page.locator('.shell .settings-button')
  const confirm = page.locator('[data-action-id=confirm]')
  const player = page.getByLabel('Player name')
  async function picker(path) {
    await page.goto(origin + path)
    await expect(button('Join')).toBeVisible()
    await expect(player).toHaveValue('Alex')
    await expect(page.getByText('Join automatically')).toHaveCount(0)
    await expect(page.locator('meta[name=host-request]')).toHaveAttribute('content', String(state.pages))
  }
  async function controls() {
    await gear.click()
    await page.getByRole('tab', { name: 'Session' }).click()
  }
  async function picture(number, layer, start) {
    const receipt = host.wait(new RegExp('^session receipt ' + number + '$'))
    await Promise.all([receipt, start()])
    await expect(page.locator('canvas.stream')).toBeVisible()
    await expect(gear).toBeVisible()
    assert.equal(joins[number - 1], layer, 'Negotiated layer for picture ' + number)
  }

  try {
    await picker('/?name=Alex')
    assert.deepEqual(await page.evaluate(() => [isSecureContext, !!crypto.subtle]), [secure, secure])
    if (old) await old.waitForFunction(() => window.replaced)
    else await expect(page.getByText('Unencrypted local connection')).toBeVisible()
    await picture(1, 'B', () => button('Join').click())
    await controls()
    await confirmChoice(control, confirm)
    await button('Resume').click()
    await picture(2, 'B', () => host.command('replace'))
    await controls()
    await expect(confirm).toBeEnabled()
    await button('Leave session').click()
    await expect(button('Join')).toBeVisible()
    assert.equal(state.profiles, 2)

    state.corrupt = true
    await picker('/another/path')
    await picture(3, 'C', () => button('Join').click())
    assert.equal(state.profiles, 3)
    await controls()
    await expect(page.locator('[data-action-id]')).toHaveCount(0)
    assert.deepEqual(joins, ['B', 'B', 'C'])
    if (secure) await verifyOffline(page, site)
    else assert.equal(state.workers, 0)
    assert.deepEqual(errors, [])
  } catch (error) {
    console.error({ joins, errors, state, text: (await page.locator('body').innerText()).slice(0, 500) })
    throw error
  }
}

async function verify(engine, options, secure, hub) {
  const host = launch('mise', ['exec', '--', 'dotnet', assembly, 'session-host', out + '/cert.pem',
    out + '/key.pem', hub, out + '/evidence/live-token', 1920, 1080], {
    cwd: fixture, env: { ...process.env, COUCHCOOP_SESSION_B: '1', COUCHCOOP_SESSION_A: '0',
      COUCHCOOP_CLIENT_ORIGIN: 'https://game.local', COUCHCOOP_SESSION_HOST_BIND: '',
      GRC_LIVE_ALLOWED_ORIGINS: 'http://127.0.0.1:' + hub },
  })
  const site = await serve(out, Number((await host.wait(/^session ready (\d+)/))[1]), secure)
  console.log(engine.name(), site.origin)
  let browser
  try {
    browser = await engine.launch({ proxy: site.proxy, ...options })
    const context = await browser.newContext({ ignoreHTTPSErrors: true })
    context.setDefaultTimeout(12000)
    await exercise(context, site, host, secure)
    console.log('PASS', engine.name(), site.origin, 'B action, reconnect, wrong digest,',
      secure ? 'worker migration and offline' : 'insecure context')
  } finally {
    await browser?.close()
    site.close()
    host.command('stop')
  }
}

try {
  const hub = await startHub(out, rs, {
    // The replacement stream can open while the previous WebSocket is still closing.
    GRC_LIVE_MAX_CONNECTIONS: '2',
    // Without item metadata the first picture drops the session from B to C.
    GRC_ITEM_META: 'instance_id,mouse_filter', GRC_HC_FORMATION: 'inline',
  })
  for (const [engine, options] of [
    // Keep Chromium's SingletonSocket path short even under a deep Playwright profile directory.
    [chromium, { channel: 'chromium', env: { ...process.env, TMPDIR: '/tmp' },
      args: ['--enable-unsafe-swiftshader', '--ignore-certificate-errors-spki-list=' + pin] }],
    [firefox, { headless: false, firefoxUserPrefs: { 'webgl.force-enabled': true, 'gfx.webrender.software': true } }],
    [webkit, {}],
  ]) {
    for (const secure of [false, true]) {
      try { await verify(engine, options, secure, hub) }
      catch (error) {
        console.error('FAIL', engine.name(), secure ? 'HTTPS' : 'HTTP', error)
        process.exitCode = 1
      }
    }
  }
} finally {
  stopFixtures()
}
