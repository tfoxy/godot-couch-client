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
  expect(requests).toEqual(['https://host.example/client/session/offer.json'])
  await page.screenshot({ path: fileURLToPath(new URL('../../artifacts/web/entry-' + info.project.name + '.png', import.meta.url)) })
})
