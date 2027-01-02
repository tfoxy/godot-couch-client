export function isAppleTouchDevice(browser: { userAgent: string; maxTouchPoints: number }): boolean {
  return /iPhone|iPad|iPod/i.test(browser.userAgent) ||
    (/Macintosh/.test(browser.userAgent) && browser.maxTouchPoints > 1)
}

interface InstallContext {
  userAgent: string
  maxTouchPoints: number
  fullscreenEnabled: boolean
  requestFullscreen: boolean
  exitFullscreen: boolean
  standalone: boolean
  displayStandalone: boolean
  displayFullscreen: boolean
  hosted: boolean
  running: boolean
  unencrypted: boolean
}

export function chooseInstallHint(context: InstallContext): boolean {
  return isAppleTouchDevice(context) &&
    !(context.fullscreenEnabled && context.requestFullscreen && context.exitFullscreen) &&
    !context.standalone && !context.displayStandalone && !context.displayFullscreen &&
    (context.hosted || (context.running && !context.unencrypted))
}
