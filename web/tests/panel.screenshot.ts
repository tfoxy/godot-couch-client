import { mkdir } from 'node:fs/promises'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { expect, test, type Page, type TestInfo } from '@playwright/test'
import { createServer, type ViteDevServer } from 'vite'

const artifacts = fileURLToPath(new URL('../../artifacts/web/', import.meta.url))
const root = fileURLToPath(new URL('../', import.meta.url))
let server: ViteDevServer
let origin: string

test.beforeAll(async () => {
  server = await createServer({ root, server: { host: '127.0.0.1', port: 0, strictPort: true } })
  await server.listen()
  const address = server.httpServer?.address()
  if (!address || typeof address === 'string') throw new Error('Vite did not listen on a TCP port')
  origin = `http://127.0.0.1:${address.port}`
  await mkdir(artifacts, { recursive: true })
})

test.afterAll(async () => { await server?.close() })

async function capture(page: Page, info: TestInfo, name: string) {
  const image = await page.screenshot({ path: join(artifacts, `${name}-${info.project.name}.png`), scale: 'device' })
  const viewport = page.viewportSize()!
  const scale = info.project.use.deviceScaleFactor ?? 1
  expect(image.readUInt32BE(16)).toBe(Math.round(viewport.width * scale))
  expect(image.readUInt32BE(20)).toBe(Math.round(viewport.height * scale))
}

async function openPanel(page: Page, scenario = 'good') {
  await page.goto(`${origin}/fixture.html?metrics=${scenario}`)
  const settings = page.getByRole('button', { name: 'Settings', exact: true })
  await expect(settings).toBeVisible()
  await expect(page.locator('.stats-pill')).toHaveCount(0)
  await settings.click()
  await expect(page.getByRole('dialog', { name: 'Settings' })).toBeVisible()
  await expect(page.getByRole('button', { name: 'Advanced' })).toHaveAttribute('aria-expanded', 'false')
  await expect(page.locator('.stats-strip .metric-reading').nth(1)).toContainText(scenario === 'bad-network' ? '132 ms' : '18 ms')
}

test('panel layout and touch targets', async ({ page }, info) => {
  await openPanel(page)
  const panel = page.getByRole('dialog', { name: 'Settings' })
  const box = (await panel.boundingBox())!
  const viewport = page.viewportSize()!
  expect(box.x + box.width).toBeCloseTo(viewport.width, 0)
  expect(box.y + box.height).toBeCloseTo(viewport.height, 0)
  if (viewport.height > viewport.width) {
    expect(box.width).toBeCloseTo(viewport.width, 0)
    const handle = page.getByRole('button', { name: 'Expand settings sheet' })
    await expect(handle).toBeVisible()
    const handleBox = (await handle.boundingBox())!
    const x = handleBox.x + handleBox.width / 2
    const y = handleBox.y + handleBox.height / 2
    await page.mouse.move(x, y)
    await page.mouse.down()
    await page.mouse.move(x, y - 65, { steps: 5 })
    await page.mouse.up()
    await expect(page.getByRole('button', { name: 'Reduce settings sheet' })).toBeVisible()
    const tallBox = (await panel.boundingBox())!
    expect(tallBox.height).toBeGreaterThan(box.height)
    await page.getByRole('button', { name: 'Reduce settings sheet' }).click()
  } else {
    expect(box.y).toBe(0)
    expect(box.width).toBeLessThan(viewport.width)
  }
  const targets = await panel.locator('button, select, input').all()
  for (const target of targets) {
    if (!await target.isVisible()) continue
    const targetBox = (await target.boundingBox())!
    expect(targetBox.width).toBeGreaterThanOrEqual(44)
    expect(targetBox.height).toBeGreaterThanOrEqual(44)
  }
  for (const key of ['custom_scale', 'touch_feedback']) {
    const row = panel.locator(`[data-setting-key="${key}"]`)
    const offsets = await row.evaluate(element => {
      const left = (selector: string) => {
        const range = document.createRange()
        range.selectNodeContents(element.querySelector(selector)!)
        return range.getBoundingClientRect().left
      }
      return [left('.setting-help'), left('.applies-label')]
    })
    expect(offsets[0]).toBeCloseTo(offsets[1], 1)
  }
  await expect(page.locator('.stats-strip [data-metric="fps"] .metric-reading')).toContainText('of 30')
  await capture(page, info, 'panel')
})

test('Advanced expanded after scrolling', async ({ page }, info) => {
  await openPanel(page)
  const toggle = page.getByRole('button', { name: 'Advanced' })
  await toggle.scrollIntoViewIfNeeded()
  await toggle.click()
  await expect(toggle).toHaveAttribute('aria-expanded', 'true')
  const scroll = page.locator('.settings-scroll')
  const offset = await scroll.evaluate(element => {
    element.scrollTop = element.scrollHeight
    return element.scrollTop
  })
  expect(offset).toBeGreaterThan(0)
  await expect(page.getByText('Cache assets', { exact: true })).toBeInViewport()
  await expect(page.locator('.stats-strip')).not.toBeInViewport()
  await capture(page, info, 'advanced')
})

test('commits a refresh rate drag after rendering its preview', async ({ page }) => {
  await openPanel(page)
  const row = page.locator('[data-setting-key="refresh_rate"]')
  const input = row.locator('input')
  const balanced = page.getByRole('button', { name: /Balanced/ })
  await expect(input).toHaveValue('30')
  await expect(balanced).toHaveAttribute('aria-pressed', 'true')
  await input.scrollIntoViewIfNeeded()
  const box = (await input.boundingBox())!
  const y = box.y + box.height / 2
  await page.mouse.move(box.x + box.width / 3, y)
  await page.mouse.down()
  await page.mouse.move(box.x + box.width * 2 / 3, y)
  await page.evaluate(() => new Promise<void>(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
  await expect(input).toHaveValue('45', { timeout: 1000 })
  await expect(row.locator('output')).toHaveText('45')
  await page.mouse.up()
  await expect(input).toHaveValue('45')
  await expect(balanced).toHaveAttribute('aria-pressed', 'false')
  await page.getByRole('button', { name: 'Close settings' }).click()
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await expect(input).toHaveValue('45')
  await expect(row.locator('output')).toHaveText('45')
})

async function enablePill(page: Page, scenario: string) {
  await openPanel(page, scenario)
  await page.getByRole('switch', { name: 'Show stats pill' }).click()
  await page.getByRole('button', { name: 'Close settings' }).click()
  const pill = page.getByRole('button', { name: /Connection health,/ })
  const latency = scenario === 'bad-network' ? 180 : 74
  await expect(pill).toHaveText(new RegExp(`^\\d+ FPS\\s*·\\s*Input ${latency} ms$`))
  return pill
}

test('opt-in stats pill on the game', async ({ page }, info) => {
  const requests: string[] = []
  page.on('request', request => {
    if (request.resourceType() === 'fetch' && new URL(request.url()).pathname.endsWith('couch_client_core_wasm_bg.wasm')) {
      requests.push(request.url())
    }
  })
  const pill = await enablePill(page, 'good')
  expect(requests).toHaveLength(1)
  const box = (await pill.boundingBox())!
  const settingsBox = (await page.getByRole('button', { name: 'Settings', exact: true }).boundingBox())!
  expect(box.height).toBeGreaterThanOrEqual(44)
  expect(box.x + box.width <= settingsBox.x || box.y >= settingsBox.y + settingsBox.height).toBe(true)
  await capture(page, info, 'pill')
})

test('bad-network health card', async ({ page }, info) => {
  const pill = await enablePill(page, 'bad-network')
  await pill.click()
  const card = page.getByRole('dialog', { name: 'Connection health' })
  await expect(card.getByRole('heading')).toHaveText('Your network is the slow link.')
  const network = card.locator('[data-metric="network"]')
  await expect(network).toContainText('132 ms')
  await expect(network).toContainText('p95 134 ms', { timeout: 8_000 })
  const fps = card.locator('[data-metric="fps"]')
  await expect(fps).toContainText('of 30')
  await expect(fps).toContainText(/\d+ samples/)
  await expect(fps).not.toContainText(/p50|p95/)
  await expect(card.locator('.health-fixes')).toHaveCount(0)
  await expect(card.getByText('Move closer to your router or use a more stable connection.')).toBeInViewport()
  await expect(card.getByRole('button', { name: /All settings/ })).toBeInViewport()
  for (const target of await card.getByRole('button').all()) {
    const box = (await target.boundingBox())!
    expect(box.width).toBeGreaterThanOrEqual(44)
    expect(box.height).toBeGreaterThanOrEqual(44)
  }
  await capture(page, info, 'health')
})
