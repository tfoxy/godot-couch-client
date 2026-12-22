import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

// Use the same sorted, relative URL and file digest pairs as prepare-web.py.
export function receiverVersion(directory: string): string {
  const files = readdirSync(directory).sort().map(name => [
    '/' + name, createHash('sha256').update(readFileSync(join(directory, name))).digest('hex'),
  ])
  return createHash('sha256').update(JSON.stringify(files)).digest('hex')
}
