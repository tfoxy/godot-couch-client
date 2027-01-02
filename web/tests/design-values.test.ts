// The web client takes every colour and length from design/tokens.json.
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'

const src = join(import.meta.dirname, '../src')

const length = /(?<![\w.])-?(\d*\.?\d+)(px|r?em|ex|ch|r?lh|[sld]?v(?:w|h|i|b|min|max)|cq(?:w|h|i|b|min|max)|cm|mm|in|pt|pc|Q)(?![\w-])/g
const colour = /#(?:[0-9a-f]{8}|[0-9a-f]{6}|[0-9a-f]{3,4})(?![\w-])|\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(/gi
// In a declaration that takes a colour, any other word is a colour's name.
const colourProperty = /(?:^|[;{\s])((?:background|border|outline|text-decoration|column-rule)(?:-[a-z]+)*|(?:[a-z-]+-)?color|fill|stroke|box-shadow|text-shadow|filter)\s*:\s*([^;}]+)/g
const keywords = new Set(('transparent currentcolor none inherit initial unset revert auto solid dashed dotted double inset '
  + 'calc min max clamp linear-gradient radial-gradient drop-shadow ellipse circle at to top bottom left right center '
  + 'no-repeat repeat round').split(' '))

const uncommented = (text: string) => text.replace(/\/\*[\s\S]*?\*\/|<!--[\s\S]*?-->/g, ' ')
// A condition picks a layout; it draws nothing.
const unconditional = (text: string) => text.replace(/@(media|container)[^{;]*\{/g, '{')

function writtenColourNames(css: string): string[] {
  return [...css.matchAll(colourProperty)].flatMap(([, property, value]) => {
    const rest = value!.replace(/(?:var|env)\([^()]*\)/g, ' ').replace(colour, ' ').replace(length, ' ')
    return [...rest.matchAll(/(?<![\w-])[a-z][a-z-]*/gi)].map(([word]) => word)
      .filter(word => !keywords.has(word.toLowerCase())).map(word => `${property}: ${word}`)
  })
}

function written(text: string, css: string): string[] {
  return [
    // A whole dynamic viewport axis is room for layout, like 100% of a box.
    ...[...text.matchAll(length)].filter(match => Number(match[1]) !== 0 &&
      !['100dvw', '100dvh'].includes(match[0])).map(match => match[0]),
    ...[...text.matchAll(colour)].map(match => match[0]),
    ...writtenColourNames(css),
  ]
}

function inComponent(source: string): string[] {
  const text = unconditional(uncommented(source))
  const css = [...text.matchAll(/<style[^>]*>([\s\S]*?)<\/style>|\bstyle="([^"]*)"/g)]
    .map(match => match[1] ?? match[2]).join(';\n')
  const painted = [...text.matchAll(/\s(?:fill|stroke|stop-color|color)="([^"]*)"/g)]
    .map(match => match[1]!).filter(value => !/^(none|currentColor|var\(.*\))$/.test(value))
  return [...written(text, css), ...painted]
}

function inStyleSheet(source: string): string[] {
  const rules = unconditional(uncommented(source)).replace(/@import[^;]*;/g, '')
  return [...rules.matchAll(/([^{}]+)\{([^{}]*)\}/g)]
    .flatMap(([, selector, body]) => written(body!, body!).map(value => `${selector!.trim()} → ${value}`))
}

const themeColour = /<meta name="theme-color" content="([^"]*)"/

describe('shared design values', () => {
  it('finds a written colour or length, and allows what draws no size of its own', () => {
    const style = (body: string) => inComponent(`<style>a { ${body} }</style>`)
    for (const body of ['width: 44px', 'margin-top: -.5rem', 'height: 10dvh', 'color: #fff', 'color: white',
      'background: rgb(0, 0, 0)', 'border: var(--size-hairline) solid red', 'box-shadow: 0 0 0 2pt'])
      expect(style(body), body).not.toEqual([])
    for (const body of ['margin: 0', 'gap: 0px', 'width: 66%', 'width: 100dvh', 'height: 100dvw', 'grid-template-columns: 1fr 2fr', 'line-height: 1.5',
      'border: var(--size-hairline) solid var(--color-line)', 'background: transparent', 'color: currentColor',
      'padding: env(safe-area-inset-top)', 'width: calc(var(--size-touch) * 2)'])
      expect(style(body), body).toEqual([])
    expect(inComponent('<style>@media (max-height: 440px) { a { margin: 0 } }</style>')).toEqual([])
    expect(inComponent('<template><svg stroke="white" /><p style="width: 3px" /></template>')).toEqual(['3px', 'white'])
  })

  it('writes no colour or length in any component', () => {
    const found = readdirSync(src).filter(name => name.endsWith('.vue'))
      .flatMap(name => inComponent(readFileSync(join(src, name), 'utf8')).map(value => `${name}: ${value}`))
    expect(found).toEqual([])
  })

  it.each(['style.css', 'address/style.css'])('writes no colour or length in %s', path => {
    expect(inStyleSheet(readFileSync(join(src, path), 'utf8'))).toEqual([])
    // Selectors and conditions are read past; every declaration is read, the host page's too.
    expect(inStyleSheet('#add { margin: 0 } @media (max-height: 450px) { #hosts input { padding: 14px } }'))
      .toEqual(['#hosts input → 14px'])
    expect(inStyleSheet(':root { --accent: #9ce1c7 }')).toEqual([':root → #9ce1c7'])
  })

  it.each(['index.html', 'hosted.html'])('uses only the ground theme colour in %s', path => {
    const html = readFileSync(join(src, '..', path), 'utf8')
    const tokens = JSON.parse(readFileSync(join(src, '../../design/tokens.json'), 'utf8'))
    expect(html.match(themeColour)?.[1]).toBe(tokens.color.ground)
    expect(inComponent(html.replace(themeColour, ''))).toEqual([])
  })

  it('gives the installed app the ground colour', () => {
    const manifest = JSON.parse(readFileSync(join(src, '../public/manifest.webmanifest'), 'utf8'))
    const tokens = JSON.parse(readFileSync(join(src, '../../design/tokens.json'), 'utf8'))
    expect([manifest.theme_color, manifest.background_color]).toEqual([tokens.color.ground, tokens.color.ground])
  })
})
