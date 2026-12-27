// Video files for Chromium's fake camera (`--use-file-for-fake-video-capture`), made from the
// QR fixtures. Both the screenshot tests and the installed-site rehearsal use them.
import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const width = 1280
const height = 720
// A name is a QR fixture of the decoder's; a full `file:` URL is another file.
const fixture = (name: string) => readFileSync(fileURLToPath(
  new URL(name, new URL('../../core/gdext/fixtures/qr/', import.meta.url))))

/** The cut of a camera's photo of a screen, which names `http://192.168.0.1/`. */
export function photoFrame() {
  const header = 'P5\n320 320\n255\n'
  const file = fixture('screen.pgm')
  if (file.toString('latin1', 0, header.length) !== header) throw new Error('Unexpected photo fixture')
  const frame = new Uint8Array(width * height).fill(16)
  for (let y = 0; y < 320; y++)
    frame.set(file.subarray(header.length + y * 320, header.length + (y + 1) * 320), (y + 200) * width + 480)
  return frame
}

/** A code drawn from a fixture's module grid, in the middle of a light frame. */
export function codeFrame(name: string) {
  const rows = fixture(name).toString().trim().split('\n')
  const scale = Math.floor(400 / rows.length)
  const left = (width - rows.length * scale) / 2 | 0
  const top = (height - rows.length * scale) / 2 | 0
  const frame = new Uint8Array(width * height).fill(220)
  rows.forEach((row, y) => [...row].forEach((module, x) => {
    if (module !== '1') return
    for (let line = 0; line < scale; line++) {
      const start = (top + y * scale + line) * width + left + x * scale
      frame.fill(30, start, start + scale)
    }
  }))
  return frame
}

/** Writes the frame as a grey video, which the camera repeats. */
export function writeCamera(path: string, luma: Uint8Array) {
  const chroma = Buffer.alloc(width * height / 2, 128)
  const frame = [Buffer.from('FRAME\n'), Buffer.from(luma), chroma]
  writeFileSync(path, Buffer.concat([
    Buffer.from(`YUV4MPEG2 W${width} H${height} F10:1 Ip A1:1 C420jpeg\n`), ...frame, ...frame,
  ]))
}
