// Run recorded ABI calls through the packaged worker, including its watchdog.
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium } from '@playwright/test'
import { build, preview } from 'vite'

const root = fileURLToPath(new URL('../', import.meta.url))
const rows = JSON.parse(readFileSync(process.argv[3], 'utf8'))
const guest = readFileSync(process.argv[2])
const outDir = mkdtempSync(join(root, '../.local/replay-'))
const config = { root, configFile: false, publicDir: false, logLevel: 'error' }
let server, browser
try {
  await build({ ...config, build: { outDir, rolldownOptions: { input: join(root, 'tests/predictor.html') } } })
  server = await preview({ ...config, build: { outDir }, preview: { host: '127.0.0.1', port: 0, strictPort: true } })
  browser = await chromium.launch({ headless: true })
  const page = await browser.newPage()
  await page.goto('http://127.0.0.1:' + server.httpServer.address().port + '/tests/predictor.html')
  const results = await page.evaluate(async ({ bytes, rows }) => {
    const outputs = []
    const WorkerBase = window.Worker
    window.Worker = class extends WorkerBase {
      constructor(...args) {
        super(...args)
        this.addEventListener('message', ({ data }) => {
          if (data.type === 'output') outputs.push(data.output)
        })
      }
    }
    let runner, pending, current, calls = 0, batches = 0, startup = 0
    try {
      for (const row of rows) {
        if (row.call === 1) {
          runner?.dispose()
          calls = 0
          pending = Promise.withResolvers()
          const start = performance.now()
          runner = new window.Predictor({
            current: () => current,
            ready: () => pending.resolve(),
            apply: () => batches++,
            fallback: () => pending.reject(Error('Worker fallback during ' + row.name + ' call ' + row.call)),
          })
          runner.startup(Uint8Array.from(bytes))
          await pending.promise
          startup = Math.max(startup, performance.now() - start)
        }
        pending = Promise.withResolvers()
        current = row.current
        if (++calls !== row.call || !runner.submit(row.input, row.bindings)) throw Error('Invalid replay order')
        await pending.promise
        if (outputs.at(-1) !== row.output) throw Error('Output mismatch at ' + row.name + ' call ' + row.call)
      }
    } finally { runner?.dispose() }
    return { batches, outputs: outputs.length, startup }
  }, { rows, bytes: [...guest] })
  assert(rows.length > 0 && results.outputs === rows.length && results.batches === rows.length)
  console.log('WEB_REPLAY', results.batches, 'bytes=' + guest.length, 'max_start_ms=' + results.startup)
} finally {
  await browser?.close()
  await server?.close()
  rmSync(outDir, { recursive: true, force: true })
}
