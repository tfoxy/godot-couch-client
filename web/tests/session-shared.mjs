// Prepare a real web client. The receiver echoes its negotiated stream ID on each applied ack.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { chromium, expect } from '@playwright/test'
import { preview } from 'vite'
import { sessionOptions, sessionPage } from '../../scripts/lib/session-http.mjs'
import { siteHeaders } from './site-headers.mjs'

const [cert, key, dist, , size] = process.argv.slice(2)
const [width, height] = size.split('x').map(Number)
const server = await preview({
  root: 'web', build: { outDir: dist },
  preview: {
    host: '127.0.0.1', port: 0, strictPort: true, headers: siteHeaders('web/deploy/_headers'),
    https: { cert: readFileSync(cert), key: readFileSync(key) },
  },
})
const origin = 'https://127.0.0.1:' + server.httpServer.address().port
const lines = createInterface({ input: process.stdin })
const commands = lines[Symbol.asyncIterator]()
let browser
try {
  console.log('SHARED_ORIGIN ' + origin)
  browser = await chromium.launch(sessionOptions(origin, false))
  const page = await sessionPage(browser, origin, false, { viewport: { width, height } })
  const button = name => page.getByRole('button', { name, exact: true })
  let applied, layer
  page.on('websocket', socket => {
    socket.on('framesent', ({ payload }) => {
      if (typeof payload !== 'string') return
      const message = JSON.parse(payload)
      if (message.type === 'join') layer = message.layer
      if (message.type === 'ack' && message.stage === 'applied') applied.resolve(message.stream_id)
    })
  })
  await page.goto(origin)
  for await (const command of commands) {
    if (command.startsWith('https://')) {
      await page.getByLabel('Host address').fill(command)
      await button('Connect').click()
      await expect(button('Join')).toBeVisible()
      await page.getByLabel('Player name').fill('Alex')
      console.log('SHARED_READY')
    } else if (command === 'mark') {
      console.log('SHARED_MARK ' + await page.evaluate(() => Math.round(performance.now() * 1000)))
    } else if (command === 'prepare-leave') {
      await button('Settings').click()
      await page.getByRole('tab', { name: 'Session' }).click()
      await expect(button('Leave session')).toBeVisible()
      console.log('SHARED_READY')
    } else if (command === 'leave') {
      // Activate prepared buttons without waiting on extra animation frames.
      await button('Leave session').evaluate(element => element.click())
      await expect(page.getByRole('status')).toHaveText('Left session.')
      console.log('SHARED_LEFT')
    } else if (command === 'join') {
      layer = undefined
      applied = Promise.withResolvers()
      await button('Join').evaluate(element => element.click())
      await page.locator('.shell .settings-button').waitFor({ timeout: 15000 })
      assert.equal(layer, 'C')
      console.log('SHARED_PLAYING ' + await applied.promise)
    } else if (command === 'stop') break
    else throw Error('Unexpected command')
  }
} finally {
  lines.close()
  await browser?.close()
  await server.close()
}
