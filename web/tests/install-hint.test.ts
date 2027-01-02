import { expect, it } from 'vitest'
import { chooseInstallHint } from '../src/install-hint'

const iphone = {
  userAgent: 'iPhone AppleWebKit/605.1.15', maxTouchPoints: 5,
  fullscreenEnabled: false, requestFullscreen: true, exitFullscreen: true,
  standalone: false, displayStandalone: false, displayFullscreen: false,
  hosted: true, running: false, unencrypted: true,
}

it.each([
  ['offer installation before joining an HTTP host', {}, true],
  ['recognize iPad', { userAgent: 'iPad' }, true],
  ['recognize iPod', { userAgent: 'iPod' }, true],
  ['recognize desktop UA on an iPad', { userAgent: 'Macintosh' }, true],
  ['exclude a desktop Mac', { userAgent: 'Macintosh', maxTouchPoints: 1 }, false],
  ['exclude Android', { userAgent: 'Android' }, false],
  ['exclude a browser with fullscreen', { fullscreenEnabled: true }, false],
  ['detect a missing requestFullscreen', { fullscreenEnabled: true, requestFullscreen: false }, true],
  ['detect a missing exitFullscreen', { fullscreenEnabled: true, exitFullscreen: false }, true],
  ['exclude iOS standalone', { standalone: true }, false],
  ['exclude standalone display mode', { displayStandalone: true }, false],
  ['exclude fullscreen display mode', { displayFullscreen: true }, false],
  ['exclude the dedicated site before joining', { hosted: false, unencrypted: false }, false],
  ['exclude an unencrypted session on the dedicated site', { hosted: false, running: true }, false],
  ['offer installation during an encrypted session on the dedicated site', { hosted: false, running: true, unencrypted: false }, true],
] as const)('%s', (_, overrides, expected) => {
  expect(chooseInstallHint({ ...iphone, ...overrides })).toBe(expected)
})
