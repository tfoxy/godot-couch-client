import { mkdirSync, readdirSync, renameSync } from 'node:fs'
import { join } from 'node:path'
import vue from '@vitejs/plugin-vue'
import { defineConfig } from 'vitest/config'
import { receiverVersion } from './receiver-version.ts'

export default defineConfig({
  plugins: [
    vue(),
    {
      name: 'version-receiver',
      apply: 'build',
      config() {
        const version = receiverVersion(join(import.meta.dirname, 'public/receiver'))
        return { define: { 'import.meta.env.RECEIVER_BASE': JSON.stringify('/receiver/' + version + '/') } }
      },
      // Move only Vite's output copy. The development server and the next
      // receiver build still use the original public directory.
      writeBundle({ dir }) {
        if (!dir) throw new Error('Missing Vite output directory')
        const receiver = join(dir, 'receiver')
        const files = readdirSync(receiver)
        const target = join(receiver, receiverVersion(receiver))
        mkdirSync(target)
        for (const file of files) renameSync(join(receiver, file), join(target, file))
      },
    },
  ],
  test: {
    environment: 'happy-dom',
    include: ['tests/**/*.test.ts'],
  },
})
