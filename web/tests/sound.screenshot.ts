import { execFileSync } from 'node:child_process'
import { once } from 'node:events'
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { createServer } from 'node:http'
import { createServer as createSecureServer } from 'node:https'
import { join } from 'node:path'
import { expect, test, type Page } from '@playwright/test'
import { build, preview } from 'vite'
import { WebSocketServer, type WebSocket } from 'ws'
// @ts-expect-error The distribution runner's header reader has no types.
import { siteHeaders } from './site-headers.mjs'

const root = join(import.meta.dirname, '..')
let directory: string
const base = '/render-stream/' + '01'.repeat(16)
const viewToken = 'ab'.repeat(32)
const credential = 'cd'.repeat(32)
const offer = {
  sessionVersion: 1, minor: 1, audio: true, players: true, gameId: 'fixture', streamVersions: [24],
  autoSeat: true, hostLobby: false,
  layers: [{ layer: 'C', features: [{ id: 'view', label: 'Live view' }], fallback: 'Required', requires: ['stream'] }],
}

// Loopback itself is a secure context even over HTTP. Give the local page
// a non-loopback name to exercise the package's main-thread sink too.
test.use({ ignoreHTTPSErrors: true, launchOptions: {
  args: ['--mute-audio', '--host-resolver-rules=MAP client.test 127.0.0.1'],
} })
test.beforeAll(async () => {
  const scratch = join(root, '../.local')
  mkdirSync(scratch, { recursive: true })
  directory = mkdtempSync(join(scratch, 'sound-'))
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-subj', '/CN=localhost',
    '-keyout', join(directory, 'key.pem'), '-out', join(directory, 'cert.pem')], { stdio: 'ignore' })
  await build({
    root, logLevel: 'error', build: { outDir: join(directory, 'site') },
    resolve: { alias: [{ find: /^@scenewire\/render-stream-client$/, replacement: join(root, 'tests/sound-picture.ts') }] },
  })
})
test.afterAll(() => { if (directory) rmSync(directory, { recursive: true, force: true }) })

async function scriptedHost(secure: boolean) {
  const tls = secure ? { cert: readFileSync(join(directory, 'cert.pem')), key: readFileSync(join(directory, 'key.pem')) } : undefined
  const files: string[] = []
  const site = await preview({
    plugins: [{ name: 'audio-requests', configurePreviewServer(server) {
      // Worklet fetches do not surface on Playwright's page request event.
      server.middlewares.use((req, _res, next) => {
        if (req.url && /^\/assets\/(audio|mixer\.worklet|transport\.worker)-/.test(req.url)) files.push(req.url)
        next()
      })
    } }],
    root, build: { outDir: join(directory, 'site') }, preview: {
      host: '127.0.0.1', port: 0, strictPort: true, allowedHosts: ['client.test'], https: tls,
      headers: siteHeaders(join(root, 'deploy/_headers')),
    },
  })
  const address = site.httpServer.address()
  if (!address || typeof address === 'string') throw Error('No client port')
  const origin = (secure ? 'https://127.0.0.1:' : 'http://client.test:') + address.port
  const host = tls ? createSecureServer(tls) : createServer()
  const sockets = new WebSocketServer({ server: host })
  let control: WebSocket
  let available = true
  const joins: boolean[] = []
  const audio: boolean[] = []
  const inputs: string[] = []
  const tracks: WebSocket[] = []
  const players = { revision: 1, nameEntry: true, players: [{ id: 'p1', name: 'Alex', devices: 0, joinable: true }] }
  host.on('request', (request, response) => {
    response.setHeader('Access-Control-Allow-Origin', origin)
    response.setHeader('Content-Type', 'application/json')
    response.end(JSON.stringify(request.url?.endsWith('/players.json') ? players : offer))
  })
  sockets.on('connection', (socket, request) => {
    if (request.url === '/client/session/control') {
      control = socket
      socket.on('message', bytes => {
        const record = JSON.parse(bytes.toString())
        const send = (data: object) => socket.send(JSON.stringify({ ...data, viewGeneration: record.viewGeneration }))
        if (record.type === 'join') {
          joins.push(record.audio)
          send({ type: 'seat', seatId: 'one', playerId: 'p1' })
          send({ type: 'access', allowed: true })
          send({ type: 'stream', presentationRevision: 1, descriptor: {
            protocol: 24, token: viewToken, resourceBase: base, url: base + '/ws',
            presentation: [640, 360], audio: { token: credential },
          } })
        } else if (record.type === 'audio') {
          audio.push(record.on)
          send({ type: 'audio', state: !record.on ? 'off' : available ? 'on' : 'unavailable' })
        } else if (record.type === 'input' && record.action.pressed) inputs.push(record.action.kind)
      })
    } else if (request.url === base + '/ws' && socket.protocol === 'picture') {
      socket.once('message', () => socket.send('ready'))
    } else if (request.url === base + '/ws' && socket.protocol === 'render-stream-audio.1') {
      tracks.push(socket)
      socket.once('message', bytes => {
        socket.send(JSON.stringify({
          type: 'track-ready', protocol: 'render-stream-audio/1', source: 1, kind: 'audio',
          format: 'gsw-audio/1', down_format: null, keepalive_ms: 30000, max_message_bytes: 4096,
          rate: { messages_per_second: 1000, burst: 2000 },
          audio: { clock_us: 0, rate: 48000, lane_block_frames: 512, codec: 'pcm16', godot: true, fmod: false, lanes: [] },
        }))
        socket.send(JSON.stringify({ type: 'audio-state', t: 0, s: 0, godot: { buses: [], voices: [] }, fmod: null }))
        host.emit('hello', JSON.parse(bytes.toString()))
      })
    }
  })
  host.listen(0, '127.0.0.1')
  await once(host, 'listening')
  const at = host.address()
  if (!at || typeof at === 'string') throw Error('No host port')
  return {
    origin, url: (secure ? 'https' : 'http') + '://127.0.0.1:' + at.port,
    joins, audio, inputs, tracks, files,
    async hear(action: () => Promise<unknown> | void) {
      const hello = once(host, 'hello')
      await action()
      expect((await hello)[0]).toMatchObject({ type: 'track-hello', protocol: 'render-stream-audio/1', credential })
    },
    disconnect() { control.close() },
    refuseSound() { available = false },
    async close() {
      for (const socket of sockets.clients) socket.terminate()
      sockets.close()
      host.close()
      await site.close()
    },
  }
}

async function settings(page: Page, reason?: string) {
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await page.getByRole('dialog', { name: 'Settings' }).waitFor()
  await page.evaluate(() => new Promise<void>(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))))
  const notice = page.locator('.panel-banner .sound-reason')
  if (reason) {
    await expect(notice).toHaveText(reason)
    await expect(notice).toBeInViewport({ ratio: 0.998 })
  }
  const tab = page.getByRole('tab', { name: 'Sound' })
  if (await tab.isVisible()) await tab.click()
  const sound = page.getByRole('switch', { name: 'Sound', exact: true })
  const volume = page.getByRole('slider', { name: 'Sound volume' })
  if (reason) {
    await volume.focus()
    await expect(volume).toBeFocused()
    await expect(notice).toHaveText(reason)
    await expect(notice).toBeInViewport({ ratio: 0.998 })
  }
  return { sound, volume, notice }
}

interface Probe { contexts: number; output?: GainNode; workers: number }
declare global { interface Window { soundProbe: Probe } }

for (const secure of [false, true]) {
  test('seat sound over ' + (secure ? 'HTTPS' : 'HTTP'), async ({ page }, info) => {
    const host = await scriptedHost(secure)
    await page.addInitScript(() => {
      const probe = window.soundProbe = { contexts: 0, workers: 0 } as Probe
      window.AudioContext = class extends AudioContext {
        constructor() { super(); probe.contexts++ }
        override createGain() { const gain = super.createGain(); probe.output ??= gain; return gain }
      }
      window.Worker = class extends Worker {
        private readonly audio: boolean
        constructor(url: string | URL, options?: WorkerOptions) {
          super(url, options)
          this.audio = String(url).includes('transport.worker-')
          if (this.audio) probe.workers++
        }
        override terminate() { super.terminate(); if (this.audio) probe.workers-- }
      }
    })
    const connect = async () => {
      await page.goto(host.origin)
      await page.getByLabel('Host address').fill(host.url)
      await page.getByRole('button', { name: 'Connect', exact: true }).click()
    }
    const canvas = page.locator('canvas.stream')
    const player = page.locator('#players button').first()
    const probe = () => page.evaluate(() => ({
      contexts: window.soundProbe.contexts, workers: window.soundProbe.workers,
      gain: window.soundProbe.output?.gain.value,
    }))
    try {
      await connect()
      expect(await page.evaluate(() => isSecureContext)).toBe(secure)
      await player.click()
      await expect(canvas).toBeVisible()
      expect(host.joins).toEqual([true])
      expect(host.audio).toEqual([])
      expect(host.files).toEqual([])
      expect((await probe()).contexts).toBe(0)
      const { sound, volume } = await settings(page)
      await expect(sound).not.toBeChecked()
      await expect(volume).toBeDisabled()
      await host.hear(() => sound.click())
      expect(await probe()).toEqual({ contexts: 1, workers: 1, gain: 1 })
      expect(host.files.map(path => path.split('-')[0]).sort()).toEqual(
        secure ? ['/assets/audio', '/assets/mixer.worklet', '/assets/transport.worker'] : ['/assets/audio', '/assets/transport.worker'])
      await volume.press('ArrowLeft')
      await volume.press('Enter')
      expect((await probe()).gain).toBeCloseTo(0.95)
      expect(host.audio).toEqual([true])
      const silent = once(host.tracks[0], 'close')
      await volume.press('Home')
      await volume.press('Enter')
      await silent
      await expect(sound).toBeChecked()
      await expect(volume).toBeEnabled()
      await host.hear(async () => { await volume.press('ArrowRight'); await volume.press('Enter') })
      expect((await probe()).gain).toBeCloseTo(0.05)

      const hide = (hidden: boolean) => page.evaluate(value => {
        Object.defineProperty(document, 'hidden', { value, configurable: true })
        document.dispatchEvent(new Event('visibilitychange'))
      }, hidden)
      const paused = once(host.tracks[1], 'close')
      await hide(true)
      await paused
      await host.hear(() => hide(false))
      expect(host.audio).toEqual([true, false, true, false, true])
      const old = once(host.tracks[2], 'close')
      await host.hear(() => host.disconnect())
      await old
      expect(host.joins).toEqual([true, true])
      expect(host.audio).toEqual([true, false, true, false, true, true])
      expect(await probe()).toMatchObject({ contexts: 1, workers: 1 })
      await expect(canvas).toHaveCount(1)
      await settings(page)
      await page.getByRole('tab', { name: 'Session' }).click()
      const left = once(host.tracks[3], 'close')
      await page.getByRole('button', { name: 'Leave session' }).click()
      await left
      expect((await probe()).workers).toBe(0)
      await expect(canvas).toHaveCount(0)

      await connect()
      // The saved-host screen also has this checkbox. Wait until this join
      // has offered a manual choice before enabling the next automatic join.
      await expect(player).toBeVisible()
      await page.getByLabel('Join automatically next time').check()
      await host.hear(() => player.click())
      expect((await probe()).gain).toBeCloseTo(0.05)
      await connect()
      await expect(canvas).toBeVisible()
      expect((await probe()).contexts).toBe(0)
      const { notice } = await settings(page, 'Tap to start the sound')
      if (!secure) await page.screenshot({ path: join(root, '../artifacts/web', `sound-tap-${info.project.name}.png`) })
      await page.keyboard.press('Escape')
      await canvas.focus()
      const touch = !!info.project.use.hasTouch
      await host.hear(() => touch ? canvas.tap() : page.keyboard.press('KeyA'))
      expect(host.inputs).toContain(touch ? 'button' : 'key')
      expect(await probe()).toMatchObject({ contexts: 1, workers: 1 })

      // The browser may suspend a previously unlocked context during a call.
      await page.evaluate(() => (window.soundProbe.output!.context as AudioContext).suspend())
      if (touch) await canvas.tap()
      else await page.keyboard.press('KeyB')
      await page.waitForFunction(() => window.soundProbe.output!.context.state === 'running')
      expect((await probe()).contexts).toBe(1)

      host.tracks.at(-1)!.close(4001, 'track-unauthorized')
      await settings(page, 'The sound connection was lost. Turn Sound off and on to try again.')
      if (!secure) await page.screenshot({ path: join(root, '../artifacts/web', `sound-lost-${info.project.name}.png`) })
      await volume.press('Home')
      await volume.press('Enter')
      await expect(notice).toHaveCount(0)
      host.refuseSound()
      await volume.press('ArrowRight')
      await volume.press('Enter')
      const unavailable = 'The host cannot send sound now. Turn Sound off and on to try again.'
      await expect(notice).toHaveText(unavailable)
      await expect(volume).toBeFocused()
      await page.keyboard.press('Escape')
      await settings(page, unavailable)
      await sound.click()
      await expect(notice).toHaveCount(0)
    } finally { await host.close() }
  })
}
