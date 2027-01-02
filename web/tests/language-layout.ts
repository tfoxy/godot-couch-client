// mise exec -- node web/tests/language-layout.ts [--pictures]
import { chromium, type Browser, type Page } from '@playwright/test'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { createServer } from 'vite'
import { languages } from '../src/locale.ts'

const output = join(import.meta.dirname, '../../.local/languages/web')
const sizes = [[1280, 720, 1], [2400, 1080, 2.7], [1080, 2400, 2.7]]
const failures: string[] = []
const widths: Record<string, Record<string, number>> = {}
const pictures = new Set<string>()

// Runs in Chromium. Compare actual line fragments (including anonymous text),
// and measure the natural width in the same font before line breaking.
async function measure(selector: string) {
  await document.fonts.ready
  await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
  const root = document.querySelector<HTMLElement>(selector)!
  const faults = new Set<string>()
  const ctx = document.createElement('canvas').getContext('2d')!
  let widest = 0
  const shown = (element: HTMLElement) => element.checkVisibility({ visibilityProperty: true }) &&
    !element.closest('.segment-measure, .visually-hidden, .unseen')
  const name = (element: HTMLElement) => element.id || element.className || element.tagName
  const controls = [...root.querySelectorAll<HTMLElement>('button, input, a, select')].filter(shown)
  const fragments: [HTMLElement, DOMRect][] = []
  const texts: [HTMLElement, DOMRect][] = []
  // Japanese, Chinese and Thai have no spaces between words.
  const spaced = !['ja', 'zh-Hans', 'th'].includes(document.documentElement.lang)
  const scroller = (element: HTMLElement) => {
    for (let box = element.parentElement; box; box = box.parentElement)
      if (/auto|scroll/.test(getComputedStyle(box).overflowY + getComputedStyle(box).overflowX)) return box
    return null
  }
  /** A line may break at a space and after a hyphen, never inside a word. */
  function unbroken(element: HTMLElement, node: Node) {
    // Addresses and names are not labels, and may break where they must.
    if (element.closest('.host-address, .player-name')) return
    const range = document.createRange()
    for (const match of node.textContent!.matchAll(/[^\s\-‐–—\/]+[\-‐–—\/]*/g)) {
      if (/:\/|\d+\.\d+\.\d+/.test(match[0])) continue
      range.setStart(node, match.index)
      range.setEnd(node, match.index + match[0].length)
      const tops = [...range.getClientRects()].filter(rect => rect.width > 0.5)
      if (tops.some(rect => Math.abs(rect.top - tops[0].top) > rect.height / 2))
        faults.add(`${name(element)} breaks the word "${match[0]}"`)
    }
  }
  function width(element: HTMLElement, text: string) {
    const style = getComputedStyle(element)
    ctx.font = [style.fontStyle, style.fontWeight, style.fontSize, style.fontFamily].join(' ')
    const pixels = ctx.measureText(text.trim()).width
    widest = Math.max(widest, pixels)
    return pixels
  }
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const element = node.parentElement!
    const text = node.textContent!
    if (!text.trim() || !shown(element)) continue
    width(element, text)
    if (spaced) unbroken(element, node)
    const range = document.createRange()
    range.selectNodeContents(node)
    for (const rect of range.getClientRects()) if (rect.width > 0) {
      fragments.push([element, rect])
      texts.push([element, rect])
    }
  }
  // Nothing scrolls sideways, as what does is out of view at first. The row of categories of a
  // tall screen is the one exception, and there the last category has to scroll into view.
  for (const box of [root, ...root.querySelectorAll<HTMLElement>('*')]) {
    if (box instanceof HTMLInputElement || !shown(box)) continue
    if (!/auto|scroll/.test(getComputedStyle(box).overflowX) || box.scrollWidth <= box.clientWidth + 1) continue
    if (!box.matches('.tall .panel-tabs')) {
      faults.add(`${name(box)} scrolls sideways by ${box.scrollWidth - box.clientWidth}`)
      continue
    }
    const at = box.scrollLeft
    box.scrollLeft = box.scrollWidth
    const last = box.lastElementChild!.getBoundingClientRect()
    const view = box.getBoundingClientRect()
    if (last.left < view.left - 1 || last.right > view.right + 1)
      faults.add(`${name(box)} cannot scroll to its last category`)
    box.scrollLeft = at
  }
  // Text over text. The boxes of two lines may touch, so a quarter of a line counts.
  texts.forEach(([element, rect], index) => {
    for (const [other, b] of texts.slice(index + 1)) {
      if (element === other || element.contains(other) || other.contains(element)) continue
      if (scroller(element) !== scroller(other)) continue
      if (Math.min(rect.right, b.right) - Math.max(rect.left, b.left) > 1.5 &&
          Math.min(rect.bottom, b.bottom) - Math.max(rect.top, b.top) > Math.min(rect.height, b.height) / 4)
        faults.add(`${name(element)} text overlaps ${name(other)} text`)
    }
  })
  // A category's name is one line wherever the rail has room for it, also where the language
  // lets a line break between any two characters.
  for (const category of root.querySelectorAll<HTMLElement>('.panel-tabs .tab-name')) {
    if (!shown(category)) continue
    const range = document.createRange()
    range.selectNodeContents(category)
    const lines = new Set([...range.getClientRects()].filter(rect => rect.width > 0.5).map(rect => Math.round(rect.top)))
    if (lines.size > 1) faults.add(`category "${category.textContent}" takes ${lines.size} lines`)
  }
  for (const control of controls) {
    fragments.push([control, control.getBoundingClientRect()])
    if (control instanceof HTMLInputElement && control.placeholder && !control.value) {
      const style = getComputedStyle(control)
      const available = control.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)
      const required = width(control, control.placeholder)
      if (required > available + 1) faults.add(`${name(control)} placeholder needs ${Math.ceil(required)} of ${available}`)
    }
  }

  // A scrollable ancestor exposes its whole scroll range, then its own
  // viewport must fit the next clipping boundary. Keep layers separate.
  for (const [element, rect] of fragments) {
    let { left, top, right, bottom } = rect
    for (let box: HTMLElement | null = element; box; box = box.parentElement) {
      const style = getComputedStyle(box)
      const button = box.tagName === 'BUTTON'
      const b = box.getBoundingClientRect()
      if (button || style.overflowX !== 'visible') {
        const scroll = /auto|scroll/.test(style.overflowX)
        const x = b.left - (scroll ? box.scrollLeft : 0)
        if (left < x - 1 || right > x + (scroll ? box.scrollWidth : b.width) + 1)
          faults.add(`${name(element)} outside ${name(box)} horizontally`)
        if (scroll) { left = b.left; right = b.right }
      }
      if (button || style.overflowY !== 'visible') {
        const scroll = /auto|scroll/.test(style.overflowY)
        const y = b.top - (scroll ? box.scrollTop : 0)
        if (top < y - 1 || bottom > y + (scroll ? box.scrollHeight : b.height) + 1)
          faults.add(`${name(element)} outside ${name(box)} vertically`)
        if (scroll) { top = b.top; bottom = b.bottom }
      }
      if (box === root) break
    }
    if (left < -1 || top < -1 || right > innerWidth + 1 || bottom > innerHeight + 1)
      faults.add(`${name(element)} outside window`)
    const frame = root.getBoundingClientRect()
    if (left < frame.left - 1 || right > frame.right + 1) faults.add(`${name(element)} outside ${name(root)}`)
    for (const other of controls) {
      if (other.contains(element) || element.contains(other)) continue
      const group = '.settings-scroll, .panel-tabs, .hosts-form, .hosts-saved, .panel-help'
      if (other.closest(group) !== element.closest(group)) continue
      const b = other.getBoundingClientRect()
      if (Math.min(rect.right, b.right) - Math.max(rect.left, b.left) > 1.5 &&
          Math.min(rect.bottom, b.bottom) - Math.max(rect.top, b.top) > 1.5)
        faults.add(`${name(element)} overlaps ${name(other)}`)
    }
  }
  if (widest === 0) faults.add('no text')
  return { widest, faults: [...faults], lang: document.documentElement.lang }
}

/** Each check must report a fault planted for it, or a clean run proves nothing. */
async function controls(browser: Browser) {
  const page = await browser.newPage({ viewport: { width: 400, height: 400 } })
  const plants: [string, RegExp, string][] = [
    ['long text', /outside BUTTON horizontally|long outside/i, '<button id="long" style="width:80px;white-space:nowrap">A label far too long for its button</button>'],
    ['overlap', /overlaps (cover|under)/, '<button id="under" style="display:block">Underneath</button><button id="cover" style="display:block;margin-top:-20px">On top</button>'],
    ['text over text', /text overlaps/, '<p id="one">The first line</p><p id="two" style="margin-top:-36px">The second line</p>'],
    ['broken word', /breaks the word "Performances"/, '<div id="narrow" style="width:60px;overflow-wrap:anywhere">Performances</div>'],
    ['category on two lines', /category "パフォーマンス" takes 2 lines/, '<div class="panel-tabs"><span class="tab-name" style="display:block;width:6.5em">パフォーマンス</span></div>'],
    ['sideways scroll', /tabs scrolls sideways/, '<div id="tabs" style="width:80px;overflow-x:auto;white-space:nowrap">Performances et contrôles</div>'],
    // A category wider than the whole row never shows in full, however far the row scrolls.
    ['unreachable category', /cannot scroll to its last category/, '<div class="tall"><div class="panel-tabs" style="width:80px;overflow-x:auto;white-space:nowrap"><button>Performances et contrôles</button></div></div>'],
  ]
  for (const [plant, expected, html] of plants) {
    await page.setContent(`<html lang="fr"><body style="margin:0;font:16px sans-serif"><main>${html}</main></body></html>`)
    const { faults } = await page.evaluate(measure, 'main')
    const found = faults.find(fault => expected.test(fault))
    if (found) console.log('control', plant + ':', found)
    else failures.push(`control ${plant} not reported: ${faults.join(', ')}`)
  }
  await page.close()
}

async function screens(page: Page, origin: string, tag: string, size: string, capture: boolean) {
  page.setDefaultTimeout(7000)
  page.on('pageerror', error => failures.push(`${tag} ${size} ${error}`))
  const inspect = async (screen: string, selector: string) => {
    const id = size + '-' + screen
    if (capture && !pictures.has(tag + '-' + id)) return
    const result = await page.evaluate(measure, selector)
    if (result.lang !== tag) throw new Error(`Expected ${tag} got ${result.lang}`)
    for (const fault of result.faults) failures.push(`${tag} ${id} ${fault}`)
    if (!capture) (widths[id] ??= {})[tag] = result.widest
    else await page.screenshot({ path: join(output, tag + '-' + id + '.png') })
  }
  const press = (selector: string) => page.locator(selector).evaluate((button: HTMLButtonElement) => button.click())
  const go = async (url: string, ready: string) => {
    await page.goto(origin + url + '&lang=' + tag)
    await page.locator(ready).waitFor()
  }

  const host = 'http://192.168.1.5:13337'
  await page.route(host + '/**', route => route.fulfill({ headers: { 'Access-Control-Allow-Origin': origin },
    json: route.request().url().includes('players.json')
      ? { revision: 1, nameEntry: true, players: [
          { id: 'a', name: 'Alex', devices: 2, joinable: true, host: true },
          { id: 'b', name: 'Sam', devices: 1, joinable: false, reason: 'Away' }] }
      : { gameId: 'fixture', sessionVersion: 1, minor: 1, players: true, streamVersions: [24],
          autoSeat: true, hostLobby: false, layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Live view' }],
            fallback: 'Required', requires: ['stream'] }] },
  }))
  // A device that has been here before: saved hosts, the name and the choice to join by itself.
  await go('/?', '#hosts .entry-gear svg')
  await page.evaluate(() => {
    localStorage.setItem('couch-client.saved-hosts', JSON.stringify([
      { origin: 'http://192.168.1.5:13337', lastUse: 2 },
      { origin: 'https://living-room-computer.example:13337', lastUse: 1 }]))
    window.dispatchEvent(new StorageEvent('storage'))
  })
  await page.locator('#saved-hosts li').first().waitFor()
  await inspect('saved', '.entry')
  await page.evaluate(() => {
    localStorage.clear()
    window.dispatchEvent(new StorageEvent('storage'))
  })
  await inspect('hosts', '.entry')
  // The short messages under the Connect button, each with the buttons it brings.
  for (const key of ['hosts.checking_permission', 'hosts.client_incomplete', 'hosts.incomplete',
    'hosts.timeout', 'hosts.blocked', 'hosts.invalid_address', 'hosts.separate_address', 'session.ended', 'session.left',
    'join.local_help', 'join.picture_unsupported', 'join.access_off']) {
    await page.evaluate(async key => {
      const path = '/src/i18n.ts'
      const { t } = await import(path)
      document.querySelector('output')!.textContent = t(key)
      for (const [id, text] of [['open-game', 'hosts.game_page'], ['update', 'update.action']]) {
        const button = document.getElementById(id)!
        button.hidden = false
        button.textContent = t(text)
      }
      const message = document.getElementById('update-message')!
      message.hidden = false
      message.textContent = t('update.close_windows')
    }, key)
    await inspect('entry-' + key.replace('.', '_'), '.entry')
    // An address that was refused says what is taken, in two lines at most.
    if (key.endsWith('_address') && !capture) {
      const lines = await page.locator('#hosts output').evaluate(output => {
        const range = document.createRange()
        range.selectNodeContents(output)
        return new Set([...range.getClientRects()].map(rect => Math.round(rect.top))).size
      })
      if (lines > 2) failures.push(`${tag} ${size} ${key} takes ${lines} lines`)
    }
  }
  await go('/?', '#hosts .entry-gear svg')
  // Render the real failure views without probing the device's network.
  for (const own of [[], ['192.168.0.7']]) {
    const cause = await page.evaluate(async own => {
      const module = (path: string) => import(path)
      const { checkFailure } = await module('/src/address/check-failure.ts')
      const { showFailure } = await module('/src/address/failure-view.ts')
      const failure = checkFailure({ origin: 'http://192.168.1.5:13337', own, undecided: true })
      showFailure(document.querySelector('output'), failure)
      document.getElementById('copy-report')!.hidden = false
      return failure.cause
    }, own)
    await inspect('help-' + cause, '.entry')
  }
  // The list of join steps, past the time for its long-wait line.
  for (const stage of ['permission', 'starting', 'picture'] as const) {
    await page.evaluate(async stage => {
      const module = (path: string) => import(path)
      const { t } = await module('/src/i18n.ts')
      const { stepsView } = await module('/src/join/steps-view.ts')
      const form = document.querySelector<HTMLFormElement>('#hosts')!
      form.querySelector<HTMLElement>('#unencrypted')!.hidden = false
      const view = stepsView(form, () => {}, () => false, () => {})
      let ahead = 0
      const now = Performance.prototype.now
      performance.now = () => now.call(performance) + ahead
      if (stage === 'permission') view.connecting('http://living-room-computer.example:13337', true)
      else view.joining('Alexandria Montgomery')
      ahead = 11_000
      if (stage === 'permission') view.permission(t('hosts.checking_permission'))
      else view.progress('', stage)
      ahead = 22_000
      view.progress('', stage === 'permission' ? undefined : stage)
      ;(window as any).endSteps = () => {
        view.end()
        performance.now = () => now.call(performance)
        form.querySelector<HTMLElement>('#unencrypted')!.hidden = true
      }
    }, stage)
    await page.locator('.steps-note:not(:empty)').waitFor()
    await inspect('steps-' + stage, '.entry')
    await page.evaluate(() => (window as any).endSteps())
  }
  await page.evaluate(() => {
    document.querySelector('output')!.replaceChildren()
    document.getElementById('copy-report')!.hidden = true
    document.querySelector<HTMLDialogElement>('#scanner')!.showModal()
  })
  await inspect('scan', '#scanner')
  for (const warning of ['notACode', 'localName'] as const) {
    await page.evaluate(async name => {
      const path = '/src/address/scan-rules.ts'
      const rules = await import(path)
      const box = document.querySelector<HTMLElement>('.scan-warning')!
      box.querySelector('strong')!.textContent = rules[name].title
      box.querySelector('p')!.textContent = rules[name].advice
      box.hidden = false
    }, warning)
    await inspect('scan-' + warning, '#scanner')
  }
  for (const error of ['denied', 'noCamera', 'cameraInUse', 'cameraFailed', 'decoderFailed'] as const) {
    await page.evaluate(async name => {
      const path = '/src/address/scan-view.ts'
      const view = await import(path)
      document.querySelector<HTMLElement>('.scan-warning')!.hidden = true
      document.querySelector('#scanner')!.classList.add('no-picture')
      document.querySelector('.scan-notice')!.textContent = view[name]
    }, error)
    await inspect('scan-' + error, '#scanner')
  }
  await page.evaluate(() => document.querySelector<HTMLDialogElement>('#scanner')!.close())
  await page.locator('#address').fill(host)
  await press('#action button')
  await page.locator('#players button').first().waitFor()
  await inspect('players', '.entry')
  for (const key of ['join.seat_unavailable', 'join.enter_name', 'join.players_failed',
    'join.extra', 'join.view']) {
    await page.evaluate(async key => {
      const path = '/src/i18n.ts'
      const { t } = await import(path)
      const notice = document.querySelector('.join-notice') ?? document.createElement('div')
      notice.className = 'join-notice'
      notice.textContent = t(key)
      document.querySelector('#identity')!.before(notice)
    }, key)
    await inspect('refusal-' + key.replace('.', '_'), '.entry')
  }

  // A lost connection: the message over the last picture, and the panel that opens over it.
  await go('/fixture.html?session=live&reconnect', '.reconnect strong:not(:empty)')
  await inspect('reconnect', '.reconnect')
  await press('.reconnect .settings-button')
  await page.locator('.settings-panel').waitFor()
  await inspect('reconnect-settings', '.settings-panel')

  // A session that was not given the host.
  await go('/fixture.html?session&shaders&access=view', '.settings-button')
  await press('.settings-button')
  await page.locator('.settings-panel').waitFor()
  for (const tab of await page.locator('[data-tab]').all()) {
    await tab.evaluate((item: HTMLButtonElement) => item.click())
    await inspect('viewonly-' + await tab.getAttribute('data-tab'), '.settings-panel')
  }

  await go('/fixture.html?session&shaders&readability', '.settings-button')
  await press('.settings-button')
  await page.locator('[data-tab="readability"]').waitFor()
  for (const tab of await page.locator('[data-tab]').all()) {
    await tab.evaluate((item: HTMLButtonElement) => item.click())
    const id = await tab.getAttribute('data-tab')
    await inspect('settings-' + id, '.settings-panel')
    if (id === 'performance') {
      await press('[data-setting-key="freeze"] button')
      await inspect('change', '.confirm-dialog')
      await press('.confirm-actions button:first-child')
    }
  }
  await go('/fixture.html?metrics=bad-network', '.settings-button')
  await press('.settings-button')
  await page.locator('.settings-panel').waitFor()
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  if (await page.locator('[data-tab="display"]').count()) await press('[data-tab="display"]')
  await page.locator('.stats-strip [data-metric]').first().waitFor()
  await inspect('metrics', '.settings-panel')
  await press('[data-setting-key="shell:show_stats_pill"] button')
  await press('.panel-resume')
  await page.locator('.stats-pill').waitFor()
  await inspect('pill', '#app')
  await press('.stats-pill')
  await inspect('health', '.health-card')
  // An Apple touch device whose browser cannot enter fullscreen.
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'userAgent', { value: 'iPhone' })
    Object.defineProperty(document, 'fullscreenEnabled', { value: false })
  })
  await go('/fixture.html?session&shaders&readability', '.settings-button')
  await press('.settings-button')
  await page.locator('[data-tab="display"]').waitFor()
  await press('[data-tab="display"]')
  await page.locator('.install-hint').waitFor()
  await inspect('install-card', '.settings-panel')
  await press('.install-show')
  await page.locator('.install-dialog[open]').waitFor()
  await inspect('install-steps', '.install-dialog')
}

async function run(browser: Browser, origin: string, capture: boolean) {
  const jobs = sizes.flatMap(([width, height, scale]) => languages.map(tag => async () => {
    const size = `${width}x${height}`
    if (capture && ![...pictures].some(id => id.startsWith(tag + '-' + size + '-'))) return
    // Tall mouse windows retain the upright sheet this checker measures.
    const page = await browser.newPage({ viewport: { width: Math.round(width / scale), height: Math.round(height / scale) },
      deviceScaleFactor: scale, isMobile: scale > 1, hasTouch: scale > 1 && width > height })
    try {
      await screens(page, origin, tag, size, capture)
    } finally {
      await page.close()
    }
  }))
  await Promise.all(Array.from({ length: 3 }, async () => {
    while (jobs.length) await jobs.shift()!()
  }))
}

const server = await createServer({ root: join(import.meta.dirname, '..'), server: { host: '127.0.0.1', port: 0 } })
await server.listen()
const browser = await chromium.launch({ headless: true })
try {
  const origin = server.resolvedUrls!.local[0].slice(0, -1)
  await mkdir(output, { recursive: true })
  await controls(browser)
  await run(browser, origin, false)
  for (const [id, readings] of Object.entries(widths)) {
    const widest = Object.keys(readings).sort((a, b) => readings[b] - readings[a])[0]
    console.log(id, widest, readings[widest].toFixed(1), 'CSS px')
    for (const lang of [widest, 'ja', 'th', 'zh-Hans']) pictures.add(lang + '-' + id)
  }
  await writeFile(join(output, 'widths.json'), JSON.stringify(widths, null, 2))
  if (process.argv.includes('--pictures')) await run(browser, origin, true)
  for (const failure of failures) console.error('FAIL', failure)
  const total = Object.values(widths).reduce((sum, values) => sum + Object.keys(values).length, 0)
  console.log(total, 'layouts,', failures.length, 'faults')
  if (failures.length || !total) process.exitCode = 1
} finally {
  await browser.close()
  await server.close()
}
