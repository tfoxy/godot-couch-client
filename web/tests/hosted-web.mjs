import assert from 'node:assert/strict'
import { createHash, X509Certificate } from 'node:crypto'
import { mkdirSync, readFileSync } from 'node:fs'
import { chromium, devices, expect, firefox, webkit } from '@playwright/test'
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

async function exercise(context, site, host, secure, engine) {
  const { origin, state } = site
  const old = secure && await installLegacy(context, site)
  const page = await context.newPage()
  const errors = [], joins = []
  const hint = page.locator('.secure-hint')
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
    if (secure) await expect(hint).toHaveCount(0)
    else if (engine === 'webkit') {
      await expect(hint).toContainText(site.address)
      await expect(hint.locator('a')).toHaveCount(0)
      await expect(hint).not.toContainText('your router blocks it')
      await expect(hint.locator('.copy-instruction')).toHaveText('Often much faster over HTTPS. Paste this into the address bar:')
      await hint.getByRole('button', { name: 'Copy' }).click()
      assert.equal(await page.evaluate(() => getSelection()?.toString()), site.address)
      // The same probe is reused on opening Settings and throughout reconnects.
      await page.locator('.entry-gear').click()
      await expect(page.locator('#settings-panel .secure-hint')).toContainText(site.address)
      await expect(page.locator('#settings-panel .secure-hint a')).toHaveCount(0)
      await page.getByRole('tab', { name: 'Display' }).click()
      const viewport = page.viewportSize()
      await page.setViewportSize({ width: 844, height: 220 })
      await page.locator('[data-group="display"]').getByRole('button', { name: 'Show me how' }).click()
      const steps = page.locator('.install-dialog[open]')
      await expect(steps.locator('.install-note')).toHaveText(
        'The icon opens this PC’s game only. You enter your name once more there. If the PC’s address changes, add it again.')
      await page.evaluate(() => new Promise(resolve =>
        requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(resolve)))))
      assert.deepEqual(await steps.evaluate(dialog => {
        const first = dialog.querySelector('li').getBoundingClientRect()
        const close = dialog.querySelector('.install-close').getBoundingClientRect()
        return { scroll: dialog.scrollTop, firstVisible: first.top >= dialog.getBoundingClientRect().top && first.bottom <= close.top }
      }), { scroll: 0, firstVisible: true })
      await expect(steps.locator('.install-close')).toBeFocused()
      await steps.locator('.install-close').click()
      await page.setViewportSize(viewport)
      await page.locator('.panel-resume').click()
      assert.equal(state.probes, 1)
    }
    await picture(1, 'B', () => button('Join').click())
    await controls()
    if (secure) await expect(hint).toHaveCount(0)
    else if (engine === 'webkit') {
      await expect(page.locator('#settings-panel .secure-hint')).toContainText(site.address)
      assert.equal(state.probes, 1)
    }
    await confirmChoice(control, confirm)
    await button('Resume').click()
    await picture(2, 'B', () => host.command('replace'))
    await controls()
    await expect(confirm).toBeEnabled()
    await button('Leave session').click()
    await expect(button('Join')).toBeVisible()
    assert.equal(state.profiles, 2)

    state.corrupt = true
    if (!secure && engine === 'webkit') state.probeFails = true
    const failedProbe = !secure && engine === 'webkit'
      ? page.waitForEvent('requestfailed', { predicate: request => request.url() === site.address }) : undefined
    await picker('/another/path')
    if (failedProbe) {
      await failedProbe
      await expect(hint).toHaveCount(0)
      await page.locator('.entry-gear').click()
      await expect(page.locator('#settings-panel .secure-hint')).toHaveCount(0)
      await page.locator('.panel-resume').click()
    }
    await picture(3, 'C', () => button('Join').click())
    assert.equal(state.profiles, 3)
    await controls()
    await expect(page.locator('[data-action-id]')).toHaveCount(0)
    assert.deepEqual(joins, ['B', 'B', 'C'])
    if (secure) await verifyOffline(page, site)
    else {
      assert.equal(state.workers, 0)
      if (engine === 'webkit') {
        await expect(page.locator('#settings-panel .secure-hint')).toHaveCount(0)
        console.log('PASS WebKit HTTP address, Copy selection, one probe per visit, failed probe hides both ways')
      }
    }
    assert.deepEqual(errors, [])
  } catch (error) {
    console.error({ joins, errors, state, text: (await page.locator('body').innerText()).slice(0, 500) })
    throw error
  }
}

async function hintScreenshots(browser, site, engine) {
  if (engine !== 'chromium' && engine !== 'webkit') return
  const folder = new URL('../../.local/https-hint-shots/', import.meta.url)
  mkdirSync(folder, { recursive: true })
  // Both engines use 889 x 400 CSS pixels; WebKit rounds fractional output up.
  const sizes = [[2400, 1080, 2.6995], [1080, 2400, 2.6995], [1280, 720, 1]]
  const phone = engine === 'webkit'
  const cases = phone ? [
    ['iphone-address', { address: site.address, way: 'Domain name' }, 'en', sizes],
    ['iphone-way', { way: 'Domain name' }, 'en', sizes],
    // Also exercise the translated address hint on the narrow portrait viewport.
    ['iphone-address-ru', { address: site.address, way: 'Domain name' }, 'ru', [sizes[1]]],
    ['iphone-address-four', { address: site.address, way: 'Domain name' }, 'en', [sizes[0]], true],
  ] : [['chromium-site', { site: 'https://client.example/#host=http://192.168.1.5:13337' }, 'en', sizes]]
  try {
    for (const [name, ways, locale, dimensions, fourPlayers] of cases) {
      site.state.secureWays = ways
      if (fourPlayers) site.state.players = { revision: 1, nameEntry: false,
        players: ['Alex', 'Sam', 'Pat', 'Jo'].map((name, index) => ({
          id: 'p' + index, name, devices: index === 0 ? 1 : 0, joinable: true,
        })),
      }
      for (const [width, height, scale] of dimensions) {
        const context = await browser.newContext({
          ignoreHTTPSErrors: true, locale, deviceScaleFactor: scale,
          viewport: { width: Math.round(width / scale), height: Math.round(height / scale) },
          ...(phone ? { userAgent: devices['iPhone 13'].userAgent, isMobile: true, hasTouch: true } : {}),
        })
        try {
          const page = await context.newPage()
          const events = []
          page.on('requestfailed', request => events.push([request.url(), request.failure()]))
          page.on('pageerror', error => events.push(error.message))
          page.on('request', request => {
            if (request.url() === site.address || request.url().includes('/offer.json'))
              events.push(['request', request.url()])
          })
          page.on('response', response => {
            if (response.url() === site.address || response.url().includes('/offer.json'))
              events.push(['response', response.url(), response.status()])
          })
          page.on('console', message => { if (message.type() === 'error' || message.type() === 'warning') events.push(message.text()) })
          await page.goto(site.origin + '/?name=Alex&lang=' + locale)
          const selection = page.locator('#hosts .secure-hint')
          try {
            await expect(selection).toBeVisible({ timeout: 12000 })
          } catch (error) {
            console.error('HTTPS hint screenshot failed', { name, ways, probes: site.state.probes, events,
              body: (await page.locator('body').innerText()).slice(0, 500) })
            throw error
          }
          await expect(page.locator('#hosts')).not.toHaveClass(/stepping/)
          if (phone) {
            await expect(selection.locator('a')).toHaveCount(0)
            if (ways.address) {
              if (locale === 'en') await expect(selection.locator('.copy-instruction')).toHaveText('Often much faster over HTTPS. Paste this into the address bar:')
              await expect(selection.locator(':scope > *')).toHaveCount(2)
            } else await expect(selection.locator(':scope > span')).toHaveText('Often much faster over HTTPS. On the PC, choose “Domain name” and scan that code. If that page does not open, your router blocks it. Keep using this one.')
          }
          else await expect(selection.locator('a')).toHaveAttribute('href', ways.site)
          if (fourPlayers) await expect(page.locator('#players button')).toHaveCount(4)
          await page.locator('.entry').evaluate(element => { element.scrollTop = 0 })
          if (phone && width === 2400 && !fourPlayers) await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeInViewport({ ratio: 1 })
          const capture = async (surface, hint) => {
            if (hint) {
              // A fractional scroll boundary can clip a subpixel of the hint.
              await expect(hint).toBeInViewport({ ratio: 0.99 })
              const target = hint.locator('a, button')
              if (await target.count()) {
                assert(await target.evaluate(element => element.getBoundingClientRect().height >=
                  parseFloat(getComputedStyle(element).getPropertyValue('--size-touch'))))
              }
            }
            await page.evaluate(() => document.fonts.ready)
            const path = new URL(name + '-' + width + 'x' + height + '-' + surface + '.png', folder)
            const png = await page.screenshot({ path: path.pathname })
            assert.deepEqual([png.readUInt32BE(16), png.readUInt32BE(20)], [width, height])
            console.log('HTTPS hint screenshot', path.pathname)
          }
          await capture('players', selection)
          if (fourPlayers) {
            const last = page.locator('#players button').last()
            await last.scrollIntoViewIfNeeded()
            await expect(last).toBeInViewport({ ratio: 1 })
            await capture('players-scrolled')
            continue
          }
          await page.locator('.entry-gear').click()
          await capture('settings', page.locator('#settings-panel .secure-hint'))
        } finally {
          await context.close()
        }
      }
    }
  } finally {
    delete site.state.secureWays
    delete site.state.players
    site.state.probes = 0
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
    if (!secure && process.env.HTTPS_HINT_SHOTS === '1') await hintScreenshots(browser, site, engine.name())
    const iphone = !secure && engine === webkit
    const context = await browser.newContext({
      ignoreHTTPSErrors: true, ...(iphone ? { userAgent: devices['iPhone 13'].userAgent } : {}),
    })
    if (iphone) await context.addInitScript(() => Object.defineProperty(document, 'fullscreenEnabled', { value: false }))
    context.setDefaultTimeout(12000)
    await exercise(context, site, host, secure, engine.name())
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
    // Chromium puts a socket under TMPDIR, whose path a deep scratch directory makes too long.
    [chromium, { channel: 'chromium', env: { ...process.env, TMPDIR: out.startsWith('/dev/shm/') ? out : '/tmp' },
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
