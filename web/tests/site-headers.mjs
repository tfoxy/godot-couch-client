import { readFileSync } from 'node:fs'

// Apply the same root policy to both the static site and the isolated movement builds.
export function siteHeaders(path) {
  const [pattern, ...lines] = readFileSync(path, 'utf8').trim().split(/\r?\n/)
  if (pattern !== '/*') throw Error('Expected a single site-wide header policy')
  return Object.fromEntries(lines.map(line => {
    const colon = line.indexOf(':')
    if (colon < 1) throw Error('Malformed site header')
    return [line.slice(0, colon).trim(), line.slice(colon + 1).trim()]
  }))
}
