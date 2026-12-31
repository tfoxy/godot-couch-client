/** Locale negotiation shared in behavior with the native client. */
export const languages = ['en', 'zh-Hans', 'de', 'es-419', 'es-ES', 'fr', 'it', 'ja', 'ko', 'pl', 'pt-BR', 'ru', 'th', 'tr'] as const
export type Language = typeof languages[number]

/** Language, script and region, however a platform writes a tag: `zh-Hans-CN`,
 * `zh_CN_#Hans`, `es_US_#u-mu-celsius`, `de_DE.UTF-8@euro`. Variants and extensions are ignored. */
function parseTag(value: string): { code: string; script: string; region: string } {
  const [code = '', ...rest] = value.trim().toLowerCase().split(/[.@]/)[0]!.split(/[-_]/)
  let script = ''
  let region = ''
  for (const raw of rest) {
    const part = raw.replace(/^#/, '')
    if (part.length === 1) break
    if (!script && /^[a-z]{4}$/.test(part)) script = part
    else if (!region && /^([a-z]{2}|\d{3})$/.test(part)) region = part
  }
  return { code, script, region }
}

export function supportedLanguage(value: string | null | undefined): Language | undefined {
  const { code, script, region } = parseTag(value ?? '')
  // Only Simplified Chinese is offered: a written script decides, else the region.
  if (code === 'zh') return script === 'hans' || (!script && ['', 'cn', 'sg'].includes(region)) ? 'zh-Hans' : undefined
  if (code === 'pt') return region === '' || region === 'br' ? 'pt-BR' : undefined
  if (code === 'es') {
    if (region === '' || region === 'es') return 'es-ES'
    return /^(419|us|ar|bo|cl|co|cr|cu|do|ec|gt|hn|mx|ni|pa|pe|pr|py|sv|uy|ve)$/.test(region) ? 'es-419' : undefined
  }
  return languages.find(language => language === code)
}

/** An exact supported tag overrides the device preferences for QA. */
export function languageChoices(search: string, preferred: readonly string[], fallback?: string): Language[] {
  const override = new URLSearchParams(search).get('lang')
  const exact = languages.find(language => language === override)
  if (exact) return [exact]
  const choices: Language[] = []
  for (const candidate of [...preferred, fallback]) {
    const language = supportedLanguage(candidate)
    if (language && !choices.includes(language)) choices.push(language)
  }
  return choices
}

export function hostLanguage(offered: readonly string[], choices: readonly Language[]): string | undefined {
  for (const choice of choices) {
    if (offered.includes(choice)) return choice
    const match = offered.find(tag => supportedLanguage(tag) === choice)
    if (match) return match
  }
}
