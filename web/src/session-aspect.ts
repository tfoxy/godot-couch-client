import { heldShape } from './landscape'
import { watch } from 'vue'
import { pictureSettled, pictureSideways, rememberWindow, uncoveredSize } from './picture-turn'

function ratio() {
  const held = heldShape()
  const { width, height } = uncoveredSize
  const value = held ? held.width / held.height : pictureSideways.value ? height / width : width / height
  return value >= 0.25 && value <= 5 ? value : undefined
}

export function pictureShape(send: (aspect: number) => void) {
  let lastAspect: number | undefined
  let streaming = false
  let stopSettling: (() => void) | undefined

  function flush() {
    if (!streaming || !pictureSettled.value) return
    const aspect = ratio()
    if (aspect === undefined || aspect === lastAspect) return
    lastAspect = aspect
    send(aspect)
  }

  return {
    join() {
      rememberWindow()
      lastAspect = ratio()
      stopSettling = watch(pictureSettled, flush)
      return lastAspect
    },
    stream() {
      streaming = true
      // A resize may have settled before the host supplied the stream.
      flush()
    },
    stop() {
      stopSettling?.()
    },
  }
}
