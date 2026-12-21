import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { mkdirSync, readFileSync, watch } from 'node:fs'
import { createServer } from 'node:net'
import { createInterface } from 'node:readline'
import { chromium, expect } from '@playwright/test'
import { preview } from 'vite'
import { siteHeaders } from './site-headers.mjs'

const [out, rs, fixture, assembly] = process.argv.slice(2)
const cert = out + '/cert.pem', key = out + '/key.pem'
const server = await preview({ root: 'web', build: { outDir: '../build/web' },
  preview: { headers: siteHeaders('build/web/_headers'), host: '127.0.0.1', port: 0, strictPort: true,
  https: { cert: readFileSync(cert), key: readFileSync(key) } } })
const origin = 'https://127.0.0.1:' + server.httpServer.address().port
const children = []
let browser
function launch(cmd, args, options) {
  const proc = spawn(cmd, args, { stdio: ['pipe', 'pipe', 'inherit'], ...options })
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

async function verify(port) {
  const host = launch('mise', ['exec', '--', 'dotnet', assembly, 'session-host', cert, key, port,
    out + '/evidence/live-token', 1920, 1080, 'late'], {
    cwd: fixture, env: { ...process.env, COUCHCOOP_CLIENT_ORIGIN: origin, GRC_LIVE_ALLOWED_ORIGINS: 'http://127.0.0.1:' + port },
  })
  const address = 'https://localhost:' + (await host.wait(/^session ready (\d+)/))[1]
  assert.notEqual(address, origin)
  browser = await chromium.launch({ headless: true, args: ['--enable-unsafe-swiftshader'] })
  const page = await browser.newPage({ ignoreHTTPSErrors: true })
  const requests = [], sockets = [], sent = [], errors = []
  page.on('console', msg => { if (msg.type() === 'error') console.error(msg.text()) })
  page.on('pageerror', error => errors.push(error.message))
  page.on('request', req => requests.push([req.url(), req.resourceType()]))
  page.on('websocket', ws => {
    sockets.push(ws.url())
    if (ws.url().endsWith('/control')) ws.on('framesent', ({ payload }) => sent.push(JSON.parse(payload)))
  })
  await page.goto(origin)
  const button = name => page.getByRole('button', { name, exact: true })
  const gear = button('Settings')
  async function join(name) {
    await page.getByLabel('Player name').fill(name)
    await page.getByLabel('Host address').fill(address)
    await button('Check host').click()
    await button('Join').click({ timeout: 6000 }).catch(async error => { console.error(await page.locator('body').innerText()); throw error })
  }
  async function command(text) {
    const line = host.wait(new RegExp('^session ' + text + ' receipts=(\\d+)'))
    host.command(text)
    return line
  }
  await join('Alex')
  await expect(gear).toBeVisible({ timeout: 20000 })
  const first = host.wait(/^session receipt 1$/)
  assert.equal((await command('attempt'))[1], '0')
  await first
  for (const [width, height] of [[2400, 1080], [1080, 2400], [1280, 720]]) {
    await page.setViewportSize({ width, height })
    const box = await gear.boundingBox()
    assert.equal(box.x + box.width / 2, width / 2)
    await page.screenshot({ path: 'artifacts/web/session-' + width + '.png' })
    await gear.click()
    for (const key of ['network', 'game'])
      await expect(page.locator('[data-metric="' + key + '"]')).toContainText('Unavailable')
    await page.screenshot({ path: 'artifacts/web/session-settings-' + width + '.png' })
    await button('Close settings').click()
  }
  await page.mouse.click(640, 360)
  await page.keyboard.press('KeyA')
  await gear.click()
  await page.getByRole('slider').press('ArrowLeft')
  await button('Apply to everyone').click()
  await expect(page.locator('.stats-strip [data-metric="fps"]')).toContainText(/\d+/, { timeout: 8000 })
  await button('Close settings').click()
  const next = host.wait(/^session receipt 2$/)
  await command('replace')
  await next
  await expect(gear).toBeVisible()
  await gear.click()
  const release = host.wait(/^session release 2$/)
  await button('Leave session').click()
  await release
  await expect(page.getByRole('status')).toHaveText('Left session.')
  assert.equal((await command('deny'))[1], '2')
  await join('Bea')
  await expect(button('Check host')).toBeVisible()
  await expect(page.getByRole('status')).toContainText('relay')
  assert.equal((await command('allow'))[1], '2')
  const inputs = sent.filter(m => m.type === 'input')
  assert.deepEqual(inputs.filter(m => m.action.kind === 'button').map(m => m.action.pressed), [true, false])
  assert.deepEqual(inputs.filter(m => m.action.kind === 'key').map(m => m.action.pressed), [true, false])
  assert(inputs.every(m => m.displayedRevision === 5 && m.viewGeneration === 1 && !m.inputEcho))
  assert(sent.some(m => m.type === 'settings' && m.values.refreshRate === 59))
  assert.deepEqual(sent.filter(m => m.type === 'firstFrame').map(m => m.viewGeneration), [1, 2])
  assert.deepEqual(sent.filter(m => m.type === 'join').map(m => m.viewGeneration), [1, 2, 3])
  assert.deepEqual(sent.filter(m => m.type === 'join').map(m => m.name), ['Alex', 'Alex', 'Bea'])
  assert.deepEqual(errors, [])
  // The installed receiver creates its resource worker from a client-origin Blob.
  const remote = requests.filter(([url]) => new URL(url).origin !== origin)
  const relay = address + '/render-stream/'
  assert(remote.some(([url]) => url.startsWith(relay)))
  for (const [url, type] of remote) {
    assert(url === address + '/client/session/offer.json' || url.startsWith(relay), 'Unexpected request ' + url)
    assert.equal(type, 'fetch')
  }
  assert(sockets.every(url => url.startsWith(address.replace('https:', 'wss:') + '/')))
  assert.equal(sockets.filter(url => url.endsWith('/ws')).length, 2)
  console.log('Web session: 3 joins, 2 submissions, 1 denial, ' + inputs.length + ' inputs, ' +
    remote.filter(([url]) => url.startsWith(relay)).length + ' relay requests, 0 pack or host application requests')
}

try { await verify(await startHub()) }
finally {
  await browser?.close()
  for (const child of children) {
    child.stdin.end()
    if (child.exitCode === null) child.kill()
  }
  await server.close()
}
