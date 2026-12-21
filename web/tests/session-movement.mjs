// Render the production profile against the HTTPS fixture with the next picture withheld.
import { createHash } from 'node:crypto'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { chromium, expect } from '@playwright/test'
import { preview } from 'vite'
import { siteHeaders } from './site-headers.mjs'

const prediction = process.env.SESSION_PREDICTION === '1'
const [cert, key, dist, folder, size] = process.argv.slice(2)
const [width, height] = size.split('x').map(Number)
const server = await preview({
  root: 'web', build: { outDir: dist },
  preview: { headers: siteHeaders('web/deploy/_headers'), host: '127.0.0.1', port: 0, strictPort: true, https: { cert: readFileSync(cert), key: readFileSync(key) } },
})
const origin = 'https://127.0.0.1:' + server.httpServer.address().port
const lines = createInterface({ input: process.stdin })
let browser
try {
  console.log('MOVEMENT_ORIGIN ' + origin)
  const address = await new Promise(resolve => lines.once('line', resolve))
  browser = await chromium.launch({ headless: true, args: ['--enable-unsafe-swiftshader'] })
  const page = await browser.newPage({ ignoreHTTPSErrors: true, viewport: { width, height }, hasTouch: true })
  const cdp = await page.context().newCDPSession(page)
  const sent = [], received = [], errors = [], remote = []
  const first = Promise.withResolvers(), refreshed = Promise.withResolvers(), released = Promise.withResolvers()
  let releaseId, snapshots = 0
  const moduleDigest = prediction ? page.waitForResponse(r => r.url() === address + '/client/session/predictor.wasm')
    .then(async response => createHash('sha256').update(await response.body()).digest('hex')) : null
  page.on('pageerror', error => errors.push(error.message))
  page.on('request', request => {
    if (new URL(request.url()).origin !== origin) remote.push(request.url())
  })
  page.on('websocket', socket => {
    if (!socket.url().endsWith('/control')) return
    socket.on('framesent', ({ payload }) => {
      const record = JSON.parse(payload)
      sent.push(record)
      if (record.type === 'firstFrame') first.resolve()
      if (record.action?.kind === 'button' && !record.action.pressed) releaseId = record.requestId
    })
    socket.on('framereceived', ({ payload }) => {
      const record = JSON.parse(payload)
      received.push(record)
      if (record.type === 'objects' && record.objects.length === 1 && ++snapshots === 2) refreshed.resolve()
      if (record.type === 'result' && record.requestId === releaseId) released.resolve()
    })
  })
  const button = name => page.getByRole('button', { name, exact: true })
  const frames = () => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  const scale = Math.min(width / 1920, height / 1080)
  const touch = (type, dx = 0) => cdp.send('Input.dispatchTouchEvent', {
    type, touchPoints: type === 'touchEnd' ? [] : [{ id: 1, x: width / 2 + dx * scale, y: height / 2 }],
  })
  async function shot(label, probes) {
    await frames()
    const image = await page.screenshot({ path: folder + '/' + label + '.png' })
    if (!probes) return
    // Sample the composited screenshot. Reading the canvas directly can miss a cleared back buffer.
    const values = await page.evaluate(async ({ png, points }) => {
      const bytes = Uint8Array.from(atob(png), c => c.charCodeAt(0))
      const bitmap = await createImageBitmap(new Blob([bytes], { type: 'image/png' }))
      const ctx = new OffscreenCanvas(bitmap.width, bitmap.height).getContext('2d')
      ctx.drawImage(bitmap, 0, 0)
      bitmap.close()
      return points.map(([x, y]) => Array.from(ctx.getImageData(x, y, 1, 1).data))
    }, {
      png: image.toString('base64'),
      points: probes.map(([x, y]) => [width / 2 + (x - 960) * scale, height / 2 + (y - 540) * scale]),
    })
    assert.deepEqual(values.map(([r, g, b]) => r < 50 && g > 200 && b < 50),
      probes.map(([, , green]) => green), label + ' ' + JSON.stringify(values))
  }
  if (prediction) await page.addInitScript(() => {
    const Installed = window.Worker
    window.Worker = class extends Installed {
      postMessage(bytes, ...args) {
        if (this === window.predictionWorker && bytes instanceof ArrayBuffer) {
          const data = new DataView(bytes)
          const offset = 64 + 112 * data.getUint32(40, true)
          for (let i = 0; i < data.getUint32(44, true); i++) {
            if (data.getUint32(offset + 48 * i + 8, true) === 4)
              this.dragCall = Array.from(new Uint8Array(bytes, 12, 4), n => n.toString(16).padStart(2, '0')).join('')
          }
        }
        super.postMessage(bytes, ...args)
      }
      constructor(...args) {
        super(...args)
        this.addEventListener('message', e => {
          if (e.data?.type === 'ready') window.predictionWorker = this
          if (e.data?.type === 'output' && this.dragCall && e.data.output.slice(24, 32) === this.dragCall)
            window.predictorReplied = true
        })
      }
    }
  })
  await page.goto(origin + '/#host=' + address)
  await expect(page.getByLabel('Host address')).toHaveValue(address)
  assert.equal(page.url(), origin + '/')
  assert.deepEqual(remote, [])
  await page.getByLabel('Player name').fill('Alex')
  await button('Check host').click()
  await expect(page.getByRole('checkbox', { name: 'Use extra controls and local movement' })).toBeChecked()
  const toggle = page.getByLabel('Use local prediction')
  if (prediction || process.env.SESSION_REQUIRE_PREDICTION === '1')
    await expect(toggle).toBeChecked()
  if (!prediction && await toggle.count()) {
    await toggle.uncheck()
    await button('Join').waitFor()
    await expect(toggle).not.toBeChecked()
  }
  await shot('offer')
  await button('Join').click()
  await button('Settings').waitFor({ timeout: 30000 })
  await Promise.all([first.promise, refreshed.promise])
  await expect(page.locator('[data-metric="fps"]')).not.toBeVisible()
  await shot('play', [[960, 600, true], [960, 360, false]])
  await touch('touchStart')
  await page.evaluate(() => new Promise(resolve => setTimeout(resolve, 220)))
  await shot('peek', [[960, 360, true], [960, 600, false]])
  await touch('touchEnd')
  await frames()
  assert.equal(sent.filter(record => record.action?.kind === 'button').length, 0)
  await touch('touchStart')
  await touch('touchMove', 480)
  if (prediction) {
    const servedDigest = await moduleDigest
    assert.equal(servedDigest, process.env.SESSION_PREDICTOR_DIGEST)
    console.log('MOVEMENT_PREDICTOR_SHA256 ' + servedDigest)
    await page.waitForFunction(() => window.predictorReplied)
    assert(!sent.some(record => record.type === 'fallback'))
    await page.evaluate(() => {
      if (!window.predictionWorker) throw Error('Missing prediction worker')
      window.predictionWorker.dispatchEvent(new Event('error'))
    })
  }
  await shot('drag', [[1440, 420, true], [960, 480, false]])
  await touch('touchEnd')
  await released.promise
  await shot('release', [[960, 600, true], [1440, 420, false]])
  const inputs = () => sent.filter(record => record.type === 'input')
  const before = inputs().length
  await button('Settings').click()
  await expect(page.locator('[data-action-id]').first()).toBeEnabled()
  await expect(page.locator('[data-preset-id]').first()).toBeVisible()
  await shot('settings')
  await page.locator('.settings-scroll').evaluate(panel => { panel.scrollTop = panel.scrollHeight })
  await shot('settings-scrolled')
  await button('Close settings').click()
  await expect(page.locator('[data-metric="fps"]')).not.toBeVisible()
  assert.equal(inputs().length, before)
  await button('Settings').click()
  await button('Leave session').click()
  await page.getByText('Left session.', { exact: true }).waitFor()
  assert.deepEqual(sent.filter(m => m.type === 'join').map(m => m.layer), [prediction ? 'A' : 'B'])
  assert.equal(sent.filter(m => m.type === 'firstFrame').length, 1)
  assert.deepEqual(sent.filter(m => m.type === 'fallback').map(m => m.layer), prediction ? ['B'] : [])
  assert.equal(new Set(received.filter(m => m.type === 'objects').map(m => m.frame)).size, 1)
  assert.deepEqual(inputs().filter(m => m.action.kind === 'button').map(m => m.action.pressed), [true, false])
  assert(inputs().every(m => !m.inputEcho && m.displayedRevision === 5))
  assert.deepEqual(received.filter(m => m.type === 'result').map(m => m.outcome), inputs().map(() => 'ok'))
  assert(remote.includes(address + '/client/session/profile.json'))
  assert.equal(remote.filter(url => url === address + '/client/session/predictor.wasm').length, prediction ? 1 : 0)
  assert(remote.every(url => (prediction && url === address + '/client/session/predictor.wasm') || url === address + '/client/session/profile.json' ||
    url === address + '/client/session/offer.json' || url.startsWith(address + '/render-stream/')))
  assert.deepEqual(errors, [])
  console.log('MOVEMENT_OK')
} finally {
  lines.close()
  process.stdin.destroy()
  await browser?.close()
  await server.close()
}
