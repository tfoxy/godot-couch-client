import assert from 'node:assert/strict'
import { writeFile } from 'node:fs/promises'
import { expect } from '@playwright/test'

// Observe the final gain without changing what reaches the muted browser's
// destination. Only the seat's looping sample supplies the 1 kHz signal.
async function listen(page) {
  await page.evaluate(() => {
    const connect = AudioNode.prototype.connect
    AudioNode.prototype.connect = function (destination, ...args) {
      const result = connect.call(this, destination, ...args)
      if (this instanceof GainNode && destination === this.context.destination) {
        AudioNode.prototype.connect = connect
        const analyser = this.context.createAnalyser()
        connect.call(this, analyser)
        const samples = new Float32Array(analyser.fftSize)
        const step = 2 * Math.PI * 1000 / this.context.sampleRate
        window.seatLevel = () => {
          analyser.getFloatTimeDomainData(samples)
          let sine = 0, cosine = 0, power = 0
          for (let i = 0; i < samples.length; i++) {
            sine += samples[i] * Math.sin(i * step)
            cosine += samples[i] * Math.cos(i * step)
            power += samples[i] ** 2
          }
          return {
            samples: samples.length, rms: Math.sqrt(power / samples.length),
            tone: 2 * Math.hypot(sine, cosine) / samples.length,
          }
        }
      }
      return result
    }
  })
}

export async function checkSound(page) {
  await listen(page)
  await page.locator('.shell .settings-button').click()
  const panel = page.getByRole('dialog', { name: 'Settings' })
  const tab = panel.getByRole('tab', { name: 'Sound' })
  const sound = panel.getByRole('switch', { name: 'Sound', exact: true })
  const volume = panel.getByRole('slider', { name: 'Sound volume' })
  const settled = () => page.evaluate(() => new Promise(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
  await expect(panel).toBeVisible()
  await settled()
  if (await tab.isVisible()) await tab.click()
  await expect(sound).not.toBeChecked()
  await sound.click()
  await expect(volume).toBeEnabled()
  const signal = await page.waitForFunction(() => {
    const level = window.seatLevel?.()
    return level && level.rms > 0.01 && level.tone > 0.01 && level
  }, undefined, { timeout: 15000 })
  const { samples, rms, tone } = await signal.jsonValue()
  await signal.dispose()

  const device = await page.context().newCDPSession(page)
  for (const [size, width, height, scale] of [
    ['desktop', 1280, 720, 1], ['phone-landscape', 889, 400, 2.7], ['phone-portrait', 400, 889, 2.7],
  ]) {
    await device.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: scale, mobile: scale > 1 })
    await settled()
    if (await tab.isVisible()) await tab.click()
    await sound.focus()
    await expect(sound).toBeChecked()
    await expect(volume).toBeInViewport({ ratio: 1 })
    // Capture at the emulated scale, which changes with the device.
    const { data } = await device.send('Page.captureScreenshot')
    const image = Buffer.from(data, 'base64')
    assert.equal(image.readUInt32BE(16), Math.round(width * scale))
    assert.equal(image.readUInt32BE(20), Math.round(height * scale))
    await writeFile(`artifacts/web/session-sound-${size}.png`, image)
  }
  console.log(`WEB_SOUND samples=${samples} rms=${rms.toFixed(5)} amplitude_1kHz=${tone.toFixed(5)}`)
}
