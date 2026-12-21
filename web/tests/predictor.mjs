// Build the installed worker and validator, then exercise them in a real browser.
// Run from the repository root after scripts/build-core-wasm.sh.
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium } from '@playwright/test'
import { build, preview } from 'vite'

const root = fileURLToPath(new URL('../', import.meta.url))
const fixture = name => JSON.parse(readFileSync(join(root, '../docs/vectors/session', name + '.json'), 'utf8'))
const modules = fixture('guest-module')
const conformance = fixture('guest-batch').conformance[0]
const moduleHex = name => modules[name][0].input.module
const valid = moduleHex('conformance')
// Change the valid step's result length from 32 to 31, leaving a legal module.
const short = valid.replace(/41200b02000b$/, '411f0b02000b')
assert.notEqual(short, valid)
const scratch = join(root, '../.local')
mkdirSync(scratch, { recursive: true })
const outDir = mkdtempSync(join(scratch, 'predictor-'))
const config = { root, configFile: false, publicDir: false, logLevel: 'error' }
let server, browser
const watchdog = setTimeout(() => {
  console.error('Browser predictor checks did not complete')
  process.exit(1)
}, 60000)
try {
  await build({ ...config, build: { outDir, rolldownOptions: { input: join(root, 'tests/predictor.html') } } })
  server = await preview({ ...config, build: { outDir }, preview: { host: '127.0.0.1', port: 0, strictPort: true } })
  const origin = 'http://127.0.0.1:' + server.httpServer.address().port
  browser = await chromium.launch({ headless: true })
  const page = await browser.newPage()
  const failures = []
  page.on('pageerror', error => failures.push(error.message))
  page.on('request', request => {
    if (new URL(request.url()).origin !== origin) failures.push('Unexpected request: ' + request.url())
  })
  await page.goto(origin + '/tests/predictor.html')
  await page.evaluate(({ input, bindings, current }) => {
    const stats = window.stats = { active: 0, sent: 0, outputs: [], hold: false }
    const InstalledWorker = window.Worker
    window.Worker = class extends InstalledWorker {
      constructor(...args) {
        super(...args)
        stats.active++
        this.addEventListener('message', event => {
          if (event.data.type !== 'output') return
          stats.outputs.push(event.data.output)
          if (stats.late) event.data.completed += 100
          // Hold the main thread after the real worker posted its reply.
          // This listener runs before the runner's message handler.
          if (stats.block) {
            const until = performance.now() + 50
            while (performance.now() < until) { /* simulate a long draw */ }
          }
        })
      }
      postMessage(...args) {
        if (!stats.hold) {
          stats.sent++
          super.postMessage(...args)
        }
      }
      terminate() {
        stats.active--
        super.terminate()
      }
    }
    window.begin = hex => {
      const events = []
      let next = Promise.withResolvers()
      // Keep the latest input evidence with its owner until submit succeeds.
      const signal = kind => {
        events.push(kind)
        next.resolve()
      }
      const state = window.state = {
        events, batches: [], current: structuredClone(current), bindings: structuredClone(bindings),
        mode: 'A', input, next: async () => {
          if (!events.length) await next.promise
          next = Promise.withResolvers()
          return events.shift()
        },
      }
      const runner = state.runner = new window.Predictor({
        current: () => state.current,
        apply: batch => state.batches.push(batch),
        ready: () => signal('ready'),
        fallback: () => {
          state.elapsed = performance.now() - state.sent
          state.mode = 'B'
          signal('fallback')
        },
      })
      const bytes = Uint8Array.from(hex.match(/../g), pair => Number.parseInt(pair, 16))
      state.sent = performance.now()
      runner.startup(bytes)
      bytes.fill(0)
    }
    window.send = () => {
      window.state.sent = performance.now()
      return window.state.runner.submit(window.state.input, window.state.bindings)
    }
  }, conformance.input)

  let checks = 0
  async function begin(hex = valid) {
    await page.evaluate(raw => window.begin(raw), hex)
  }
  async function ready() {
    assert.equal(await page.evaluate(() => window.state.next()), 'ready')
    assert.equal(await page.evaluate(() => window.state.runner.ready), true)
  }
  async function submit() {
    assert.equal(await page.evaluate(() => window.send()), true)
  }
  async function finish(failed = false) {
    if (failed) assert.equal(await page.evaluate(() => window.state.next()), 'fallback')
    const stopped = await page.evaluate(() => {
      const { runner, events, mode } = window.state
      const failed = runner.failed
      runner.dispose()
      runner.dispose()
      return { failed, events, mode, active: window.stats.active, accepted: window.send() }
    })
    assert.deepEqual(stopped, { failed, events: [], mode: failed ? 'B' : 'A', active: 0, accepted: false })
    checks++
  }

  await begin()
  await ready()
  const counts = await page.evaluate(() => {
    const before = window.stats.sent
    const first = window.send()
    const busy = window.send()
    // In-flight validation must use the retained bindings, even if the caller recycles its array.
    window.state.bindings[0].visual = 'replacement'
    return [first, busy, window.stats.sent - before]
  })
  assert.deepEqual(counts, [true, false, 1])
  await ready()
  assert.deepEqual(await page.evaluate(() => window.state.batches), [conformance.expected])
  assert.deepEqual(await page.evaluate(() => window.stats.outputs), [conformance.input.output])
  await finish()

  await begin()
  await ready()
  await page.evaluate(() => {
    window.send()
    window.state.current.sequence++
  })
  await ready()
  assert.deepEqual(await page.evaluate(() => window.state.batches), [])
  await page.evaluate(() => { window.state.current.sequence-- })
  await submit()
  await ready()
  assert.deepEqual(await page.evaluate(() => window.state.batches), [conformance.expected])
  await finish()

  // Delivery and validation can happen long after a timely completion.
  await begin()
  await ready()
  await page.evaluate(() => { window.stats.block = true })
  await submit()
  await ready()
  await page.evaluate(() => { window.stats.block = false })
  assert.deepEqual(await page.evaluate(() => window.state.batches), [conformance.expected])
  await finish()

  // Even when delivered before the watchdog, an over-budget completion fails.
  await begin()
  await ready()
  await page.evaluate(() => { window.stats.late = true })
  await submit()
  await finish(true)
  await page.evaluate(() => { window.stats.late = false })
  assert.deepEqual(await page.evaluate(() => window.state.batches), [])

  await begin(moduleHex('import'))
  await finish(true)
  await begin()
  await ready()
  assert.equal(await page.evaluate(() => window.state.runner.submit('00', [])), false)
  await finish(true)
  for (const code of [moduleHex('trap at runtime'), short]) {
    await begin(code)
    await ready()
    await submit()
    await finish(true)
    assert.deepEqual(await page.evaluate(() => window.state.batches), [])
  }

  // A worker that never receives initialization cannot disarm the startup timer.
  await page.evaluate(() => { window.stats.hold = true })
  await begin()
  await finish(true)
  assert.ok(await page.evaluate(() => window.state.elapsed >= 999))
  await page.evaluate(() => { window.stats.hold = false })

  await begin(moduleHex('loop at runtime'))
  await ready()
  await submit()
  await finish(true)
  assert.ok(await page.evaluate(() => window.state.elapsed >= 31))

  await begin()
  await ready()
  await page.evaluate(() => {
    window.send()
    Object.defineProperty(document, 'hidden', { configurable: true, value: true })
    document.dispatchEvent(new Event('visibilitychange'))
    delete document.hidden
    document.dispatchEvent(new Event('visibilitychange'))
  })
  await finish(true)
  assert.deepEqual(await page.evaluate(() => window.state.batches), [])

  await begin()
  await ready()
  await page.evaluate(() => window.dispatchEvent(new Event('pagehide')))
  await finish(true)

  await page.evaluate(raw => {
    window.begin(raw)
    window.state.runner.dispose()
  }, valid)
  await finish()
  await begin()
  await ready()
  await page.evaluate(() => {
    window.send()
    window.state.runner.dispose()
  })
  await finish()
  assert.deepEqual(await page.evaluate(() => window.state.batches), [])
  assert.deepEqual(failures, [])
  console.log('Predictor browser:', checks, 'cases passed, 0 workers remaining')
} finally {
  clearTimeout(watchdog)
  await browser?.close()
  await server?.close()
  rmSync(outDir, { recursive: true, force: true })
}
