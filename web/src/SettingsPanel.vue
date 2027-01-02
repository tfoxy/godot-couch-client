<script setup lang="ts">
import { keepWords, numberText, sentence, sentenceGap, sentences, t } from './i18n'
import { computed, nextTick, onBeforeUnmount, provide, ref, useSlots, watch } from 'vue'
import { onCloseRequest } from './close-request'
import type { Applies, CoreAdapter, Preset, Setting, SettingGroup, SettingValue } from './core-api'
import type { IconName } from './icons'
import PanelIcon from './PanelIcon.vue'
import { preferences, supportsMovement, supportsPrediction } from './join/preferences'
import { movingBackground, movingEffects, movingParticles } from './moving-effects'
import { pictureResolution, pictureResolutionSteps } from './picture-resolution'
import { unlockSound } from './browser-sound'
import { shownSections, type PanelSetting } from './panel-pages'
import type { PanelMemory } from './panel-place'
import PresetRow from './PresetRow.vue'
import { changesHost, groupInfo, namedSettings, presetKind, sentToHost, settingKind, type Kind } from './setting-kinds'
import SettingRow from './SettingRow.vue'
import SettingsFeedback from './SettingsFeedback.vue'
import { useSettingsEdit } from './use-settings-edit'
import { whileShown } from './while-shown'
import type { SecureWays } from './secure-hint'
import SecureHint from './SecureHint.vue'
import InstallHint from './InstallHint.vue'
import { chooseInstallHint } from './install-hint'

const props = withDefaults(defineProps<{
  api?: CoreAdapter; joining?: boolean; statsPillOn: boolean; awake?: boolean; unencrypted?: boolean
  otherPage?: string
  secureWays?: SecureWays
  hostShaders?: boolean
  soundReason?: string
  /** A session without control of the host: nothing may be sent to it. */
  viewOnly?: boolean
  /** The host says that this player's settings also change a screen that others look at. */
  sharedScreen?: boolean
  memory?: PanelMemory
  sideways?: boolean
}>(), { awake: undefined, viewOnly: false, sharedScreen: false, memory: undefined })
const emit = defineEmits<{
  close: []; toggleStats: [on: boolean]; toggleAwake: [on: boolean]
}>()
const slots = useSlots()
const api = props.api
const hosted = import.meta.env.MODE === 'hosted'
const installHint = computed(() => chooseInstallHint({
  userAgent: navigator.userAgent, maxTouchPoints: navigator.maxTouchPoints,
  fullscreenEnabled: document.fullscreenEnabled,
  requestFullscreen: !!document.documentElement.requestFullscreen,
  exitFullscreen: !!document.exitFullscreen,
  standalone: (navigator as Navigator & { standalone?: boolean }).standalone === true,
  displayStandalone: window.matchMedia('(display-mode: standalone)').matches,
  displayFullscreen: window.matchMedia('(display-mode: fullscreen)').matches,
  hosted, running: !!api, unencrypted: !!props.unencrypted,
}))
const manifest = api?.settings_manifest ?? { settings: [], presets: [] }
const state = ref(api?.settings_state() ?? { saved: {}, visible_keys: [], preset_ids: [] })
const { error, confirmation, changes, apply, confirmHost } = useSettingsEdit(api, refresh, () => props.viewOnly)

const statsPillRow: Setting = {
  key: 'shell:show_stats_pill', type: 'bool', default: false, label: t('settings.stats_pill'),
  group: 'display', applies: 'live', help: t('settings.stats_pill_help'),
}
const awakeRow: Setting = {
  key: 'shell:awake', type: 'bool', default: false, label: t('settings.awake'), group: 'display', applies: 'live',
}
const pictureResolutionRow: Setting = {
  key: 'shell:picture_resolution', type: 'enum', default: '1', label: t('settings.picture_resolution'), group: 'performance', applies: 'live',
  help: t('settings.picture_resolution_help'),
  options: pictureResolutionSteps.map(scale => ({ value: String(scale), label: `${numberText(scale * 100)}%` })),
}
const movingEffectsRow: Setting = {
  key: 'shell:moving_effects', type: 'bool', default: true, label: t('settings.moving_effects'), group: 'performance', applies: 'live',
  help: t('settings.moving_effects_help'),
}
const movingParticlesRow: Setting = {
  key: 'shell:moving_particles', type: 'bool', default: true, label: t('settings.moving_particles'), group: 'performance', applies: 'live',
  help: t('settings.moving_particles_help'),
}
const movingBackgroundRow: Setting = {
  key: 'shell:moving_background', type: 'bool', default: true, label: t('settings.moving_background'), group: 'performance', applies: 'live',
  help: t('settings.moving_background_help'),
}
const motion = new Map([
  [movingEffectsRow.key, movingEffects],
  [movingParticlesRow.key, movingParticles],
  [movingBackgroundRow.key, movingBackground],
])
const soundRow: Setting = {
  key: 'shell:sound', type: 'bool', default: false, label: t('settings.sound'), group: 'sound', applies: 'live',
  help: t('settings.sound_help'),
}
const volumeRow: Setting = {
  key: 'shell:sound-volume', type: 'range', default: 100, label: t('settings.sound_volume'), group: 'sound', applies: 'live',
  min: 0, max: 100, step: 5,
}
const joinRows: PanelSetting[] = [
  { key: 'shell:join-name', type: 'text', label: t('join.name'), group: 'controls' },
]
if (import.meta.env.MODE !== 'hosted') joinRows.push({
  key: 'shell:join-automatic', type: 'bool', default: false, label: t('join.automatic'), group: 'controls',
})
if (supportsMovement) joinRows.push({
  key: 'shell:join-extra', type: 'bool', default: true, label: t('settings.extra_controls'), group: 'controls', applies: 'reconnect',
})
if (supportsPrediction) joinRows.push({
  key: 'shell:join-prediction', type: 'bool', default: true, label: t('settings.prediction'), group: 'controls', applies: 'reconnect',
})
const shellRows: PanelSetting[] = [statsPillRow]
if (props.awake !== undefined) shellRows.push(awakeRow)
if (props.joining) {
  shellRows.push(pictureResolutionRow)
  if (!api || props.hostShaders) shellRows.push(movingEffectsRow)
  shellRows.push(movingParticlesRow, movingBackgroundRow, ...joinRows, soundRow, volumeRow)
}
const sections = computed(() => {
  const rows: PanelSetting[] = [...shellRows]
  if (props.otherPage) rows.push({
    key: 'shell:other-page', type: 'link', group: 'advanced', label: t('hosts.other_page'), href: props.otherPage,
  })
  return shownSections(manifest.settings, state.value.visible_keys, rows)
})
const presets = computed(() => manifest.presets.filter(preset => presetKind(preset, manifest.settings)))
// What each preset does now, without the unavailable settings. The adapter is
// not reactive: a new state is what brings a new reading.
const presetValues = computed(() => {
  void state.value
  return new Map(api ? presets.value.map(preset => [preset.id, api.available(preset.values)]) : [])
})
const valuesNow = (preset: Preset) => presetValues.value.get(preset.id)!
/** Undefined when nothing is left of the preset. */
const kindNow = (preset: Preset) => presetKind({ ...preset, values: valuesNow(preset) }, manifest.settings)
// A view-only player may still apply a preset that changes nothing on the host.
// One that does nothing now never becomes the current one, so the stepper could
// not get past it.
const refusedPresets = computed(() => presets.value.filter(preset => !kindNow(preset) ||
  props.viewOnly && changesHost(manifest.settings, state.value.saved, valuesNow(preset))).map(preset => preset.id))
const firstGroup = computed(() => sections.value[0]!.group)

const isWide = () => props.sideways ? window.innerHeight > window.innerWidth : window.innerWidth > window.innerHeight
const wide = ref(isWide())
// One page holds every category while it fits; `paged` is one category at a time.
const paged = ref(false)
let left = props.memory?.left
const onSession = ref(left?.tab === 'session' && !!slots.session)
const category = ref<SettingGroup>(firstGroup.value)
const current = computed(() => sections.value.find(section => section.group === category.value) ?? sections.value[0]!)

type TabId = 'session' | 'settings' | SettingGroup
const tabs = computed(() => {
  const list: { id: TabId; name: string; icon: IconName }[] = paged.value
    ? sections.value.map(section => ({ id: section.group, ...groupInfo[section.group] }))
    : [{ id: 'settings', name: t('settings.title'), icon: 'settings' }]
  return slots.session ? [{ id: 'session' as TabId, name: t('session.title'), icon: 'session' as IconName }, ...list] : list
})
const tab = computed<TabId>(() => onSession.value ? 'session'
  : !paged.value ? 'settings' : current.value.group)

// Outside the grammar of setting keys, so that no setting is taken for it.
const PRESETS = 'shell:presets'
const pageKeys = computed(() => {
  const page = paged.value ? [current.value] : sections.value
  const keys = page.flatMap(section => section.settings.map(setting => setting.key))
  return presets.value.length && page[0]!.group === firstGroup.value ? [PRESETS, ...keys] : keys
})
const picked = ref(left?.row ?? '')
const selected = computed(() => pageKeys.value.includes(picked.value) ? picked.value : pageKeys.value[0]!)
const HELP = 'settings-help'
function describedby(key: string) { return selected.value === key ? HELP : undefined }

const appliesText: Record<Applies, string> = {
  live: t('settings.live'), reconnect: t('settings.reconnect'), session: t('settings.next_session'),
}
const appliesOrder: Applies[] = ['live', 'reconnect', 'session']
// What the preset row says is about the preset that has focus, or else the one
// it shows: never about all of them together.
const focusedPreset = ref<string>()
const presetStepping = ref(false)
// Several presets can match at once. The one applied last is the one a stepper
// shows and steps from, for as long as it matches.
const applied = ref<string>()
const matchedPresets = computed(() => presets.value.filter(preset => state.value.preset_ids.includes(preset.id)))
const currentPreset = computed(() =>
  matchedPresets.value.find(preset => preset.id === applied.value) ?? matchedPresets.value[0])
watch(() => state.value.preset_ids, ids => {
  if (applied.value !== undefined && !ids.includes(applied.value)) applied.value = undefined
})
const shownPresets = computed(() => {
  const focused = presets.value.find(preset => preset.id === focusedPreset.value)
  if (focused) return [focused]
  // A lone button is on screen whether it matches or not.
  if (!currentPreset.value) return presets.value.length === 1 ? presets.value : []
  return presetStepping.value ? [currentPreset.value] : matchedPresets.value
})
const presetsKind = computed(() => shownPresets.value.map(kindNow)
  .reduce<Kind | undefined>((widest, kind) => kind && (!widest || kind.width > widest.width) ? kind : widest, undefined))
const presetsMark = computed(() => presets.value.map(preset => presetKind(preset, manifest.settings)!)
  .find(kind => kind.marked)?.name)
const help = computed((): { kind?: Kind; rest: (string | undefined)[] } => {
  if (selected.value === PRESETS) {
    const [preset] = shownPresets.value
    if (!preset) return { rest: [] }
    const named = shownPresets.value.flatMap(shown => namedSettings(manifest.settings, valuesNow(shown)))
    const latest = named
      .reduce((found, setting) => Math.max(found, appliesOrder.indexOf(setting.applies ?? 'session')), 0)
    return { kind: presetsKind.value, rest: [preset.hint, named.length ? appliesText[appliesOrder[latest]!] : undefined] }
  }
  const setting = sections.value.flatMap(section => section.settings).find(item => item.key === selected.value)
  if (!setting) return { rest: [] }
  if (setting.type === 'link') return { rest: [t('settings.other_page_help')] }
  if (setting === soundRow && props.soundReason) return { kind: settingKind(setting), rest: [props.soundReason] }
  if (!api) return { kind: settingKind(setting), rest: [motion.has(setting.key) || setting === pictureResolutionRow ? setting.help : undefined, appliesText.session] }
  return { kind: settingKind(setting), rest: [setting.help, appliesText[setting.applies ?? 'session']] }
})
// Who the change reaches comes first and is set apart.
const helpKind = computed(() => help.value.kind ? sentence(help.value.kind.name) : '')
const helpRest = computed(() => sentences(help.value.rest.map(part => sentence(part ?? ''))))
// A strip that has to scroll must be reachable without a pointer.
const helpStrip = ref<HTMLElement | null>(null)
const helpScrolls = ref(false)
function checkHelp() {
  const element = helpStrip.value
  helpScrolls.value = !!element && element.scrollHeight > element.clientHeight
}
watch([helpKind, helpRest, onSession], checkHelp, { flush: 'post' })
// Another row, or another preset, is read from its start.
watch(() => [selected.value, ...selected.value === PRESETS ? shownPresets.value.map(preset => preset.id) : []].join(' '),
  () => {
    if (helpStrip.value) helpStrip.value.scrollTop = 0
    checkHelp()
  }, { flush: 'post' })

function refresh() { if (api) state.value = api.settings_state() }
api?.addEventListener('settings_changed', refresh)

function value(setting: PanelSetting): SettingValue {
  if (setting.type === 'link') return setting.href
  if (setting.key === 'shell:join-name') return preferences.name
  if (setting.key === 'shell:join-automatic') return preferences.automatic
  if (setting.key === 'shell:join-extra') return preferences.layer !== 'C'
  if (setting.key === 'shell:join-prediction') return preferences.layer === 'A'
  if (setting === soundRow) return preferences.sound
  if (setting === volumeRow) return preferences.soundVolume
  if (setting.key === statsPillRow.key) return props.statsPillOn
  if (setting.key === awakeRow.key) return props.awake === true
  if (setting === pictureResolutionRow) return String(pictureResolution.value)
  return motion.get(setting.key)?.value ?? state.value.saved[setting.key]!
}

function change(key: string, next: SettingValue) {
  if (key === 'shell:join-name') { preferences.name = String(next); return }
  if (key === 'shell:join-automatic') { preferences.automatic = next === true; return }
  if (key === 'shell:join-extra') { preferences.layer = next ? 'B' : 'C'; return }
  if (key === 'shell:join-prediction') { preferences.layer = next ? 'A' : 'B'; return }
  if (key === soundRow.key) {
    preferences.sound = next === true
    if (preferences.sound) unlockSound()
    return
  }
  if (key === volumeRow.key) {
    preferences.soundVolume = Number(next)
    if (preferences.soundVolume) unlockSound()
    return
  }
  if (key === statsPillRow.key) return emit('toggleStats', next === true)
  if (key === awakeRow.key) return emit('toggleAwake', next === true)
  if (key === pictureResolutionRow.key) { pictureResolution.value = Number(next); return }
  const choice = motion.get(key)
  if (choice) { choice.value = next === true; return }
  if (api) apply({ [key]: next }, confirmed => api.change_settings({ [key]: next }, confirmed))
}

function applyPreset(id: string) {
  if (!api) return
  const values = presets.value.find(preset => preset.id === id)!.values
  apply(values, confirmed => {
    const result = api.apply_preset(id, confirmed)
    if (result.ok) applied.value = id
    return result
  })
}

const panel = ref<HTMLElement | null>(null)
const list = ref<HTMLElement | null>(null)
const resumeButton = ref<HTMLButtonElement | null>(null)

function controlIn(row: Element | null | undefined): HTMLElement | null {
  return row?.querySelector<HTMLElement>('[aria-pressed="true"]:not(:disabled)')
    ?? row?.querySelector<HTMLElement>('button:not(:disabled):not([aria-disabled="true"]), input:not(:disabled), a[href]')
    ?? null
}

// Where focus belongs when the control that had it cannot keep it.
function fallbackFocus(): HTMLElement | null {
  if (onSession.value) return resumeButton.value
  return controlIn(panel.value?.querySelector('[data-selected]')) ?? resumeButton.value
}

watch(() => props.viewOnly, async lost => {
  if (!lost) return
  await nextTick()
  const active = document.activeElement
  if (!panel.value?.contains(active) || active?.matches(':disabled')) fallbackFocus()?.focus({ preventScroll: true })
})

// Leaving the slider ends its edit first. A change that has to be asked about
// keeps the panel open for the answer.
function close() {
  const active = document.activeElement
  if (active instanceof HTMLInputElement && panel.value?.contains(active)) active.blur()
  if (confirmation.value) return
  // The list has its scroll only while it is in the page.
  leave()
  emit('close')
}
onCloseRequest(close)

function focusTab(id: TabId) {
  panel.value?.querySelector<HTMLElement>(`[data-tab="${id}"]`)?.focus()
}

// A category that goes takes the player to another page, and they stay there
// when it returns. A record of the host can also take only the row that has
// focus. Runs before the rows are redrawn, while focus is still known.
watch(sections, async shown => {
  const active = document.activeElement as HTMLElement | null
  const held = panel.value?.contains(active)
  if (!shown.some(section => section.group === category.value)) {
    category.value = shown[0]!.group
    picked.value = selected.value
  }
  await nextTick()
  if (!held || panel.value?.contains(document.activeElement)) return
  if (active!.dataset.tab) focusTab(tab.value)
  else fallbackFocus()?.focus({ preventScroll: true })
})

function openTab(id: TabId) {
  onSession.value = id === 'session'
  if (id !== 'session' && id !== 'settings') category.value = id
  picked.value = ''
  picked.value = selected.value
  if (list.value) list.value.scrollTop = 0
}

function tabKey(event: KeyboardEvent) {
  const ids = tabs.value.map(item => item.id)
  const at = ids.indexOf(tab.value)
  const next = {
    [wide.value ? 'ArrowUp' : 'ArrowLeft']: (at + ids.length - 1) % ids.length,
    [wide.value ? 'ArrowDown' : 'ArrowRight']: (at + 1) % ids.length,
    Home: 0,
    End: ids.length - 1,
  }[event.key]
  if (next === undefined) return
  event.preventDefault()
  openTab(ids[next]!)
  focusTab(ids[next]!)
}

// Each choice control's own measurement: its form sets the height of its row.
const choiceFits = new Set<() => void>()
provide('choice-fits', choiceFits)

// Called on opening and on a change of size or text size only, so a row that
// appears or goes never moves the player to another page.
async function paginate() {
  const element = list.value
  const grid = element?.parentElement
  if (!element || !grid) return
  const keep = selected.value
  // The card can have focus on a single page while a row in another group is picked.
  // When that page splits, keep the card and its modal on Display.
  const atInstall = panel.value?.querySelector('.install-dialog[open]') || document.activeElement?.closest('.install-hint')
  const group = atInstall ? 'display' : keep === PRESETS ? firstGroup.value
    : sections.value.find(section => section.settings.some(setting => setting.key === keep))?.group
  const focusedTab = panel.value?.contains(document.activeElement)
    ? (document.activeElement as HTMLElement).dataset.tab : undefined
  // Measured with every row and heading, and the help strip as the selected row
  // fills it.
  grid.classList.add('measuring')
  // Rows of other pages have a width only now, and no observer has run yet.
  for (const fit of choiceFits) fit()
  await nextTick()
  const fits = element.scrollHeight <= element.clientHeight
  grid.classList.remove('measuring')
  if (group) category.value = group
  // Keep the device categories available even when all the device rows fit.
  paged.value = !api || !fits
  picked.value = keep
  // The same page's tab keeps focus. Categories that merged or split leave the
  // current page's tab.
  if (focusedTab) void nextTick(() =>
    focusTab(tabs.value.some(item => item.id === focusedTab) ? focusedTab as TabId : tab.value))
}

// What the page decision depends on. The list's own height also changes with
// the help strip and the banner, which decide nothing.
let measured = ''
function extent() {
  return `${panel.value?.clientWidth}x${panel.value?.clientHeight} ${getComputedStyle(document.documentElement).fontSize}`
}

async function resized() {
  wide.value = isWide()
  await nextTick()
  await paginate()
  measured = extent()
  checkHelp()
  await nextTick()
  keepFocusInView()
}

// A smaller list may leave the focused control outside it.
function keepFocusInView() {
  const active = document.activeElement
  if (!(active instanceof HTMLElement) || !list.value?.contains(active)) return
  // The row where it fits, and in any case the control.
  active.closest('.setting-row, .preset-row')?.scrollIntoView({ block: 'nearest' })
  active.scrollIntoView({ block: 'nearest' })
}

watch(() => props.sideways, resized, { flush: 'post' })

let observer: ResizeObserver | undefined
let built = false

function leave() {
  if (props.memory && list.value?.isConnected)
    props.memory.left = { tab: tab.value, row: selected.value, scroll: list.value.scrollTop, extent: extent() }
}

whileShown(async () => {
  window.addEventListener('resize', resized)
  left = props.memory?.left
  error.value = ''
  focusedPreset.value = undefined
  const kept = built && left?.extent === extent()
  built = true
  wide.value = isWide()
  measured = extent()
  if (typeof ResizeObserver !== 'undefined') {
    // A larger root text size resizes the list without resizing the window.
    observer = new ResizeObserver(() => requestAnimationFrame(() => {
      if (list.value && extent() !== measured) void resized()
    }))
    observer.observe(list.value!)
  }
  // Kept pages were decided at this size.
  if (!kept) await paginate()
  const row = selected.value
  picked.value = ''
  picked.value = row
  await nextTick()
  const scroll = left?.extent === extent() ? left.scroll : undefined
  if (list.value && scroll !== undefined) list.value.scrollTop = scroll
  ;(firstControl(scroll !== undefined) ?? resumeButton.value)?.focus({ preventScroll: true })
  // The focused control's help may be longer than what was measured.
  await nextTick()
  if (!kept) await paginate()
  checkHelp()
  if (!left) return
  await nextTick()
  if (list.value && scroll !== undefined) list.value.scrollTop = scroll
  else keepFocusInView()
  panel.value?.querySelector(`[data-tab="${tab.value}"]`)?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
}, () => {
  leave()
  observer?.disconnect()
  window.removeEventListener('resize', resized)
})

// Where focus goes on opening: the selected row, or else the first that can be
// used. With `inView`, only what the list shows, so that it need not move.
function firstControl(inView: boolean): HTMLElement | undefined {
  const page = onSession.value ? '.session-page button:not(.leave)'
    : '.setting-group:not(.off) :is(.setting-row, .preset-row)'
  const rows = [...panel.value?.querySelectorAll<HTMLElement>(page) ?? []]
  if (left) rows.sort((a, b) => Number(b.matches('[data-selected]')) - Number(a.matches('[data-selected]')))
  const bounds = list.value?.getBoundingClientRect()
  return rows.filter(row => {
    const box = row.getBoundingClientRect()
    return !inView || !bounds || (props.sideways
      ? box.left >= bounds.left - 1 && box.right <= bounds.right + 1
      : box.top >= bounds.top - 1 && box.bottom <= bounds.bottom + 1)
  }).map(row => onSession.value ? row.matches(':disabled') ? null : row : controlIn(row)).find(control => control !== null)
}

onBeforeUnmount(() => {
  api?.removeEventListener('settings_changed', refresh)
})
</script>

<template>
  <aside id="settings-panel" ref="panel" class="settings-panel" :class="wide ? 'wide' : 'tall'" role="dialog"
    :aria-label="t('settings.title')" @keydown.esc.stop.prevent="close">
    <div class="panel-grid">
      <div class="panel-tabs" role="tablist" :aria-label="t('settings.categories')" :aria-orientation="wide ? 'vertical' : 'horizontal'"
        @keydown="tabKey">
        <button v-for="item in tabs" :id="`tab-${item.id}`" :key="item.id" type="button" role="tab" :data-tab="item.id"
          :aria-selected="tab === item.id" aria-controls="settings-list" :tabindex="tab === item.id ? 0 : -1"
          :aria-label="item.name" @click="openTab(item.id)">
          <PanelIcon :name="item.icon" />
          <span class="tab-name">{{ keepWords(item.name) }}</span>
        </button>
      </div>
      <div class="panel-stats"><slot name="stats"><span v-if="!api" class="panel-title">{{ t('settings.title') }}</span></slot></div>
      <div class="panel-banner">
        <strong v-if="unencrypted" class="connection-warning">{{ t('hosts.unencrypted') }}</strong>
        <p v-if="soundReason" class="sound-reason" role="status">{{ soundReason }}</p>
        <p v-if="sharedScreen" class="shared-screen" role="status">{{ t('settings.shared_screen') }}</p>
        <SettingsFeedback :confirming="confirmation !== null" :changes="changes" :error="error" :view-only="viewOnly"
          :fallback="fallbackFocus" @cancel="confirmation = null" @confirm="confirmHost" />
      </div>
      <div id="settings-list" ref="list" class="settings-scroll" :class="{ paged }" role="tabpanel" :aria-labelledby="`tab-${tab}`">
        <SecureHint v-if="unencrypted" :ways="secureWays" />
        <section v-for="section in sections" :key="section.group" class="setting-group" data-page="settings"
          :data-group="section.group" :class="{ off: onSession || (paged && section.group !== current.group) }">
          <h3>{{ groupInfo[section.group].name }}</h3>
          <InstallHint v-if="section.group === 'display' && installHint" :hosted="hosted" />
          <PresetRow v-if="section.group === firstGroup && presets.length" :presets="presets" :active="state.preset_ids" :current="currentPreset?.id"
            :kind="presetsKind" :mark="presetsMark" :refused="refusedPresets" :selected="selected === PRESETS" :describedby="describedby(PRESETS)"
            @apply="applyPreset" @select="picked = PRESETS" @focused="focusedPreset = $event"
            @stepping="presetStepping = $event" />
          <SettingRow v-for="setting in section.settings" :key="setting.key" :setting="setting" :value="value(setting)"
            :selected="selected === setting.key" :describedby="describedby(setting.key)" :sideways="sideways"
            :disabled="(viewOnly && sentToHost(setting)) || (setting === volumeRow && !preferences.sound)
              || (setting.key === 'shell:join-prediction' && preferences.layer === 'C')"
            @change="change(setting.key, $event)" @select="picked = setting.key" />
        </section>
        <div v-if="$slots.session" class="session-page" data-page="session" :class="{ off: !onSession }">
          <slot name="session" />
        </div>
      </div>
      <p v-show="!onSession" :id="HELP" ref="helpStrip" class="panel-help" :tabindex="helpScrolls ? 0 : undefined">
        <PanelIcon name="info" />
        <span><b :class="{ 'all-seats': help.kind?.marked }">{{ helpKind }}</b>{{ helpKind && helpRest ? sentenceGap : '' }}{{ helpRest }}</span>
      </p>
      <button ref="resumeButton" class="panel-resume" type="button" :aria-label="api ? t('settings.resume') : t('common.close')" @click="close">
        <PanelIcon :name="api ? 'resume' : 'close'" />
        <span class="resume-name">{{ keepWords(api ? t('settings.resume') : t('common.close')) }}</span>
      </button>
      <button v-if="!wide" class="panel-close" type="button" :aria-label="t('settings.close')" @click="close">
        <PanelIcon name="close" />
      </button>
    </div>
  </aside>
</template>

<style scoped>
.settings-panel { position: absolute; z-index: 5; min-height: 0; background: var(--color-surface); container-type: inline-size; }
.settings-panel.wide { inset: 0 0 0 auto; width: min(var(--size-panel), 66%); border-left: var(--size-hairline) solid var(--color-line); padding: var(--safe-top) var(--safe-right) var(--safe-bottom) 0; }
.settings-panel.tall { inset: auto 0 0; height: var(--size-sheet); border-top: var(--size-hairline) solid var(--color-line); border-radius: var(--size-radius-l) var(--size-radius-l) 0 0; padding: 0 var(--safe-right) var(--safe-bottom) var(--safe-left); }
.panel-grid { display: grid; height: 100%; min-height: 0; }
.wide .panel-grid {
  /* The rail widens to the longest word of its names, which differs by language. */
  grid-template-columns: minmax(var(--size-rail), min-content) minmax(0, 1fr);
  grid-template-rows: auto auto minmax(0, 1fr) fit-content(30%);
  grid-template-areas: "tabs stats" "tabs banner" "tabs list" "resume help";
}
.tall .panel-grid {
  grid-template-columns: minmax(0, 1fr) auto;
  grid-template-rows: auto auto auto minmax(0, 1fr) fit-content(30%) auto;
  grid-template-areas: "stats close" "tabs tabs" "banner banner" "list list" "help help" "resume resume";
}
/* The rail's ground runs the whole height, behind the categories and Resume. */
.wide .panel-grid::before { content: ''; grid-column: 1; grid-row: 1 / -1; background: var(--color-ground); }
.panel-tabs { grid-area: tabs; display: flex; min-width: 0; min-height: 0; }
.wide .panel-tabs { position: relative; flex-direction: column; overflow-y: auto; }
.tall .panel-tabs { overflow-x: auto; border-bottom: var(--size-hairline) solid var(--color-line); }
button { display: flex; flex: none; align-items: center; justify-content: center; gap: var(--size-space-2); min-width: var(--size-touch); min-height: var(--size-touch); border: 0; border-radius: var(--size-radius-s); background: transparent; font-size: var(--size-text-m); }
button:focus-visible { outline: var(--size-focus) solid var(--color-accent); outline-offset: calc(-1 * var(--size-focus)); }
.panel-tabs button { gap: var(--size-space-1); }
.wide .panel-tabs button { justify-content: flex-start; padding: var(--size-space-1) var(--size-space-2); text-align: left; overflow-wrap: break-word; }
/* A name breaks only at a space, also in Japanese and Chinese; without room, `break-word` still breaks it. */
.panel-tabs button, .panel-resume { word-break: keep-all; }
.wide .panel-tabs button[aria-selected="true"] { background: var(--color-selected); color: var(--color-accent); }
.tall .panel-tabs button { flex: 1 0 auto; padding: var(--size-space-1); border-radius: 0; }
/* Keep the full set of categories in view on a portrait phone. */
@container (max-width: 28rem) {
  .tall .panel-tabs:has(button:nth-child(7)) button { font-size: var(--size-text-s); }
}
.tall .panel-tabs button[aria-selected="true"] { background: var(--color-raised); color: var(--color-accent); box-shadow: inset 0 calc(-1 * var(--size-focus)) var(--color-accent); }
/* Names alone, so that more tabs fit. */
.tall .panel-tabs .panel-icon { display: none; }
.panel-stats { grid-area: stats; display: flex; flex-direction: column; justify-content: center; min-width: 0; padding: 0 var(--size-space-3); }
.panel-title { display: flex; align-items: center; min-height: var(--size-bar); color: var(--color-muted); font-size: var(--size-text-s); }
.panel-banner { grid-area: banner; min-width: 0; }
.connection-warning { display: block; padding: var(--size-space-2) var(--size-space-3); }
.sound-reason, .shared-screen { margin: 0; padding: var(--size-space-2) var(--size-space-3); border-bottom: var(--size-hairline) solid var(--color-line); color: var(--color-muted); font-size: var(--size-text-s); }
.settings-scroll { grid-area: list; min-width: 0; min-height: 0; overflow-y: auto; overscroll-behavior: contain; }
.settings-scroll :deep(.secure-hint) { padding: 0 var(--size-space-3) var(--size-space-2); }
.setting-group h3 { margin: 0; padding: var(--size-space-3) var(--size-space-3) var(--size-space-1); color: var(--color-accent); font-size: var(--size-text-s); }
.paged .setting-group h3, .off { display: none; }
.measuring [data-page="settings"], .measuring .setting-group h3 { display: block; }
.measuring [data-page="session"] { display: none; }
.session-page { padding: 0 var(--size-space-3) var(--size-space-3); }
/* Two lines are reserved; longer text grows the strip and then scrolls. */
.panel-help { grid-area: help; display: flex; align-items: flex-start; gap: var(--size-space-2); min-height: calc(var(--size-text-s) * 3 + var(--size-space-2) * 2 + var(--size-hairline)); overflow-y: auto; margin: 0; padding: var(--size-space-2) var(--size-space-3); border-top: var(--size-hairline) solid var(--color-line); background: var(--color-ground); color: var(--color-muted); font-size: var(--size-text-s); line-height: 1.5; }
.panel-help b { color: var(--color-text); }
.panel-help b.all-seats { color: var(--color-all-seats); }
.panel-help span { min-width: 0; overflow-wrap: anywhere; }
.panel-help .panel-icon { flex: none; width: var(--size-icon-small); height: var(--size-icon-small); }
.panel-help:focus-visible { outline: var(--size-focus) solid var(--color-accent); outline-offset: calc(-1 * var(--size-focus)); }
.measuring .panel-help { display: flex !important; }
.panel-resume { grid-area: resume; align-self: end; margin: var(--size-space-2); background: var(--color-accent); color: var(--color-on-accent); }
.panel-resume:focus-visible { outline-color: var(--color-on-accent); outline-offset: calc(-1 * var(--size-space-1)); }
.panel-resume .panel-icon { display: none; }
.wide .panel-resume { position: relative; }
.panel-close { grid-area: close; align-self: center; margin: var(--size-space-1); }
/* Too little room for names beside large text: an icon rail. */
@container (max-width: 24rem) {
  .wide .panel-grid { grid-template-columns: var(--size-rail-narrow) minmax(0, 1fr); }
  .wide .panel-tabs button { justify-content: center; }
  .wide .panel-resume { margin-inline: var(--size-space-1); }
  .wide .panel-resume .panel-icon { display: block; }
  .wide .tab-name, .wide .resume-name { display: none; }
}
</style>
