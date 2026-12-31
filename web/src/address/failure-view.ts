import { t } from '../i18n'
import type { Failure } from './check-failure'

const differences = [t('help.first_differs'), t('help.second_differs'), t('help.third_differs')]

function line(className: string, ...content: (Node | string)[]) {
  const element = document.createElement('span')
  element.className = className
  element.append(...content)
  return element
}

/** The address with the number that differs marked, which a screen reader is told in words. */
function address(value: string, part: number) {
  const marked: (Node | string)[] = []
  value.split('.').forEach((number, i) => {
    if (i) marked.push('.')
    if (i !== part) return marked.push(number)
    const differs = document.createElement('b')
    differs.textContent = number
    marked.push(differs)
  })
  marked.push(line('unseen', differences[part]))
  return line('compare-address', ...marked)
}

/** Fills the status line, so that all of it is announced. Its content is inline elements only. */
export function showFailure(status: HTMLElement, { title, advice, compared }: Failure, note?: string) {
  const parts: Node[] = [line('failure-title', title)]
  if (compared) parts.push(line('failure-compare',
    line('compare-name', t('common.device')), ' ', address(compared.device, compared.part), ' ',
    line('compare-name', t('common.game')), ' ', address(compared.game, compared.part),
    line('compare-same', t('help.same_prefix'))))
  if (advice.length === 1) parts.push(line('failure-advice', advice[0]))
  else if (advice.length) {
    const list = line('failure-checks', ...advice.map(text => {
      const item = line('', text)
      item.setAttribute('role', 'listitem')
      return item
    }))
    list.setAttribute('role', 'list')
    parts.push(list)
  }
  if (note) parts.push(line('failure-note', note))
  status.replaceChildren(...parts)
}
