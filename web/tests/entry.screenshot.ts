import { expect, test } from '@playwright/test'
import { preview, type PreviewServer } from 'vite'
import { fileURLToPath } from 'node:url'
import { receiverVersion } from '../receiver-version'

let server: PreviewServer
let origin: string

test.beforeAll(async () => {
  server = await preview({
    root: fileURLToPath(new URL('../', import.meta.url)),
    preview: { host: '127.0.0.1', port: 0, strictPort: true },
  })
  const address = server.httpServer?.address()
  if (!address || typeof address === 'string') throw new Error('No local client origin')
  origin = 'http://127.0.0.1:' + address.port
})
test.afterAll(async () => { await server?.close() })

test('dedicated entry requests the offer without loading the host application', async ({ page }, info) => {
  const requests: string[] = []
  await page.route('https://host.example/**', async route => {
    requests.push(route.request().url())
    await route.fulfill({ headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
    } })
  })
  await page.goto(origin)
  const version = receiverVersion(fileURLToPath(new URL('../public/receiver', import.meta.url)))
  const files = await page.evaluate(async version => {
    const names = ['build.json', 'rs_gsw_wasm_client.js', 'rs_gsw_wasm_bg.wasm', 'basis-worker.js', 'basis_transcoder.wasm']
    return Promise.all(names.map(async name => {
      const response = await fetch('/receiver/' + version + '/' + name)
      return response.ok && !response.headers.get('Content-Type')?.includes('html') && (await response.arrayBuffer()).byteLength > 0
    }))
  }, version)
  expect(files).toEqual([true, true, true, true, true])
  await page.getByLabel('Host address').fill('https://host.example')
  await page.getByRole('button', { name: 'Check host' }).click()
  await expect(page.getByRole('status')).toHaveText('Live view')
  expect(requests).toEqual(['https://host.example/client/session/offer.json?minor=1'])
  await page.screenshot({ path: fileURLToPath(new URL('../../artifacts/web/entry-' + info.project.name + '.png', import.meta.url)) })
})

test('submits bare local addresses with and without a port', async ({ page }, info) => {
  const requests: string[] = []
  await page.route('http://192.168.1.5:*/**', async route => {
    requests.push(route.request().url())
    await route.fulfill({ headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [
        { layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] },
        { layer: 'B', features: [{ id: 'controls', label: 'Controls' }], fallback: 'Live view only',
          requires: ['profile', 'movement'], schema: 1, bytes: 1, sha256: '0'.repeat(64) },
      ],
    } })
  })
  await page.goto(origin)
  const join = page.getByRole('button', { name: 'Join', exact: true })
  const warning = page.getByText('Unencrypted local connection')
  for (const address of ['192.168.1.5', '192.168.1.5:13338']) {
    await page.getByLabel('Host address').fill(address)
    await expect(warning).toBeHidden()
    await page.getByRole('button', { name: 'Check host' }).click()
    await expect(join).toBeVisible()
    await expect(warning).toBeVisible()
  }
  expect(requests).toEqual([13337, 13338].map(port => 'http://192.168.1.5:' + port + '/client/session/offer.json?minor=1'))
  const capture = (suffix: string) => page.screenshot({
    path: fileURLToPath(new URL('../../artifacts/web/entry-http-' + info.project.name + suffix + '.png', import.meta.url)),
  })
  const entry = page.locator('.entry')
  await entry.evaluate(element => { element.scrollTop = 0 })
  await expect(warning).toBeInViewport({ ratio: 1 })
  await expect(join).toBeInViewport({ ratio: 1 })
  await capture('')
  if (await entry.evaluate(element => element.scrollHeight > element.clientHeight)) {
    await entry.evaluate(element => { element.scrollTop = element.scrollHeight })
    await capture('-scrolled')
  }
})

test('keeps the unencrypted warning beside Join at every scroll position', async ({ page }) => {
  await page.route('http://192.168.1.5:13337/**', route => route.fulfill({
    headers: { 'Access-Control-Allow-Origin': origin }, json: {
      gameId: 'example', sessionVersion: 1, streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
    },
  }))
  await page.addInitScript(() => localStorage.setItem('couch-client.saved-hosts', JSON.stringify(
    Array.from({ length: 20 }, (_, i) => ({ origin: 'https://host' + i + '.example', lastUse: i })))))
  await page.goto(origin)
  await page.getByLabel('Host address').fill('192.168.1.5')
  await page.getByLabel('Player name').fill('Alex')
  const entry = page.locator('.entry')
  const check = page.getByRole('button', { name: 'Check host' })
  await check.evaluate(button => {
    button.closest('.entry')!.scrollTop += button.getBoundingClientRect().top - 4
  })
  expect((await check.boundingBox())!.y).toBeCloseTo(4, 0)
  // A DOM click avoids Playwright moving the button into view first.
  await check.evaluate(button => (button as HTMLButtonElement).click())
  const join = page.getByRole('button', { name: 'Join', exact: true })
  const warning = page.getByText('Unencrypted local connection')
  await expect(join).toBeInViewport({ ratio: 1 })
  await expect(warning).toBeInViewport({ ratio: 1 })
  for (const part of [0, 0.25, 0.5, 0.75, 1]) {
    await entry.evaluate((element, part) => {
      element.scrollTop = part * (element.scrollHeight - element.clientHeight)
    }, part)
    await expect(join).toBeInViewport({ ratio: 1 })
    await expect(warning).toBeInViewport({ ratio: 1 })
  }
})
