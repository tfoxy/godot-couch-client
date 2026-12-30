/** Where the player left the settings: the tab, the selected row and the scroll. */
export interface PanelPlace {
  tab: string
  row: string
  scroll: number
  /** The panel's extent; the scroll means nothing at another one. */
  extent: string
}

/** Holds the last place for as long as its owner lives. */
export interface PanelMemory { left?: PanelPlace }

let last: { origin: string; memory: PanelMemory } | undefined

/** The same host's memory again, also after a lost connection; a new one for another host. */
export function panelMemory(origin: string): PanelMemory {
  if (last?.origin !== origin) last = { origin, memory: {} }
  return last.memory
}
