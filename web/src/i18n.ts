import { languageChoices, type Language } from './locale'
import english from './texts/texts-en'

type Key = keyof typeof english
type PluralBase<K> = K extends `${infer Base}.other` ? Base : never
type PluralKey = PluralBase<Key>
type Args = Record<string, string | number>
type Catalogue = Record<string, string>

// The locale is fixed for the lifetime of the page. Wait before evaluating
// components and modules that keep translated labels in constants.
export const choices: Language[] = typeof window === 'undefined' ? ['en'] : languageChoices(
  window.location.search, navigator.languages ?? [], navigator.language)
const requested = choices[0] ?? 'en'
const loaders = import.meta.glob<Catalogue>(['./texts/texts-*.ts', '!./texts/texts-en.ts'], { import: 'default' })
let catalogue: Catalogue = english
export let language: Language = 'en'
const load = loaders[`./texts/texts-${requested}.ts`]
if (load) {
  try {
    catalogue = await load()
    language = requested
  } catch {
    // English travels with the entry, even if the other script cannot be fetched.
  }
}

function interpolate(template: string, args: Args = {}): string {
  return template.replace(/\{([^{}]+)\}/g, (match, name: string) => String(args[name] ?? match))
}

export function englishText(key: Key, args?: Args): string {
  return interpolate(english[key], args)
}

export function t(key: Key, args?: Args): string {
  return interpolate(catalogue[key] ?? english[key], args)
}

const numbers = new Intl.NumberFormat(language, { useGrouping: false })
const cardinal = new Intl.PluralRules(language)
export function numberText(value: number): string {
  return numbers.format(value)
}

// Format the already-rounded number without changing a setting's exact tick
// or the number of decimal places chosen by rangeText.
const decimal = numbers.formatToParts(1.5).find(part => part.type === 'decimal')?.value ?? '.'
const minus = numbers.formatToParts(-1).find(part => part.type === 'minusSign')?.value ?? '-'
const digits = Array.from({ length: 10 }, (_, digit) => numbers.format(digit))
export function localizeNumber(ascii: string): string {
  return ascii.replace(/[0-9.-]/g, char => char === '.' ? decimal : char === '-' ? minus : digits[Number(char)])
}

export function plural(key: PluralKey, count: number, args: Args = {}): string {
  const form = `${key}.${cardinal.select(count)}`
  const fallback = `${key}.other` as Key
  return interpolate(catalogue[form] ?? catalogue[fallback] ?? english[fallback], { count: numberText(count), ...args })
}

/** The entry HTML has generated English text so it also reads before JS runs. */
export function localizeDocument(doc = document): void {
  doc.documentElement.lang = language
  for (const node of doc.querySelectorAll<HTMLElement>('[data-text]')) {
    node.textContent = t(node.dataset.text as Key)
  }
  for (const attribute of ['aria-label', 'placeholder']) {
    for (const node of doc.querySelectorAll(`[data-text-${attribute}]`)) {
      node.setAttribute(attribute, t(node.getAttribute(`data-text-${attribute}`) as Key))
    }
  }
}
