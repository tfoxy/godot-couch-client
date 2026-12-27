// The production QR decoder module, as `scripts/build-qr-wasm.sh` left it.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import init, { decode } from '../core/pkg/qr_decoder.js'

await init({ module_or_path: readFileSync(join(import.meta.dirname, '../core/pkg/qr_decoder_bg.wasm')) })

// The same files as the native decoder's tests.
const fixture = (name: string) => readFileSync(join(import.meta.dirname, '../../core/gdext/fixtures/qr', name))

/** The cut of a camera's photo of a screen, in the middle of a dark 1280x720 frame. */
function photographed() {
  const header = 'P5\n320 320\n255\n'
  const file = fixture('screen.pgm')
  expect(file.subarray(0, header.length).toString()).toBe(header)
  const photo = file.subarray(header.length)
  expect(photo.length).toBe(320 * 320)
  const frame = new Uint8Array(1280 * 720).fill(20)
  for (let y = 0; y < 320; y++) frame.set(photo.subarray(y * 320, (y + 1) * 320), (y + 200) * 1280 + 480)
  return frame
}

/** A module grid in the middle of an 800x800 frame, 4 pixels a module. */
function drawn(name: string) {
  const rows = fixture(name).toString().trim().split('\n')
  const start = 400 - rows.length * 2
  const frame = new Uint8Array(800 * 800).fill(220)
  rows.forEach((row, r) => [...row].forEach((module, c) => {
    if (module !== '1') return
    for (let y = 0; y < 4; y++) frame.fill(30, (start + r * 4 + y) * 800 + start + c * 4, (start + r * 4 + y) * 800 + start + c * 4 + 4)
  }))
  return frame
}

describe('QR decoder module', () => {
  it('reads the photographed code', () => {
    expect(decode(photographed(), 1280, 720)).toBe('http://192.168.0.1/')
  })

  it('refuses a payload with a zero byte', () => {
    // A code drawn the same way reads, so the refusal is of the payload.
    expect(decode(drawn('address.txt'), 800, 800)).toBe('http://192.168.1.5:13337/')
    expect(decode(drawn('nul.txt'), 800, 800)).toBeUndefined()
  })

  it('reads nothing from a frame without a code or of the wrong size', () => {
    expect(decode(new Uint8Array(640 * 480).fill(128), 640, 480)).toBeUndefined()
    expect(decode(new Uint8Array(100), 640, 480)).toBeUndefined()
    expect(decode(new Uint8Array(32 * 32), 32, 32)).toBeUndefined()
  })
})
