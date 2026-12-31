import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { chromium } from '@playwright/test'
import { createServer } from 'vite'
import { startHub, stopFixtures } from './session-fixture.mjs'

const [out, rs] = process.argv.slice(2)
const root = fileURLToPath(new URL('../', import.meta.url))
const server = await createServer({ root, server: { host: '127.0.0.1', port: 0, strictPort: true } })
let browser
try {
  await server.listen()
  const origin = 'http://127.0.0.1:' + server.httpServer.address().port
  const port = await startHub(out, rs, {
    XDG_DATA_HOME: out + '/data', GRC_ROOT_SIZE: 'presentation:640x360', GRC_LIVE_ALLOWED_ORIGINS: origin,
    GRC_ITEM_META: 'groups', GRC_SHADER_POLICY: 'source',
  }, out)
  browser = await chromium.launch({ headless: true, args: ['--enable-unsafe-swiftshader'] })
  const page = await browser.newPage()
  page.on('pageerror', error => console.error(error))
  page.on('console', message => console.log(message.text()))
  await page.exposeFunction('fire', () => writeFileSync(out + '/fire', ''))
  await page.goto(origin + '/tests/motion.html')
  const result = await page.evaluate(async endpoint => {
    const { checkMotion } = await import('/tests/motion-browser.js')
    return checkMotion(endpoint)
  }, {
    url: 'ws://127.0.0.1:' + port + '/render-stream', resourceBase: 'http://127.0.0.1:' + port,
    token: readFileSync(out + '/evidence/live-token', 'utf8').trim(), protocol: 24, presentation: [640, 360],
  })
  console.log('Web motion', result)
} finally {
  await browser?.close()
  stopFixtures()
  await server.close()
}
