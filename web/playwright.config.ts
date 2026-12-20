import { defineConfig } from '@playwright/test'

export default defineConfig({
  testDir: './tests',
  testMatch: '*.screenshot.ts',
  reporter: 'line',
  use: { browserName: 'chromium', headless: true },
  projects: [
    { name: 'desktop', use: { viewport: { width: 1280, height: 720 }, deviceScaleFactor: 1 } },
    { name: 'phone-landscape', use: { viewport: { width: 889, height: 400 }, deviceScaleFactor: 2.7, isMobile: true, hasTouch: true } },
    { name: 'phone-portrait', use: { viewport: { width: 400, height: 889 }, deviceScaleFactor: 2.7, isMobile: true, hasTouch: true } },
  ],
})
