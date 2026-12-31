import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, it, vi } from 'vitest'
import cases from '../../design/locale-cases.json'
import numberCases from '../../design/number-cases.json'
import { hostLanguage, languageChoices, languages } from '../src/locale'
import { englishText, language, localizeDocument, localizeNumber, plural, t } from '../src/i18n'

it.each(cases)('negotiates $expected for $preferred (override $override)', ({ override, preferred, fallback, expected, offered, host }) => {
  const choices = languageChoices(override ? `?lang=${override}` : '', preferred, fallback)
  expect(choices[0] ?? 'en').toBe(expected)
  expect(hostLanguage(offered ?? languages, choices) ?? '').toBe(host ?? choices[0] ?? '')
})

it('substitutes a name once, leaving the name untouched', () => {
  expect(t('settings.change_description', { name: '{from}', from: 'On', to: 'Off' })).toBe('{from}: On → Off')
  expect(englishText('health.apply', { name: 'Ada' })).toBe('Apply Ada')
})

it('uses the cardinal form and keeps exact decimals', () => {
  expect(plural('join.devices', 1)).toBe('1 device')
  expect(plural('join.devices', 3)).toBe('3 devices')
  expect(localizeNumber('-0.250')).toBe('-0.250')
})

it.each(languages)('writes decimals as %s does', async tag => {
  const original = window.location.href
  try {
    window.history.replaceState(null, '', `?lang=${tag}`)
    vi.resetModules()
    const client = await import('../src/i18n')
    expect(['1.50', '-0.25'].map(client.localizeNumber)).toEqual(numberCases[tag])
  } finally {
    window.history.replaceState(null, '', original)
    vi.resetModules()
  }
})

it.each(languages)('shows the hosts screen in %s', async tag => {
  const original = window.location.href
  try {
    window.history.replaceState(null, '', `?lang=${tag}`)
    vi.resetModules()
    const client = await import('../src/i18n')
    const source = readFileSync(join(import.meta.dirname, '../index.html'), 'utf8')
    const doc = new DOMParser().parseFromString(source, 'text/html')
    client.localizeDocument(doc)
    expect(doc.documentElement.lang).toBe(tag)
    const expected = JSON.parse(readFileSync(join(import.meta.dirname, '../../design/texts', `${tag}.json`), 'utf8'))
    expect(doc.querySelector('h1')!.textContent).toBe(expected['hosts.title'])
    expect(doc.querySelector('[data-text="hosts.connect"]')!.textContent).toBe(expected['hosts.connect'])
    expect(doc.querySelector('#address')!.getAttribute('placeholder')).toBe(expected['hosts.address_example'])
    expect(doc.querySelector('.entry-gear')!.getAttribute('aria-label')).toBe(expected['settings.title'])
  } finally {
    window.history.replaceState(null, '', original)
    vi.resetModules()
  }
})

it.each(['index.html', 'hosted.html'])('localizes the static entry and its accessibility attributes in %s', file => {
  const source = readFileSync(join(import.meta.dirname, '..', file), 'utf8')
  const doc = new DOMParser().parseFromString(source, 'text/html')
  doc.documentElement.lang = 'x-test'
  doc.querySelector('h1')!.textContent = 'stale heading'
  doc.querySelector('.entry-gear')!.setAttribute('aria-label', 'stale label')
  doc.querySelector('#player')!.setAttribute('placeholder', 'stale placeholder')
  localizeDocument(doc)
  expect(doc.documentElement.lang).toBe(language)
  expect(doc.querySelector('h1')!.textContent).toBe(file === 'index.html' ? t('hosts.title') : t('join.title'))
  expect(doc.querySelector('.entry-gear')!.getAttribute('aria-label')).toBe(t('settings.title'))
  expect(doc.querySelector('#player')!.getAttribute('placeholder')).toBe(t('join.name_placeholder'))
})
