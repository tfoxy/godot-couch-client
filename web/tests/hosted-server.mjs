// Mirror a host's static routing and pass session requests through to the scripted host.
import assert from 'node:assert/strict'
import { once } from 'node:events'
import { readFileSync, readdirSync } from 'node:fs'
import { createServer } from 'node:http'
import { createServer as createSecureServer, request } from 'node:https'
import { connect } from 'node:net'
import { extname, join } from 'node:path'

const types = {
  '.js': 'text/javascript', '.wasm': 'application/wasm', '.png': 'image/png', '.css': 'text/css',
  '.html': 'text/html; charset=utf-8', '.webmanifest': 'application/manifest+json', '.txt': 'text/plain',
}
const legacy = `
self.addEventListener('install', event => event.waitUntil((async () => {
  for (const name of ['couchcoop-old', 'couchcoop-static', 'unrelated']) {
    const cache = await caches.open(name)
    await cache.put('/', new Response('old page'))
  }
})()))
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()))
`

function bridge(client, upstream) {
  client.on('error', () => upstream.destroy()).on('close', () => upstream.destroy())
  upstream.on('error', () => client.destroy()).on('close', () => client.destroy())
  client.pipe(upstream).pipe(client)
}

export async function serve(out, port, secure) {
  const site = join(out, 'site')
  const files = new Set(readdirSync(site, { recursive: true }))
  assert(![...files].some(path => path.endsWith('.json')))
  const headers = Object.fromEntries(readFileSync(join(site, 'headers.txt'), 'utf8').trim().split('\n')
    .map(line => line.split(': ')))
  const cert = readFileSync(join(out, 'cert.pem'))
  const tls = { cert, key: readFileSync(join(out, 'key.pem')) }
  const state = { legacy: secure, offline: false, corrupt: false, profiles: 0, pages: 0, workers: 0 }
  const server = secure ? createSecureServer(tls) : createServer()
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  const host = 'game.local:' + server.address().port
  const origin = (secure ? 'https://' : 'http://') + host

  // The browser's proxy maps only this name to loopback, including WebSocket tunnels.
  const proxy = secure ? createServer((req, res) => res.writeHead(403).end()) : server
  if (secure) {
    proxy.listen(0, '127.0.0.1')
    await once(proxy, 'listening')
  }
  proxy.on('connect', (req, socket, head) => {
    if (req.url !== host) return socket.destroy()
    const target = connect(server.address().port, '127.0.0.1')
    socket.write('HTTP/1.1 200 Connection Established\r\n\r\n')
    target.write(head)
    bridge(socket, target)
  })

  // The standalone fixture has an HTTPS listener and one configured client origin.
  const backend = { hostname: '127.0.0.1', servername: 'game.local', port, ca: cert }
  server.on('upgrade', (req, socket, head) => {
    if (req.headers.host !== host || req.headers.origin !== origin) return socket.destroy()
    // An HTTP proxy can receive the full ws:// URL in the upgrade request.
    const { pathname, search } = new URL(req.url, origin)
    const upstream = request({ ...backend, path: pathname + search, headers: {
      ...req.headers, host: '127.0.0.1:' + port, origin: 'https://game.local',
    } })
    upstream.on('upgrade', (res, stream, rest) => {
      socket.write('HTTP/1.1 101 Switching Protocols\r\n' +
        Object.entries(res.headers).map(([k, v]) => k + ': ' + v + '\r\n').join('') + '\r\n')
      socket.write(rest)
      stream.write(head)
      bridge(socket, stream)
    })
    upstream.on('response', res => { res.resume(); socket.destroy() })
    upstream.on('error', () => socket.destroy()).end()
  })
  server.on('request', (req, res) => {
    if (req.headers.host !== host) return res.writeHead(403).end()
    if (state.offline) return req.socket.destroy()
    const { pathname, search } = new URL(req.url, origin)
    if (pathname.startsWith('/client/session/') || pathname.startsWith('/render-stream/')) {
      const headers = req.headers.authorization ? { authorization: req.headers.authorization } : {}
      request({ ...backend, path: pathname + search, headers }, async response => {
        res.writeHead(response.statusCode, response.headers)
        if (pathname !== '/client/session/profile.json') return response.pipe(res)
        const chunks = []
        for await (const chunk of response) chunks.push(chunk)
        const profile = Buffer.concat(chunks).toString()
        // Still a valid profile of the advertised length. Only its digest is wrong.
        const changed = profile.replace('Confirm', 'Decline')
        assert.notEqual(profile, changed)
        state.profiles++
        res.end(state.corrupt ? changed : profile)
      }).on('error', () => res.destroy()).end()
      return
    }
    let file = pathname.slice(1)
    if (!extname(file) && !files.has(file)) file = 'index.html'
    if (!files.has(file) || !types[extname(file)]) return res.writeHead(404).end()
    let body = readFileSync(join(site, file))
    if (file === 'index.html') {
      const meta = `<meta name="host-request" content="${++state.pages}">`
      body = state.legacy ? '<!doctype html><title>Old page</title>' : body.toString().replace('</head>', meta + '</head>')
    }
    if (file === 'sw.js') {
      state.workers++
      if (state.legacy) body = legacy
    }
    const versioned = file.startsWith('assets/') || file.startsWith('receiver/')
    const cache = versioned ? 'public, max-age=31536000, immutable' : file.endsWith('.html') ? 'no-store' : 'no-cache'
    res.writeHead(200, { ...headers, 'Cache-Control': cache,
      'Content-Type': file.endsWith('/build.txt') ? 'application/json' : types[extname(file)] })
    res.end(body)
  })
  return { origin, state, proxy: { server: 'http://127.0.0.1:' + proxy.address().port }, close() {
    if (secure) proxy.close()
    server.close()
  } }
}
