// The scripted session host and headless picture source used by both web builds.
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { mkdirSync, watch } from 'node:fs'
import { createServer } from 'node:net'
import { createInterface } from 'node:readline'

const children = []
export function launch(cmd, args, options) {
  const bind = options.env.COUCHCOOP_SESSION_HOST_BIND
  const proc = spawn(cmd, args, { stdio: ['pipe', 'pipe', bind ? 'pipe' : 'inherit'], ...options })
  // The fixture logs the remote address on each control connection.
  if (bind) createInterface({ input: proc.stderr }).on('line', line => console.error(line.replaceAll(bind, '<local host>')))
  children.push(proc)
  const lines = createInterface({ input: proc.stdout })
  lines.on('line', line => { if (line.startsWith('session ')) console.log(line) })
  return {
    command: text => proc.stdin.write(text + '\n'),
    wait(pattern) {
      return new Promise((resolve, reject) => {
        const timeout = setTimeout(() => finish(new Error('Timeout waiting for ' + pattern)), 20000)
        const ended = () => finish(new Error('Fixture exited waiting for ' + pattern))
        function line(text) {
          const match = text.match(pattern)
          if (match) finish(null, match)
        }
        function finish(error, value) {
          clearTimeout(timeout)
          lines.off('line', line)
          proc.off('exit', ended)
          if (error) reject(error)
          else resolve(value)
        }
        lines.on('line', line)
        proc.on('exit', ended)
      })
    },
  }
}

export async function startHub(out, rs, options = {}, project = rs + '/fixtures/capture-scale') {
  const reservation = createServer().listen(0, '127.0.0.1')
  await once(reservation, 'listening')
  const port = reservation.address().port
  reservation.close()
  mkdirSync(out + '/evidence')
  const watcher = watch(out + '/evidence')
  const ready = new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('Hub did not start')), 15000)
    watcher.on('change', (_, name) => {
      if (name === 'live.json') { clearTimeout(timeout); resolve() }
    })
  })
  const { HOME, PATH } = process.env
  launch(HOME + '/.cache/godot-render-stream/templates/4.5.1-stable/linux_release.x86_64',
    ['--headless', '--max-fps', '30', '--path', project], { env: {
      HOME, PATH, RS_FIXTURE_ARM: 'born', RS_FIXTURE_QUIT_FRAME: 5400,
      RS_SCALE_ITEMS: 400, RS_SCALE_MOVERS: 20, RS_SCALE_TEXTURES: 12, RS_SCALE_FLOAT_TEXTURES: 0,
      RS_SCALE_MESHES: 4, RS_SCALE_MATERIALS: 8, RS_SCALE_SHADERS: 2,
      GRC_EXTENSION: rs + '/capture/build/render_stream_capture.gdextension',
      GRC_CALIBRATION: rs + '/calibration/godot-4.5.1-stable-linux-release.json',
      GRC_MODE: 'arm', GRC_EVIDENCE_DIR: out + '/evidence', GRC_STREAM_VERSION: 24, GRC_ADOPT: 'arm',
      GRC_UNKNOWN_ITEM: 'skip', GRC_TEXTURE_DECODE: 'engine', GRC_TEXTURE_WORKERS: 2,
      GRC_ROOT_SIZE: 'presentation:1920x1080', GRC_MIRROR_MAX_ITEMS: 32768, GRC_MIRROR_MAX_COMMANDS: 16384,
      GRC_RESOURCE_MAX_PAYLOAD_BYTES: 268435456, GRC_RESOURCE_BUDGET_BYTES: 8589934592,
      GRC_LIVE_LISTEN: '127.0.0.1:' + port, GRC_LIVE_ALLOWED_ORIGINS: 'http://127.0.0.1:' + port, GRC_LIVE_AUTH: 'token',
      GRC_SHADER_POLICY: 'parametersOnly', ...options,
    } })
  try { await ready } finally { watcher.close() }
  return port
}

export function stopFixtures() {
  for (const child of children) {
    child.stdin.end()
    if (child.exitCode === null) child.kill()
  }
}
