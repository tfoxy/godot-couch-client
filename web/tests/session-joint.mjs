// Each device has its own browser. The first serves the installed site for all of them.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { chromium, expect } from '@playwright/test'
import { preview } from 'vite'
import { sessionOptions, sessionPage } from '../../scripts/lib/session-http.mjs'
import { siteHeaders } from './site-headers.mjs'

const [cert, key, dist, , size] = process.argv.slice(2)
const [width, height] = size.split('x').map(Number)
const lines = createInterface({ input: process.stdin })
const commands = lines[Symbol.asyncIterator]()
let browser, server
try {
  let origin = (await commands.next()).value
  if (origin === 'serve') {
    server = await preview({
      root: 'web', build: { outDir: dist },
      preview: {
        host: '127.0.0.1', port: 0, strictPort: true, headers: siteHeaders('web/deploy/_headers'),
        https: { cert: readFileSync(cert), key: readFileSync(key) },
      },
    })
    origin = 'https://127.0.0.1:' + server.httpServer.address().port
    console.log('JOINT_ORIGIN ' + origin)
  }
  const options = sessionOptions(origin, false)
  options.args.push('--mute-audio')
  browser = await chromium.launch(options)
  const page = await sessionPage(browser, origin, false, { viewport: { width, height }, hasTouch: true })
  const button = name => page.getByRole('button', { name, exact: true })
  let applied, layer, touch
  page.on('websocket', socket => {
    socket.on('framesent', ({ payload }) => {
      if (typeof payload !== 'string') return
      const message = JSON.parse(payload)
      if (message.type === 'join') layer = message.layer
      if (message.type === 'fallback') throw Error('Lost layer ' + layer)
      if (message.type === 'ack' && message.stage === 'applied') applied.resolve(message.stream_id)
    })
  })
  await page.goto(origin)
  console.log('JOINT_READY')
  for await (const line of commands) {
    const [command, first, second] = line.split(' ')
    if (command === 'join') {
      await button('Settings').click()
      await page.getByRole('tab', { name: 'Controls' }).click()
      const toggle = page.getByRole('switch', { name: first === 'C' ? 'Extra controls' : 'Local prediction' })
      if (first !== 'A' && await toggle.count() && await toggle.isChecked()) await toggle.click()
      await button('Close').click()
      await page.getByLabel('Host address').fill(second)
      await button('Connect').click()
      await expect(button('Join')).toBeVisible()
      await page.getByLabel('Player name').fill('Alex')
      layer = undefined
      applied = Promise.withResolvers()
      await button('Join').click()
      await page.locator('.shell .settings-button').waitFor({ timeout: 15000 })
      assert.equal(layer, first)
      console.log('JOINT_PLAYING ' + layer + ' ' + await applied.promise)
    } else if (command === 'sound') {
      const { checkSound } = await import('./session-sound.mjs')
      await checkSound(page)
    } else if (command === 'tap') {
      await page.touchscreen.tap(Number(first), Number(second))
    } else if (['down', 'move', 'up'].includes(command)) {
      touch ??= await page.context().newCDPSession(page)
      await touch.send('Input.dispatchTouchEvent', {
        type: { down: 'touchStart', move: 'touchMove', up: 'touchEnd' }[command],
        touchPoints: command === 'up' ? [] : [{ x: Number(first), y: Number(second) }],
      })
    } else if (command === 'stop') break
    else throw Error('Unexpected command ' + command)
  }
} finally {
  lines.close()
  await browser?.close()
  await server?.close()
}
