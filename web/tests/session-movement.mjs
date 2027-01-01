// Render the production profile against the session fixture with the next picture withheld.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { chromium, expect } from '@playwright/test'
import { preview } from 'vite'
import { changes, checkExchange, checkJoin, checkQuestion, checkScopes, expectation, offerPath, profilePath }
  from './session-expect.mjs'
import { siteHeaders } from './site-headers.mjs'
import { sessionMask, sessionOptions, sessionPage } from '../../scripts/lib/session-http.mjs'

const prediction = process.env.SESSION_PREDICTION === '1'
const expected = expectation()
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
  const local = address.startsWith('http://')
  browser = await chromium.launch(sessionOptions(origin, local))
  const page = await sessionPage(browser, origin, local, { viewport: { width, height }, hasTouch: true })
  const mask = sessionMask(page, local)
  const cdp = await page.context().newCDPSession(page)
  const sent = [], received = [], sockets = []
  const first = Promise.withResolvers(), refreshed = Promise.withResolvers(), released = Promise.withResolvers()
  let releaseId, snapshots = 0
  // The core drops movement grants the host has not renewed for 500 ms, which ends the gesture. A loaded
  // computer can stall the host that long, so a wrong picture names the longest wait.
  let renewed = 0, longestWait = 0
  const waited = () => Math.round(longestWait = Math.max(longestWait, renewed && performance.now() - renewed))
  const predictorUrl = address + '/client/session/predictor.wasm'
  let pageErrors = 0, remoteRequests = 0, unexpectedRequests = 0
  const offerUrl = address + offerPath, profileUrl = address + profilePath(expected)
  const isProfile = url => url.startsWith(address + '/client/session/profile.json')
  const profileUrls = []
  let offerRequests = 0, predictorRequests = 0, predictorResponses = 0, predictorSuccesses = 0
  page.on('pageerror', () => pageErrors++)
  page.on('request', request => {
    const url = request.url()
    if (new URL(url).origin === origin) return
    remoteRequests++
    if (isProfile(url)) profileUrls.push(url)
    else if (url === predictorUrl) predictorRequests++
    else if (url === offerUrl) offerRequests++
    else if (url !== address + '/client/session/players.json?lang=en' && !url.startsWith(address + '/render-stream/'))
      unexpectedRequests++
  })
  page.on('response', response => {
    if (response.url() !== predictorUrl) return
    predictorResponses++
    if (response.status() === 200) predictorSuccesses++
  })
  const parseControlFrame = (payload, direction) => {
    try {
      return JSON.parse(payload)
    } catch {
      throw new Error(`Malformed ${direction} control frame`)
    }
  }
  page.on('websocket', socket => {
    sockets.push(socket.url())
    if (!socket.url().endsWith('/control')) return
    socket.on('framesent', ({ payload }) => {
      const record = parseControlFrame(payload, 'sent')
      sent.push(record)
      if (record.type === 'firstFrame') first.resolve()
      if (record.action?.kind === 'button' && !record.action.pressed) releaseId = record.requestId
    })
    socket.on('framereceived', ({ payload }) => {
      const record = parseControlFrame(payload, 'received')
      received.push(record)
      if (record.type === 'objects') {
        waited()
        renewed = performance.now()
      }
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
    const image = await page.screenshot({ path: folder + '/' + label + '.png', mask })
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
      probes.map(([, , green]) => green), `${label} ${JSON.stringify(values)}, longest wait for a grant ${waited()} ms`)
  }
  if (prediction) await page.addInitScript(() => {
    const Installed = window.Worker
    window.Worker = class extends Installed {
      #posted = false
      #module

      postMessage(bytes, ...args) {
        // The first message initializes this worker, and transfer detaches the original buffer.
        if (!this.#posted) {
          this.#posted = true
          const transfer = args[0]?.transfer ?? args[0]
          if (bytes instanceof ArrayBuffer && Array.isArray(transfer) && transfer.includes(bytes))
            this.#module = bytes.slice(0)
        }
        if (this === window.predictionWorker && Array.isArray(bytes)) {
          for (const input of bytes) {
            const data = new DataView(input)
            const offset = 64 + 112 * data.getUint32(40, true)
            for (let i = 0; i < data.getUint32(44, true); i++) {
              if (data.getUint32(offset + 48 * i + 8, true) === 4)
                this.dragCall = Array.from(new Uint8Array(input, 12, 4), n => n.toString(16).padStart(2, '0')).join('')
            }
          }
        }
        super.postMessage(bytes, ...args)
      }

      async moduleDigest() {
        if (!this.#module) throw Error('Missing transferred prediction module')
        const digest = await crypto.subtle.digest('SHA-256', this.#module)
        return Array.from(new Uint8Array(digest), n => n.toString(16).padStart(2, '0')).join('')
      }

      constructor(...args) {
        super(...args)
        this.addEventListener('message', e => {
          if (e.data?.type === 'ready') window.predictionWorker = this
          if (e.data?.type === 'output' && this.dragCall && e.data.outputs.some(output => output.slice(24, 32) === this.dragCall))
            this.predictorReplied = true
        })
      }
    }
  })
  // The client cancels its reader once it has everything, and the browser can then drop the body before
  // the test asks for it. Keep a copy in the page instead.
  await page.addInitScript(prefix => {
    const { fetch } = window
    window.fetch = async (...args) => {
      const response = await fetch(...args)
      if (response.url.startsWith(prefix)) window.profileText = response.clone().text()
      return response
    }
  }, address + '/client/session/profile.json')
  await page.goto(origin + '/#host=' + address)
  await expect(page.getByLabel('Host address')).toHaveValue(address)
  assert.equal(page.url(), origin + '/')
  assert.equal(remoteRequests, 0, 'Requests outside the fixture origin before host check')
  await button('Settings').click()
  const resolution = page.getByRole('group', { name: 'Picture resolution' })
  await resolution.getByRole('button', { name: '75%' }).click()
  await page.getByRole('tab', { name: 'Controls' }).click()
  await expect(page.getByLabel('Extra controls')).toBeChecked()
  const toggle = page.getByLabel('Local prediction')
  if (prediction || process.env.SESSION_REQUIRE_PREDICTION === '1') await expect(toggle).toBeChecked()
  if (!prediction && !local && await toggle.count()) {
    await toggle.click()
    await expect(toggle).not.toBeChecked()
  }
  await button('Close').click()
  await button('Connect').click()
  await expect(button('Join')).toBeVisible()
  await page.getByLabel('Player name').fill('Alex')
  if (local) await expect(page.getByText('Unencrypted local connection')).toBeVisible()
  await shot('offer')
  await button('Join').click()
  await page.locator('.shell .settings-button').waitFor({ timeout: 30000 })
  await Promise.all([first.promise, refreshed.promise])
  assert(offerRequests > 0, 'Missing session offer request')
  assert.deepEqual([...new Set(profileUrls)], [profileUrl], 'Session profile address')
  checkJoin(sent.find(record => record.type === 'join'), expected)
  checkScopes(JSON.parse(await page.evaluate(() => window.profileText)), expected)
  const backing = page.locator('canvas.stream')
  await expect(backing).toHaveJSProperty('width', 1440)
  await expect(backing).toHaveJSProperty('height', 810)
  const settingsCount = sent.filter(record => record.type === 'settings').length
  await button('Settings').click()
  const performanceTab = page.getByRole('tab', { name: 'Performance' })
  if (await performanceTab.isVisible()) await performanceTab.click()
  await resolution.getByRole('button', { name: '50%' }).click()
  await button('Resume').click()
  await expect(backing).toHaveJSProperty('width', 960)
  await expect(backing).toHaveJSProperty('height', 540)
  assert.equal(sent.filter(record => record.type === 'settings').length, settingsCount)
  console.log('MOVEMENT_BACKING 1440x810 -> 960x540')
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
    const worker = await page.waitForFunction(() =>
      window.predictionWorker?.predictorReplied && window.predictionWorker)
    const digest = await worker.evaluate(ready => ready.moduleDigest())
    assert.equal(digest, process.env.SESSION_PREDICTOR_DIGEST, 'Transferred prediction module SHA-256 differs from replay')
    console.log('MOVEMENT_PREDICTOR_SHA256 ' + digest)
    assert(!sent.some(record => record.type === 'fallback'))
    await worker.evaluate(ready => ready.dispatchEvent(new Event('error')))
  }
  await shot('drag', [[1440, 420, true], [960, 480, false]])
  await touch('touchEnd')
  await released.promise
  await shot('release', [[960, 600, true], [1440, 420, false]])
  const inputs = () => sent.filter(record => record.type === 'input')
  const before = inputs().length
  const sessionTab = page.getByRole('tab', { name: 'Session' })
  await button('Settings').click()
  await expect(page.locator('[data-preset-id]').first()).toBeVisible()
  await shot('settings')
  const settingRecords = records => records.filter(record => record.type === 'settings')
  async function change(key, edit) {
    const sentBefore = settingRecords(sent).length, receivedBefore = settingRecords(received).length
    await edit(page.locator(`[data-setting-key="${key}"]`))
    await frames()
    const question = page.getByRole('alertdialog')
    const asked = await question.count() > 0
    checkQuestion(key, asked, expected)
    if (asked) await question.getByRole('button', { name: 'Change', exact: true }).click()
    await expect.poll(() => settingRecords(received).length, key + ' reply').toBe(receivedBefore + 1)
    assert.equal(settingRecords(sent).length, sentBefore + 1, key + ' record count')
    checkExchange(key, settingRecords(sent).at(-1), settingRecords(received).at(-1))
  }
  await change('refresh_rate', row => row.getByRole('slider').fill(String(changes.refresh_rate)))
  await change('stream_freeze_spines', row => row.getByRole('switch').click())
  await sessionTab.click()
  await expect(page.locator('[data-action-id]').first()).toBeEnabled()
  await page.locator('.settings-scroll').evaluate(panel => { panel.scrollTop = panel.scrollHeight })
  await shot('settings-scrolled')
  await button('Resume').click()
  await expect(page.locator('[data-metric="fps"]')).not.toBeVisible()
  assert.equal(inputs().length, before)
  await button('Settings').click()
  await sessionTab.click()
  await button('Leave session').click()
  await page.getByText('Left session.', { exact: true }).waitFor()
  const checkSequence = (actual, expected, message) => {
    assert.equal(actual.length, expected.length, `${message} count`)
    assert(actual.every((value, index) => value === expected[index]), message)
  }
  checkSequence(sent.filter(m => m.type === 'join').map(m => m.layer), [prediction ? 'A' : 'B'], 'Join layer')
  assert.equal(sent.filter(m => m.type === 'firstFrame').length, 1)
  checkSequence(sent.filter(m => m.type === 'fallback').map(m => m.layer), prediction ? ['B'] : [], 'Fallback layer')
  assert.equal(new Set(received.filter(m => m.type === 'objects').map(m => m.frame)).size, 1)
  checkSequence(inputs().filter(m => m.action.kind === 'button').map(m => m.action.button + ':' + m.action.pressed), ['left:true', 'left:false'], 'Button edges')
  assert(inputs().every(m => !m.inputEcho && m.displayedRevision === 5))
  const results = received.filter(m => m.type === 'result')
  assert.equal(results.length, inputs().length, 'Control result count')
  assert(results.every(m => m.outcome === 'ok'), 'Unexpected control result outcome')
  assert.equal(predictorRequests, prediction ? 1 : 0, 'Prediction module request count')
  assert.equal(predictorResponses, prediction ? 1 : 0, 'Prediction module response count')
  assert.equal(predictorSuccesses, prediction ? 1 : 0, 'Successful prediction module response count')
  assert(sockets.every(url => url.startsWith(address.replace(/^http/, 'ws') + '/')), 'Unexpected host socket')
  assert.equal(sockets.filter(url => url.endsWith('/control')).length, 1)
  assert.equal(sockets.filter(url => url.endsWith('/ws')).length, 1)
  assert.equal(unexpectedRequests, 0, 'Unexpected requests outside the fixture origin')
  assert.equal(pageErrors, 0, 'Browser page errors')
  console.log('MOVEMENT_OK')
} finally {
  lines.close()
  process.stdin.destroy()
  await browser?.close()
  await server.close()
}
