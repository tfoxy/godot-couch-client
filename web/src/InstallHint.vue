<script setup lang="ts">
import { ref } from 'vue'
import { numberText, t } from './i18n'
import PanelIcon from './PanelIcon.vue'
import type { IconName } from './icons'
import { whileShown } from './while-shown'

defineProps<{ hosted: boolean }>()
const opener = ref<HTMLButtonElement | null>(null)
const dialog = ref<HTMLDialogElement | null>(null)
const closeButton = ref<HTMLButtonElement | null>(null)

const terms: Record<string, { text: string; icon?: IconName }> = {
  '{share}': { text: t('install.share'), icon: 'share' },
  '{add_to_home}': { text: t('install.add_to_home'), icon: 'add-to-home' },
  '{web_app}': { text: t('install.web_app') },
  '{add}': { text: t('install.add') },
}
const steps = [
  t('install.step_share'), t('install.step_add'), t('install.step_web_app'), t('install.step_open'),
].map(step => step.split(/(\{[^{}]+\})/))

function show() {
  opener.value!.focus({ preventScroll: true })
  dialog.value!.showModal()
  closeButton.value!.focus({ preventScroll: true })
  dialog.value!.scrollTop = 0
}

function close() { dialog.value?.close() }

function restoreFocus() {
  if (!dialog.value?.open && opener.value?.isConnected && opener.value.getClientRects().length)
    opener.value.focus({ preventScroll: true })
}

// Settings may be kept alive while closed.
whileShown(() => {}, close)

function key(event: KeyboardEvent) {
  event.stopPropagation()
  if (event.key === 'Escape') {
    event.preventDefault()
    close()
  } else if (event.key === 'Tab') {
    event.preventDefault()
    closeButton.value!.focus()
  }
}
</script>

<template>
  <div class="install-hint">
    <div class="install-summary">
      <PanelIcon name="add-to-home" />
      <div>
        <strong>{{ t('install.title') }}</strong>
        <p>{{ t('install.text') }}</p>
      </div>
    </div>
    <button ref="opener" type="button" class="install-show" @click="show">{{ t('install.show') }}</button>
  </div>
  <dialog ref="dialog" class="install-dialog" aria-labelledby="install-title"
    @keydown="key" @cancel.prevent="close" @close="restoreFocus">
    <h2 id="install-title">{{ t('install.title') }}</h2>
    <ol>
      <li v-for="(step, index) in steps" :key="index">
        <span class="step-number" aria-hidden="true">{{ numberText(index + 1) }}</span>
        <div class="step-text">
          <template v-for="(part, at) in step" :key="at">
            <strong v-if="terms[part]"><PanelIcon v-if="terms[part].icon" :name="terms[part].icon!" />{{ terms[part].text }}</strong>
            <template v-else>{{ part }}</template>
          </template>
          <p v-if="index === 0">{{ t('install.no_share') }}</p>
        </div>
      </li>
    </ol>
    <p class="install-note">{{ hosted ? t('install.note_host') : t('install.note_site') }}</p>
    <button ref="closeButton" type="button" class="install-close" @click="close">{{ t('common.close') }}</button>
  </dialog>
</template>

<style scoped>
.install-hint { display: flex; flex-wrap: wrap; align-items: center; gap: var(--size-space-3); margin: var(--size-space-3); padding: var(--size-space-3); border: var(--size-hairline) solid var(--color-accent); border-radius: var(--size-radius-m); background: var(--color-selected); overflow-wrap: anywhere; }
.install-summary { display: flex; flex: 1 1 calc(var(--size-text-l) * 14); min-width: 0; align-items: center; gap: var(--size-space-3); font-size: var(--size-text-m); }
.install-summary > div { min-width: 0; }
.install-summary > .panel-icon { width: var(--size-space-6); height: var(--size-space-6); color: var(--color-accent); }
.install-summary p { margin: var(--size-space-1) 0 0; color: var(--color-muted); font-size: var(--size-text-s); line-height: 1.7; }
button { min-height: var(--size-touch); min-width: var(--size-touch); padding: var(--size-space-2) var(--size-space-3); border: 0; border-radius: var(--size-radius-s); background: var(--color-accent); color: var(--color-on-accent); font-size: var(--size-text-m); overflow-wrap: anywhere; }
button:focus-visible, body.pad-focus button:focus { outline: var(--size-focus) solid var(--color-on-accent); outline-offset: calc(-1 * var(--size-space-1)); }
.install-show { flex: 1 1 auto; max-width: 100%; }
.install-dialog { width: min(calc(var(--size-dialog) * 4 / 3), var(--dialog-room-width, 100%) - var(--size-space-4) * 2); max-height: calc(var(--dialog-room-height, 100%) - var(--size-space-6)); overflow-y: auto; padding: var(--size-space-4); border: var(--size-hairline) solid var(--color-edge); border-radius: var(--size-radius-m); background: var(--color-raised); color: var(--color-text); font-size: var(--size-text-m); overflow-wrap: anywhere; }
.install-dialog::backdrop { background: var(--color-dim); }
h2 { margin: 0 0 var(--size-space-3); font-size: var(--size-text-l); }
ol { display: flex; flex-direction: column; gap: var(--size-space-3); margin: 0; padding: 0; list-style: none; }
li { display: flex; align-items: flex-start; gap: var(--size-space-3); line-height: 1.45; }
.step-number { display: grid; place-items: center; flex: none; width: var(--size-space-6); height: var(--size-space-6); border-radius: 50%; background: var(--color-accent); color: var(--color-on-accent); font-size: var(--size-text-s); font-weight: bold; }
.step-text { min-width: 0; }
.step-text .panel-icon { display: inline-block; vertical-align: text-bottom; width: var(--size-icon-small); height: var(--size-icon-small); margin-inline-end: var(--size-space-1); color: var(--color-accent); }
.step-text p, .install-note { color: var(--color-muted); font-size: var(--size-text-s); line-height: 1.5; }
.step-text p { margin: 0; }
.install-note { margin: var(--size-space-3) 0; padding-top: var(--size-space-3); border-top: var(--size-hairline) solid var(--color-line); }
/* The sticky button keeps the first step in view when WebKit focuses Close.
   Its shadow covers the strip below and beside it while the text scrolls. */
.install-close { position: sticky; bottom: 0; width: 100%; box-shadow: 0 var(--size-space-2) 0 var(--size-space-4) var(--color-raised); }
</style>
