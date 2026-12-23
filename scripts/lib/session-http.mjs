import assert from 'node:assert/strict'

// Keep the client in the public address space. Only the tested context gets permission.
export function sessionOptions(origin, local) {
  const args = ['--enable-unsafe-swiftshader']
  if (local) args.push('--ip-address-space-overrides=' + new URL(origin).host + '=public')
  return { headless: true, args }
}

export async function sessionPage(browser, origin, local, options = {}) {
  const context = await browser.newContext({ ignoreHTTPSErrors: true, ...options })
  if (local) await context.grantPermissions(['local-network-access'], { origin })
  return context.newPage()
}

// A failed session can return to Hosts before any screenshot is taken.
export function sessionMask(page, local) {
  return local ? [page.getByLabel('Host address'), page.locator('#saved-hosts')] : []
}

// Check that one click and one key press were delivered in order and accepted by the host.
export function checkGesture(sent, received) {
  const inputs = sent.filter(m => m.type === 'input' && ['button', 'key'].includes(m.action.kind))
  assert.deepEqual(inputs.map(m => [m.action.button ?? m.action.key, m.action.pressed]),
    [['left', true], ['left', false], ['KeyA', true], ['KeyA', false]], 'Input edges')
  for (const input of inputs) {
    const outcomes = received.filter(m => m.type === 'result' && m.viewGeneration === input.viewGeneration &&
      m.requestId === input.requestId).map(m => m.outcome)
    assert.deepEqual(outcomes, ['ok'], 'Host result for each input edge')
  }
  assert(!received.some(m => m.type === 'access' && !m.allowed), 'Access lost during input')
}
