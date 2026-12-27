import { readOwnAddresses } from './own-address'
import { ScanDecoder } from './scan-decoder'
import { ScanRules, warningMs, type Warning } from './scan-rules'

const sampleMs = 200
const longestSide = 1280
const vibrationMs = 80

export const denied = 'The camera is not allowed. Allow the camera for this site in your browser\u2019s ' +
  'settings, or enter the address instead.'
export const noCamera = 'No camera was found. Enter the address instead.'
export const cameraInUse = 'The camera is in use. Close whatever else is using it, or enter the address instead.'
export const cameraFailed = 'The camera did not start. Enter the address instead.'
export const decoderFailed = 'The scanner did not load. Enter the address instead.'

/** Whether to offer scanning. Asks for no permission. */
export async function cameraAvailable() {
  if (!navigator.mediaDevices?.getUserMedia) return false
  try {
    return (await navigator.mediaDevices.enumerateDevices()).some(device => device.kind === 'videoinput')
  } catch {
    // The browser cannot tell, so the camera is tried when asked for.
    return true
  }
}

function cameraError(error: unknown) {
  const name = error instanceof Error ? error.name : ''
  if (name === 'NotAllowedError' || name === 'SecurityError') return denied
  if (name === 'NotFoundError' || name === 'OverconstrainedError') return noCamera
  if (name === 'NotReadableError') return cameraInUse
  return cameraFailed
}

const stop = (stream: MediaStream) => stream.getTracks().forEach(track => track.stop())

/**
 * The scanner over the hosts page. The camera and the decoder run only while it is open,
 * and neither a scanned text nor an address is logged.
 */
export function scanView(dialog: HTMLDialogElement, found: (origin: string, others: string[]) => void) {
  const video = dialog.querySelector('video')!
  const warning = dialog.querySelector<HTMLElement>('.scan-warning')!
  const notice = dialog.querySelector<HTMLElement>('.scan-notice')!
  const cancel = dialog.querySelector<HTMLButtonElement>('.scan-cancel')!
  const canvas = document.createElement('canvas')
  let opener: HTMLElement | undefined
  let attempt = 0
  let stream: MediaStream | undefined
  let decoder: ScanDecoder | undefined
  let rules: ScanRules
  let sampling: ReturnType<typeof setInterval> | undefined
  let warned: ReturnType<typeof setTimeout> | undefined

  function unwarn() {
    clearTimeout(warned)
    warning.hidden = true
    dialog.classList.remove('warned')
  }

  function warn({ title, advice }: Warning) {
    unwarn()
    warning.querySelector('strong')!.textContent = title
    warning.querySelector('p')!.textContent = advice
    warning.hidden = false
    dialog.classList.add('warned')
    warned = setTimeout(unwarn, warningMs)
    navigator.vibrate?.(vibrationMs)
  }

  /** Releases the camera and the decoder. */
  function release() {
    attempt++
    clearInterval(sampling)
    if (stream) stop(stream)
    stream = undefined
    video.srcObject = null
    decoder?.close()
    decoder = undefined
    unwarn()
  }

  function close() {
    if (!dialog.open) return
    release()
    dialog.close()
    opener?.focus({ preventScroll: true })
  }

  /** No picture can come: the message and Cancel are all that is left. */
  function fail(message: string) {
    release()
    dialog.classList.add('no-picture')
    notice.textContent = message
  }

  function read(text: string) {
    const reading = rules.read(text, performance.now())
    if (!reading) return
    if ('warning' in reading) warn(reading.warning)
    else {
      navigator.vibrate?.(vibrationMs)
      close()
      found(reading.origin, reading.others ?? [])
    }
  }

  function sample() {
    const { videoWidth: width, videoHeight: height } = video
    if (!decoder?.idle || video.readyState < HTMLMediaElement.HAVE_CURRENT_DATA || !width || !height) return
    const scale = Math.min(1, longestSide / Math.max(width, height))
    canvas.width = Math.round(width * scale)
    canvas.height = Math.round(height * scale)
    const context = canvas.getContext('2d', { willReadFrequently: true })
    if (!context) return
    context.drawImage(video, 0, 0, canvas.width, canvas.height)
    decoder.submit(context.getImageData(0, 0, canvas.width, canvas.height))
  }

  async function start() {
    const own = attempt
    let opened: MediaStream
    try {
      opened = await navigator.mediaDevices.getUserMedia({
        audio: false,
        video: { facingMode: { ideal: 'environment' }, width: { ideal: 1280 }, height: { ideal: 720 } },
      })
    } catch (error) {
      if (own === attempt) fail(cameraError(error))
      return
    }
    // Closed while the browser was asking.
    if (own !== attempt) return stop(opened)
    stream = opened
    // Not waited for: the scanner reads meanwhile.
    readOwnAddresses()
    const track = opened.getVideoTracks()[0]
    // Unplugged, or taken away by the browser.
    track?.addEventListener('ended', () => { if (own === attempt) fail(cameraFailed) })
    // A camera that faces the player shows them as a mirror would. The frames read are not mirrored.
    video.classList.toggle('mirrored', track?.getSettings().facingMode === 'user')
    video.srcObject = opened
    // Autoplay covers a browser that refuses this.
    void video.play()?.catch(() => {})
    sampling = setInterval(sample, sampleMs)
  }

  cancel.addEventListener('click', close)
  // Escape, and Android's Back.
  dialog.addEventListener('cancel', event => {
    event.preventDefault()
    close()
  })
  // A browser can close a modal dialog without asking first.
  dialog.addEventListener('close', () => { if (!dialog.open) release() })
  document.addEventListener('visibilitychange', () => { if (document.hidden) close() })

  return {
    close,
    open(from: HTMLElement) {
      if (dialog.open) return
      opener = from
      release()
      rules = new ScanRules()
      notice.textContent = ''
      dialog.classList.remove('no-picture')
      dialog.showModal()
      cancel.focus()
      const own = attempt
      const created = new ScanDecoder(read, () => fail(decoderFailed))
      // A worker that cannot be made fails at once, and no camera is asked for behind that message.
      if (own !== attempt) return
      decoder = created
      void start()
    },
  }
}
