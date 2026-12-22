// Make a distinct release from the existing production build without rebuilding
// the receiver or requiring the live host fixture.
import { createHash } from 'node:crypto'
import { appendFileSync, readFileSync, readdirSync, renameSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { receiverVersion } from '../receiver-version.ts'

const dist = process.argv[2]
const assets = join(dist, 'assets')
const [previous] = readdirSync(join(dist, 'receiver'))
const receiver = join(dist, 'receiver', previous)
const digest = bytes => createHash('sha256').update(bytes).digest('hex')
const manifest = join(receiver, 'build.json')
const build = JSON.parse(readFileSync(manifest))
for (const name of [build.glue, build.basis_worker]) appendFileSync(join(receiver, name), '\n// Next release\n')
for (const name of [build.wasm, build.basis_wasm]) {
  // Append a valid empty custom section named "B".
  appendFileSync(join(receiver, name), Buffer.from([0, 2, 1, 66]))
}
const wasm = readFileSync(join(receiver, build.wasm))
writeFileSync(manifest, JSON.stringify({ ...build, wasm_bytes: wasm.length, wasm_sha256: digest(wasm) }))

const version = receiverVersion(receiver)
renameSync(receiver, join(dist, 'receiver', version))

const entry = readdirSync(assets).find(name => /^index-.*\.js$/.test(name))
const validator = readdirSync(assets).find(name => /^guest_validator-.*\.js$/.test(name))
renameSync(join(assets, validator), join(assets, 'guest_validator-next.js'))
const script = readFileSync(join(assets, entry), 'utf8')
  .replaceAll(validator, 'guest_validator-next.js').replaceAll(previous, version)
renameSync(join(assets, entry), join(assets, 'index-next.js'))
writeFileSync(join(assets, 'index-next.js'), script)
const html = join(dist, 'index.html')
writeFileSync(html, readFileSync(html, 'utf8').replace(entry, 'index-next.js')
  .replace('<title>Couch Client</title>', '<title>Next release</title>'))
