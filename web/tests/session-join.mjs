import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { mkdirSync, readFileSync, watch } from 'node:fs'
import { createServer } from 'node:net'
import { createInterface } from 'node:readline'
import { chromium, expect } from '@playwright/test'
import { preview } from 'vite'
import { siteHeaders } from './site-headers.mjs'
import { checkGesture, sessionMask, sessionOptions, sessionPage } from '../../scripts/lib/session-http.mjs'

const [out, rs, fixture, assembly, mode] = process.argv.slice(2)
const unbound = mode === '--http-unbound'
const cert = out + '/cert.pem', key = out + '/key.pem'
const server = await preview({ root: 'web', build: { outDir: '../build/web' },
  preview: { headers: siteHeaders('build/web/_headers'), host: '127.0.0.1', port: 0, strictPort: true,
  https: { cert: readFileSync(cert), key: readFileSync(key) } } })
const origin = 'https://127.0.0.1:' + server.httpServer.address().port
const children = []
let browser
function launch(cmd, args, options) {
  const bind = options.env.COUCHCOOP_SESSION_HOST_BIND
  const proc = spawn(cmd, args, { stdio: ['pipe', 'pipe', bind ? 'pipe' : 'inherit'], ...options })
  // The fixture logs the remote address on each control connection.
  if (bind) createInterface({ input: proc.stderr }).on('line', line => console.error(line.replaceAll(bind, '<local host>')))
  children.push(proc)
  const lines = createInterface({ input: proc.stdout })
  lines.on('line', line => { if (line.startsWith('session ')) console.log(line) })
  return {
    command: text => proc.stdin.write(text + '\n'),
    wait(pattern) {
      return new Promise((resolve, reject) => {
        const timeout = setTimeout(() => finish(new Error('Timeout waiting for ' + pattern)), 20000)
        const ended = () => finish(new Error('Fixture exited waiting for ' + pattern))
        function line(text) {
          const match = text.match(pattern)
          if (match) finish(null, match)
        }
        function finish(error, value) {
          clearTimeout(timeout)
          lines.off('line', line)
          proc.off('exit', ended)
          if (error) reject(error)
          else resolve(value)
        }
        lines.on('line', line)
        proc.on('exit', ended)
      })
    },
  }
}

async function startHub() {
  const reservation = createServer().listen(0, '127.0.0.1')
  await once(reservation, 'listening')
  const port = reservation.address().port
  reservation.close()
  mkdirSync(out + '/evidence')
  const watcher = watch(out + '/evidence')
  const ready = new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('Hub did not start')), 15000)
    watcher.on('change', (_, name) => {
      if (name === 'live.json') { clearTimeout(timeout); resolve() }
    })
  })
  const { HOME, PATH } = process.env
  launch(HOME + '/.cache/godot-render-stream/templates/4.5.1-stable/linux_release.x86_64',
    ['--headless', '--max-fps', '30', '--path', rs + '/fixtures/capture-scale'], { env: {
      HOME, PATH, RS_FIXTURE_ARM: 'born', RS_FIXTURE_QUIT_FRAME: 5400,
      RS_SCALE_ITEMS: 400, RS_SCALE_MOVERS: 20, RS_SCALE_TEXTURES: 12, RS_SCALE_FLOAT_TEXTURES: 0,
      RS_SCALE_MESHES: 4, RS_SCALE_MATERIALS: 8, RS_SCALE_SHADERS: 2,
      GRC_EXTENSION: rs + '/capture/build/render_stream_capture.gdextension',
      GRC_CALIBRATION: rs + '/calibration/godot-4.5.1-stable-linux-release.json',
      GRC_MODE: 'arm', GRC_EVIDENCE_DIR: out + '/evidence', GRC_STREAM_VERSION: 24, GRC_ADOPT: 'arm',
      GRC_UNKNOWN_ITEM: 'skip', GRC_TEXTURE_DECODE: 'engine', GRC_TEXTURE_WORKERS: 2,
      GRC_ROOT_SIZE: 'presentation:1920x1080', GRC_MIRROR_MAX_ITEMS: 32768, GRC_MIRROR_MAX_COMMANDS: 16384,
      GRC_RESOURCE_MAX_PAYLOAD_BYTES: 268435456, GRC_RESOURCE_BUDGET_BYTES: 8589934592,
      GRC_LIVE_LISTEN: '127.0.0.1:' + port, GRC_LIVE_ALLOWED_ORIGINS: 'http://127.0.0.1:' + port, GRC_LIVE_AUTH: 'token',
      GRC_SHADER_POLICY: 'parametersOnly',
    } })
  try { await ready } finally { watcher.close() }
  return port
}

async function counts(host) {
  const line = host.wait(/^session requests offer=(\d+) profile=(\d+) predictor=(\d+) control=(\d+) relay=(\d+)$/)
  host.command('requests')
  const [, offer, profile, predictor, control, relay] = (await line).map(Number)
  return { offer, profile, predictor, control, relay }
}

async function withoutPermission(host, address) {
  const before = await counts(host)
  const page = await sessionPage(browser, origin, false)
  await page.goto(origin)
  await page.getByLabel('Host address').fill(address)
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  await expect(page.getByRole('status')).toContainText('The game may be out of reach')
  await expect(page.getByRole('button', { name: 'Join', exact: true })).toBeHidden()
  await page.context().close()
  assert.deepEqual(await counts(host), before, 'Without permission no request should reach the host')
}

async function verify(port, local) {
  const env = { ...process.env, COUCHCOOP_CLIENT_ORIGIN: origin, GRC_LIVE_ALLOWED_ORIGINS: 'http://127.0.0.1:' + port }
  delete env.COUCHCOOP_SESSION_HOST_BIND
  if (local && !unbound) env.COUCHCOOP_SESSION_HOST_BIND = process.env.SESSION_HTTP_IPV4
  const host = launch('mise', ['exec', '--', 'dotnet', assembly, 'session-host', cert, key, port,
    out + '/evidence/live-token', 1920, 1080, 'late'], {
    cwd: fixture, env,
  })
  const address = (local ? 'http://' + process.env.SESSION_HTTP_IPV4 + ':' : 'https://localhost:') + (await host.wait(/^session ready (\d+)/))[1]
  assert.notEqual(address, origin)
  browser = await chromium.launch(sessionOptions(origin, local))
  if (local && !unbound) await withoutPermission(host, address)
  const page = await sessionPage(browser, origin, local)
  const mask = sessionMask(page, local)
  const requests = [], sockets = [], sent = [], received = [], errors = []
  let localErrors = 0
  page.on('console', msg => { if (!local && msg.type() === 'error') console.error(msg.text()) })
  page.on('pageerror', error => {
    if (local) localErrors++
    else errors.push(error.message)
  })
  page.on('request', req => requests.push([req.url(), req.resourceType()]))
  page.on('websocket', ws => {
    sockets.push(ws.url())
    if (!ws.url().endsWith('/control')) return
    ws.on('framesent', ({ payload }) => sent.push(JSON.parse(payload)))
    ws.on('framereceived', ({ payload }) => received.push(JSON.parse(payload)))
  })
  await page.goto(origin)
  const button = name => page.getByRole('button', { name, exact: true })
  const gear = page.locator('.shell .settings-button')
  const offerUrl = address + '/client/session/offer.json?minor=1'
  const playersUrl = address + '/client/session/players.json'
  async function connect() {
    await page.getByLabel('Host address').fill(address)
    const failedOffer = unbound && page.waitForEvent('requestfailed', {
      predicate: request => request.url() === offerUrl, timeout: 6000,
    })
    await button('Connect').click()
    if (unbound) {
      assert.equal((await failedOffer).failure().errorText, 'net::ERR_CONNECTION_REFUSED')
      await expect(page.getByRole('status')).toContainText('The game may be out of reach')
      await expect(button('Join')).toBeHidden()
      assert.deepEqual(await counts(host), { offer: 0, profile: 0, predictor: 0, control: 0, relay: 0 })
      throw Error('Connect failed before Join: HTTP fixture is not listening on the private interface')
    }
  }
  async function command(text) {
    const line = host.wait(new RegExp('^session ' + text + ' receipts=(\\d+)'))
    host.command(text)
    return line
  }
  await connect()
  await expect(button('Join')).toBeVisible({ timeout: 6000 })
  if (local) {
    await expect(page.getByText('Unencrypted local connection')).toBeVisible()
    await expect(page.getByLabel('Local prediction')).toHaveCount(0)
  }
  await page.getByLabel('Player name').fill('Alex')
  await button('Join').click()
  await expect(gear).toBeVisible({ timeout: 20000 })
  const first = host.wait(/^session receipt 1$/)
  assert.equal((await command('attempt'))[1], '0')
  await first
  const sizes = local ? [[1280, 720]] : [[2400, 1080], [1080, 2400], [1280, 720]]
  const prefix = local ? 'artifacts/web/http-session-' : 'artifacts/web/session-'
  for (const [width, height] of sizes) {
    await page.setViewportSize({ width, height })
    const box = await gear.boundingBox()
    assert.equal(box.x + box.width / 2, width / 2)
    await page.screenshot({ path: prefix + width + '.png', mask })
    await gear.click()
    if (local) await expect(page.getByRole('dialog').getByText('Unencrypted local connection')).toBeVisible()
    for (const key of ['network', 'game'])
      await expect(page.locator('[data-metric="' + key + '"]')).toContainText('Unavailable')
    await page.screenshot({ path: prefix + 'settings-' + width + '.png', mask })
    await button('Resume').click()
  }
  await page.mouse.click(640, 360)
  await page.keyboard.press('KeyA')
  await gear.click()
  await page.getByRole('slider').press('ArrowLeft')
  await expect(page.locator('.stats-strip [data-metric="fps"]')).toContainText(/\d+/, { timeout: 8000 })
  await button('Resume').click()
  await expect(() => checkGesture(sent, received)).toPass({ timeout: 5000 })
  // Observe the browser's paint opportunities, including the gap between
  // control connections. Exercise keyboard input while the old canvas remains.
  const monitor = await page.evaluateHandle(() => {
    const old = document.querySelector('canvas.stream')
    const counts = { blank: 0, recovering: 0 }
    let frame
    function sample() {
      const visible = [...document.querySelectorAll('canvas.stream')].filter(canvas =>
        canvas.width && canvas.height && canvas.checkVisibility({ visibilityProperty: true, opacityProperty: true }))
      if (!visible.length) counts.blank++
      if (document.querySelector('.reconnect')) {
        counts.recovering++
        if (visible.length && !visible.includes(old)) counts.blank++
        for (const type of ['keydown', 'keyup'])
          document.body.dispatchEvent(new KeyboardEvent(type, { code: 'KeyX', bubbles: true }))
      }
      frame = requestAnimationFrame(sample)
    }
    sample()
    return () => { cancelAnimationFrame(frame); return counts }
  })
  const next = host.wait(/^session receipt 2$/)
  await command('replace')
  await next
  const frames = await monitor.evaluate(stop => new Promise(resolve => requestAnimationFrame(() => resolve(stop()))))
  await monitor.dispose()
  const during = sent.filter(m => m.type === 'input' && m.action.key === 'KeyX')
  console.log('Replacement frames', frames, 'probe inputs sent', during.length)
  assert(frames.recovering > 0)
  assert.equal(frames.blank, 0)
  assert.equal(during.length, 0)
  await expect(gear).toBeVisible()
  await gear.click()
  const release = host.wait(/^session release 2$/)
  await page.getByRole('tab', { name: 'Session' }).click()
  await button('Leave session').click()
  await release
  await expect(page.getByRole('status')).toHaveText('Left session.')
  // With an empty first list the saved name goes straight to the control socket.
  assert.equal((await command('deny'))[1], '2')
  const before = await counts(host)
  await connect()
  await expect(page.getByRole('status')).toHaveText(
    'The picture could not be started. Try again. If it keeps happening, restart the game on the host.')
  await expect(button('Try again')).toBeVisible()
  await expect(button('Join')).toBeHidden()
  assert.deepEqual(received.filter(m => m.type === 'denied').map(m => m.code), ['picture-unsupported'])
  assert.equal((await command('allow'))[1], '2')
  assert.deepEqual(await counts(host), { ...before, offer: before.offer + 1, control: before.control + 1 })
  const inputs = sent.filter(m => m.type === 'input')
  assert.deepEqual(inputs.filter(m => m.action.kind === 'button').map(m => [m.action.button, m.action.pressed]), [['left', true], ['left', false]])
  assert.deepEqual(inputs.filter(m => m.action.kind === 'key').map(m => [m.action.key, m.action.pressed]), [['KeyA', true], ['KeyA', false]])
  assert(inputs.every(m => m.displayedRevision === 5 && m.viewGeneration === 1 && !m.inputEcho))
  assert(sent.some(m => m.type === 'settings' && m.values.refreshRate === 59))
  assert.deepEqual(sent.filter(m => m.type === 'firstFrame').map(m => m.viewGeneration), [1, 2])
  assert.deepEqual(sent.filter(m => m.type === 'join').map(m => m.viewGeneration), [1, 2, 3])
  assert.deepEqual(sent.filter(m => m.type === 'join').map(m => m.name), ['Alex', 'Alex', 'Alex'])
  if (local) assert.equal(localErrors, 0, 'Browser page errors')
  else assert.deepEqual(errors, [])
  // The installed receiver creates its resource worker from a client-origin Blob.
  const remote = requests.filter(([url]) => new URL(url).origin !== origin)
  const relay = address + '/render-stream/'
  assert(remote.some(([url]) => url.startsWith(relay)))
  for (const [url, type] of remote) {
    assert(url === offerUrl || url === playersUrl || url.startsWith(relay), 'Unexpected host request')
    assert.equal(type, 'fetch')
  }
  assert(sockets.every(url => url.startsWith(address.replace(/^http/, 'ws') + '/')))
  assert.equal(sockets.filter(url => url.endsWith('/ws')).length, 2)
  assert.equal(sockets.filter(url => url.endsWith('/control')).length, 3)
  await page.context().close()
  if (local) {
    const totals = await counts(host)
    assert(totals.offer >= 3 && totals.control === 3 && totals.relay > 0)
    assert.equal(totals.profile, 0)
    assert.equal(totals.predictor, 0)
    assert.deepEqual(sent.filter(m => m.type === 'join').map(m => m.layer), ['C', 'C', 'C'])
  }
  const packs = host.wait(/^session pack requests (\d+)$/)
  host.command('stop')
  assert.equal((await packs)[1], '0')
  await browser.close()
  if (local) {
    console.log('HTTP C web 1280x720 joins=3 submissions=2 deniedRequests=0 balanced=1 predictors=0 packs=0')
    return
  }
  console.log('Web session: 3 joins, 2 submissions, 1 denial, ' + inputs.length + ' inputs, ' +
    remote.filter(([url]) => url.startsWith(relay)).length + ' relay requests, 0 pack or host application requests')
}

try {
  const port = await startHub()
  if (!unbound) await verify(port, false)
  await verify(port, true)
}
finally {
  await browser?.close()
  for (const child of children) {
    child.stdin.end()
    if (child.exitCode === null) child.kill()
  }
  await server.close()
}
