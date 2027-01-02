<script setup lang="ts">
import { t } from './i18n'
import { nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import type { Setting, SettingValue } from './core-api'
import { rangeText, type SettingChange } from './setting-kinds'

const props = defineProps<{ changes: SettingChange[]; fallback?: () => HTMLElement | null }>()
const emit = defineEmits<{ cancel: []; confirm: [] }>()
const dialog = ref<HTMLDialogElement | null>(null)
const cancel = ref<HTMLButtonElement | null>(null)
const opener = document.activeElement as HTMLElement | null

// A modal dialog is drawn over everything and makes the rest inert.
onMounted(() => {
  dialog.value!.showModal()
  cancel.value!.focus({ preventScroll: true })
})

// A renewed list is a new question.
watch(() => props.changes, () => cancel.value!.focus({ preventScroll: true }), { flush: 'post' })

onBeforeUnmount(() => {
  dialog.value?.close()
  // Once the panel has settled: the control may have been disabled or removed.
  void nextTick(() => {
    const usable = opener && opener !== document.body && opener.isConnected && !opener.matches(':disabled')
    const target = usable ? opener : props.fallback?.()
    if (target?.isConnected) target.focus({ preventScroll: true })
  })
})

function key(event: KeyboardEvent) {
  // The panel behind must not see Escape or close with the dialog.
  event.stopPropagation()
  if (event.key === 'Escape') {
    event.preventDefault()
    emit('cancel')
  } else if (event.key === 'Tab') {
    event.preventDefault()
    const buttons = [...dialog.value!.querySelectorAll('button')]
    const at = buttons.indexOf(document.activeElement as HTMLButtonElement)
    buttons[(at + (event.shiftKey ? buttons.length - 1 : 1)) % buttons.length]!.focus()
  }
}

function text(setting: Setting, value: SettingValue | undefined): string {
  if (setting.type === 'bool') return value ? t('common.on') : t('common.off')
  if (setting.type === 'range') return rangeText(setting, Number(value))
  return setting.options.find(option => option.value === value)?.label ?? String(value)
}
</script>

<template>
  <dialog ref="dialog" class="confirm-dialog" role="alertdialog" aria-labelledby="confirm-title"
    aria-describedby="confirm-changes" @keydown="key" @cancel.prevent="emit('cancel')" @close="emit('cancel')">
    <h2 id="confirm-title">{{ t('settings.confirm_all') }}</h2>
    <ul id="confirm-changes">
      <li v-for="change in changes" :key="change.setting.key">{{ t('settings.change_description', { name: change.setting.label, from: text(change.setting, change.from), to: text(change.setting, change.to) }) }}</li>
    </ul>
    <div class="confirm-actions">
      <button ref="cancel" type="button" @click="emit('cancel')">{{ t('common.cancel') }}</button>
      <button class="confirm-primary" type="button" @click="emit('confirm')">{{ t('common.change') }}</button>
    </div>
  </dialog>
</template>

<style scoped>
.confirm-dialog { width: min(var(--size-dialog), var(--dialog-room-width, 100%) - var(--size-space-6)); max-height: calc(var(--dialog-room-height, 100%) - var(--size-space-6)); overflow-y: auto; padding: var(--size-space-4); border: var(--size-hairline) solid var(--color-edge); border-radius: var(--size-radius-m); background: var(--color-raised); color: var(--color-text); font-size: var(--size-text-m); overflow-wrap: anywhere; }
.confirm-dialog::backdrop { background: var(--color-dim); }
h2 { margin: 0 0 var(--size-space-2); font-size: var(--size-text-l); }
ul { margin: 0 0 var(--size-space-4); padding: 0; list-style: none; }
.confirm-actions { display: flex; flex-wrap: wrap; gap: var(--size-space-2); }
button { flex: 1; min-width: var(--size-touch); min-height: var(--size-touch); padding: var(--size-space-2) var(--size-space-3); border: var(--size-hairline) solid var(--color-edge); border-radius: var(--size-radius-s); background: transparent; }
button:focus-visible { outline: var(--size-focus) solid var(--color-accent); outline-offset: calc(-1 * var(--size-focus)); }
.confirm-primary { border-color: var(--color-accent); background: var(--color-accent); color: var(--color-on-accent); }
.confirm-primary:focus-visible { outline-color: var(--color-on-accent); outline-offset: calc(-1 * var(--size-space-1)); }
</style>
