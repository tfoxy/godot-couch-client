import { mkdirSync, readdirSync, renameSync } from 'node:fs'
import { join } from 'node:path'
import vue from '@vitejs/plugin-vue'
import { defineConfig } from 'vitest/config'
import { receiverVersion } from './receiver-version.ts'

export default defineConfig({
  // stage-client.sh rebuilds this package in place. Vite would keep serving the copy it bundled first.
  optimizeDeps: { exclude: ['@scenewire/render-stream-client'] },
  plugins: [
    vue(),
    {
      name: 'version-receiver',
      apply: 'build',
      config(_, { mode }) {
        const hosted = mode === 'hosted'
        const publicDir = hosted ? process.env.HOSTED_PUBLIC_DIR : join(import.meta.dirname, 'public')
        if (!publicDir) throw new Error('Use scripts/build-hosted-web.sh to stage the hosted receiver')
        const version = receiverVersion(join(publicDir, 'receiver'))
        return {
          publicDir,
          define: { 'import.meta.env.RECEIVER_BASE': JSON.stringify('/receiver/' + version + '/') },
          ...(hosted ? { build: { rolldownOptions: { input: join(import.meta.dirname, 'hosted.html') } } } : {}),
        }
      },
      generateBundle(_, bundle) {
        if (this.environment.config.mode !== 'hosted') return
        for (const file of Object.values(bundle)) {
          if (file.type === 'chunk' && file.moduleIds.some(id => id.includes('/src/address/')))
            throw new Error(`Address page code in ${file.fileName}`)
        }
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
