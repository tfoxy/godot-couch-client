// Reads camera frames for the QR scanner away from the page. The decoder is a module of its own,
// loaded only here, so the first load does not carry it.
import init, { decode } from '../../core/pkg/qr_decoder.js'

export interface ScanFrame { pixels: ArrayBuffer; width: number; height: number }
export type ScanReply = { type: 'ready' } | { type: 'read'; text: string | null } | { type: 'failed' }

const reply = (message: ScanReply) => self.postMessage(message)

self.onmessage = ({ data }: MessageEvent<ScanFrame>) => {
  try {
    const rgba = new Uint8Array(data.pixels)
    const luma = new Uint8Array(data.width * data.height)
    for (let i = 0; i < luma.length; i++)
      luma[i] = (rgba[4 * i] * 77 + rgba[4 * i + 1] * 150 + rgba[4 * i + 2] * 29) >> 8
    reply({ type: 'read', text: decode(luma, data.width, data.height) ?? null })
  } catch {
    // A trap leaves the module unusable. The page starts another worker.
    reply({ type: 'failed' })
  }
}

void init().then(() => reply({ type: 'ready' }), () => reply({ type: 'failed' }))
