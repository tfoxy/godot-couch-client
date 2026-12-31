import { createRenderStreamClient } from '@scenewire/render-stream-client'
import { followMotion, motionOptions, movingBackground, movingEffects, movingParticles } from '../src/moving-effects'
import { webSocketTransport } from '@scenewire/render-stream-client/transport'

function check(ok, why) {
  if (!ok) throw Error(why)
}

// A single host socket. Give credit for the next picture only once every
// receiver has submitted this one. Each draws into its own WebGL context.
function sharedStream(count, fail) {
  const readers = []
  const sent = new Map()
  let socket
  return (endpoint, protocol, on) => {
    readers.push(on)
    if (readers.length === count) {
      socket = webSocketTransport(endpoint, protocol, {
        open() { for (const reader of readers) reader.open() },
        message(data) { for (const reader of readers) reader.message(data.slice(0)) },
        close(code) { fail(Error('Host closed: ' + code)) },
      })
    }
    return {
      send(text) {
        const { stage, seq } = JSON.parse(text)
        const key = stage ? stage + seq : text
        const waiting = sent.get(key) ?? new Set()
        waiting.add(on)
        sent.set(key, waiting)
        if (waiting.size === count) {
          socket.send(text)
          sent.delete(key)
        }
      },
      fetchResource(...args) { return socket.fetchResource(...args) },
      close() { socket?.close(1000, 'done') },
    }
  }
}

const same = (a, b) => a.every((pixel, i) => pixel === b[i])
const visible = strip => strip.some(pixel => pixel !== strip[0])

function read(canvas) {
  const gl = canvas.getContext('webgl2')
  const pixels = new Uint32Array(640 * 360)
  // A cache texture can still be bound after a draw. Read the presented canvas.
  const target = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING)
  gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null)
  gl.readPixels(0, 0, 640, 360, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(pixels.buffer))
  gl.bindFramebuffer(gl.READ_FRAMEBUFFER, target)
  const strip = i => pixels.subarray(i * 640 * 90, (i + 1) * 640 * 90)
  return { pixels, burst: strip(0), lasting: strip(1), figure: strip(2), background: strip(3) }
}

export async function checkMotion(endpoint) {
  const { promise, resolve, reject } = Promise.withResolvers()
  const transport = sharedStream(3, reject)
  const frames = new Map()
  let baseline, previous, fired = false, seen = false, expired = false
  let compared = 0, partial = 0, changes = 0
  const clients = ['partial', 'full', 'live'].map(name => {
    const canvas = document.createElement('canvas')
    return createRenderStreamClient({
      endpoint, canvas, transport, creditWindow: 1, creditStage: 'submitted',
      core: { glueUrl: '/receiver/rs_gsw_wasm_client.js', wasmUrl: '/receiver/rs_gsw_wasm_bg.wasm',
        buildUrl: '/receiver/build.json' },
      ...motionOptions(),
      onStatus(status) {
        if (['failed', 'ended', 'reconnecting'].includes(status.kind)) reject(Error(JSON.stringify(status)))
      },
      pacingObserver: { onPresent({ seqs, newestSeq }) {
        if (!seqs.length) return
        try {
          const group = frames.get(newestSeq) ?? {}
          group[name] = read(canvas)
          frames.set(newestSeq, group)
          if (group.partial && group.full && group.live) {
            frames.delete(newestSeq)
            compare(newestSeq, group.partial, group.full, group.live)
          }
        } catch (error) { reject(error) }
      } },
    })
  })
  const stop = followMotion(clients[0])

  let held = false
  function compare(seq, still, full, live) {
    if (!held) {
      if (!visible(live.lasting)) return
      // Only the first device follows the web settings. The second is
      // its full-draw reference and the third keeps playing normally.
      movingEffects.value = movingParticles.value = movingBackground.value = false
      clients[1].setStaticShaders(true)
      clients[1].setStaticParticles(true)
      clients[1].setStaticBackground(true)
      held = true
      return
    }
    const stats = clients[0].stats()
    if (!baseline) {
      if (!visible(still.lasting) || !stats.staticCache?.roots.some(root => root.state === 'baked')) return
      baseline = still
      previous = live
      return
    }
    check(same(still.background, baseline.background) && visible(still.background), 'background moved or vanished')
    check(same(still.lasting, baseline.lasting), 'lasting particles moved or vanished')
    check(same(still.figure, live.figure), 'foreground diverged at sequence ' + seq)
    if (visible(live.lasting) && !same(live.lasting, previous.lasting) && !same(live.background, previous.background))
      changes++
    previous = live
    if (!fired && compared >= 12) {
      fired = true
      window.fire().catch(reject)
    }
    if (fired && !expired) {
      if (visible(still.burst)) seen = true
      // Expiry uses each receiver's wall clock. Compare after both have retired it.
      if (seen && !visible(still.burst) && !visible(full.burst)) expired = true
      return
    }
    check(clients[1].stats().damageFrames.at(-1).mode === 0, 'reference enabled damage redraw')
    check(same(still.pixels, full.pixels), 'partial draw differs at sequence ' + seq)
    compared++
    if (stats.damageFrames.at(-1).mode === 2) partial++
    if (compared === 18) {
      check(changes >= 2, 'second device stopped moving')
      check(!same(still.figure, baseline.figure), 'foreground stopped moving')
      check(partial > 0, 'no partial draws: ' + JSON.stringify(stats.damageReasonCounts))
      resolve({ compared, partial, changes, expired })
    }
  }

  const timeout = setTimeout(() => reject(Error('motion timeout ' + JSON.stringify({
    held, compared, seen, expired, applied: clients[0].stats().applied, cache: clients[0].stats().staticCache,
  }))), 25000)
  try {
    for (const client of clients) client.connect()
    return await promise
  } finally {
    stop()
    clearTimeout(timeout)
    for (const client of clients) client.dispose()
  }
}
