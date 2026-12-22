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
const batches = fixture('guest-batch')
const conformance = batches.conformance[0]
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
    const stats = window.stats = { active: 0, starts: 0, sent: 0, outputs: [], hold: false }
    const InstalledWorker = window.Worker
    window.Worker = class extends InstalledWorker {
      constructor(...args) {
        super(...args)
        stats.active++
        stats.starts++
        this.addEventListener('message', event => {
          if (event.data.type !== 'output') return
          stats.outputs.push(...event.data.outputs)
          if (stats.replayPose) {
            const identity = event.data.outputs[0].slice(0, 48)
            event.data.outputs[0] = identity + stats.replayPose.slice(48)
          }
          if (stats.corruptReplay) event.data.outputs[0] = '00'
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
    window.hidden = value => {
      Object.defineProperty(document, 'hidden', { configurable: true, value })
      document.dispatchEvent(new Event('visibilitychange'))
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
        pauses: 0, fallbacks: 0, mode: 'A', input, next: async () => {
          if (!events.length) await next.promise
          next = Promise.withResolvers()
          return events.shift()
        },
      }
      const runner = state.runner = new window.Predictor({
        current: () => state.current,
        apply: batch => state.batches.push(batch),
        ready: () => signal('ready'),
        suspended: () => state.pauses++,
        fallback: reason => {
          state.fallbacks++
          state.reason = reason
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
    window.send = (count = 1) => {
      const { input, bindings, runner } = window.state
      const job = Array.from({ length: count }, (_, i) => {
        const call = current.call + i + 1 - count
        return { input: input.slice(0, 24) + call.toString(16).padStart(2, '0') + input.slice(26), bindings }
      })
      window.state.sent = performance.now()
      return runner.submit(job)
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
  async function submit(count = 1) {
    assert.equal(await page.evaluate(n => window.send(n), count), true)
  }
  async function finish(failed = false) {
    if (failed) assert.equal(await page.evaluate(() => window.state.next()), 'fallback')
    const stopped = await page.evaluate(() => {
      const { runner, events, mode } = window.state
      const failed = runner.failed
      runner.dispose()
      runner.dispose()
      return { failed, events, mode, fallbacks: window.state.fallbacks, active: window.stats.active, accepted: window.send() }
    })
    assert.deepEqual(stopped, {
      failed, events: [], mode: failed ? 'B' : 'A', fallbacks: failed ? 1 : 0, active: 0, accepted: false,
    })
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

  await begin()
  await ready()
  const sent = await page.evaluate(pose => {
    window.stats.replayPose = pose
    return window.stats.sent
  }, batches['transform raise highlight'][0].input.output)
  await submit(2)
  await ready()
  await page.evaluate(() => { window.stats.replayPose = undefined })
  assert.equal(await page.evaluate(() => window.stats.sent), sent + 1)
  assert.deepEqual(await page.evaluate(() => window.stats.outputs.slice(-2).map(output => output.slice(24, 32))),
    ['03000000', '04000000'])
  assert.deepEqual(await page.evaluate(() => window.state.batches), [conformance.expected])
  await finish()

  // Replay validation cannot be skipped even when live evidence is gone.
  await begin()
  await ready()
  await page.evaluate(() => {
    window.stats.corruptReplay = true
    window.state.current = null
  })
  await submit(2)
  await finish(true)
  assert.equal(await page.evaluate(() => window.state.reason), 'invalid_batch')
  assert.deepEqual(await page.evaluate(() => window.state.batches), [])
  await page.evaluate(() => { window.stats.corruptReplay = false })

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
  await submit(2)
  await finish(true)
  await page.evaluate(() => { window.stats.late = false })
  assert.deepEqual(await page.evaluate(() => window.state.batches), [])

  await begin(moduleHex('import'))
  await finish(true)
  await begin()
  await ready()
  assert.deepEqual(await page.evaluate(() => {
    const before = window.stats.sent
    const { input, bindings, runner } = window.state
    return [runner.submit([{ input, bindings }, { input: '00', bindings: [] }]), window.stats.sent - before]
  }), [false, 0])
  await finish(true)
  // Insert a trap or negative length into just one step, selected by the
  // submitted call number at offset 12. The other step is valid.
  for (const call of [3, 4]) {
    for (const fault of ['00', '417f0f']) {
      const guard = '410028020c410' + call + '460440' + fault + '0b'
      const size = guard.length / 2
      const code = valid.replace('0a1e021900', '0a' + (30 + size).toString(16) + '02' + (25 + size).toString(16) + '00' + guard)
      await begin(code)
      await ready()
      await submit(2)
      await finish(true)
      assert.equal(await page.evaluate(() => window.state.reason), 'predictor_failed')
      assert.deepEqual(await page.evaluate(() => window.state.batches), [])
    }
  }
  await begin(short)
  await ready()
  await submit()
  await finish(true)

  // A worker that never receives initialization cannot disarm the startup timer.
  await page.evaluate(() => { window.stats.hold = true })
  await begin()
  await finish(true)
  assert.ok(await page.evaluate(() => window.state.elapsed >= 999))
  await page.evaluate(() => { window.stats.hold = false })

  // Hidden at startup, hidden during startup, then hidden during a job.
  // Repeated transitions do not duplicate workers or cancellation.
  await page.evaluate(() => window.hidden(true))
  await begin()
  assert.deepEqual(await page.evaluate(() => [window.stats.active, window.send()]), [0, false])
  assert.deepEqual(await page.evaluate(() => {
    const starts = window.stats.starts
    window.hidden(false)
    window.hidden(true)
    window.hidden(true)
    const paused = [window.stats.active, window.send()]
    window.hidden(false)
    window.hidden(false)
    return [...paused, window.stats.starts - starts, window.stats.active, window.send()]
  }), [0, false, 2, 1, false])
  await ready()
  const expected = []
  async function checkResumedJob() {
    await submit(2)
    await ready()
    expected.push(conformance.expected)
    assert.deepEqual(await page.evaluate(() => window.state.batches), expected)
  }
  await checkResumedJob()
  for (let cycle = 0; cycle < 2; cycle++) {
    // Hide in the same task as submission, before the reply can be delivered.
    assert.deepEqual(await page.evaluate(() => {
      const pauses = window.state.pauses
      const starts = window.stats.starts
      const sent = window.send(2)
      window.hidden(true)
      window.hidden(true)
      const paused = [window.stats.active, window.send(), window.state.pauses - pauses]
      window.hidden(false)
      window.hidden(false)
      return [sent, ...paused, window.stats.starts - starts, window.stats.active, window.send()]
    }), [true, 0, false, 1, 1, 1, false])
    await ready()
    assert.deepEqual(await page.evaluate(() => window.state.batches), expected)
    await checkResumedJob()
  }
  await finish()

  await begin(moduleHex('loop at runtime'))
  await ready()
  const beforeResume = await page.evaluate(() => {
    const starts = window.stats.starts
    window.hidden(true)
    window.hidden(false)
    return starts
  })
  await ready()
  await submit(2)
  assert.equal(await page.evaluate(() => window.state.next()), 'fallback')
  assert.ok(await page.evaluate(() => window.state.elapsed >= 31))
  assert.deepEqual(await page.evaluate(() => {
    window.hidden(true)
    window.hidden(false)
    return [window.stats.starts, window.stats.active, window.state.reason, window.state.fallbacks,
      window.state.events, window.state.batches, window.send()]
  }), [beforeResume + 1, 0, 'timeout', 1, [], [], false])
  await page.evaluate(() => window.state.runner.dispose())
  checks++

  await page.evaluate(() => window.hidden(true))
  await begin()
  await page.evaluate(() => { window.state.runner.dispose(); window.hidden(false) })
  await finish()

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
