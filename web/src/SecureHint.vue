<script setup lang="ts">
import { ref, watch } from 'vue'
import { sentences, t } from './i18n'
import { resolveSecureHint, type SecureHint, type SecureWays } from './secure-hint'
import { whileShown } from './while-shown'

const props = defineProps<{ ways?: SecureWays }>()
const shown = ref(false)
const hint = ref<SecureHint>()
const address = ref<HTMLElement>()
whileShown(() => { shown.value = true }, () => { shown.value = false })
watch(() => shown.value ? props.ways : undefined, async (ways, _, onCleanup) => {
  let current = true
  onCleanup(() => { current = false })
  hint.value = undefined
  const next = await resolveSecureHint(ways)
  if (current) hint.value = next
})

function copy() {
  if (!address.value) return
  const range = document.createRange()
  range.selectNodeContents(address.value)
  const selection = window.getSelection()
  selection?.removeAllRanges()
  selection?.addRange(range)
  // On HTTP the asynchronous clipboard API may be absent. Keep the selection
  // so the browser's own copy action is still available if this attempt fails.
  try { document.execCommand('copy') } catch { /* The address stays selected. */ }
}
</script>

<template>
  <div v-if="hint" class="secure-hint">
    <template v-if="hint.kind === 'link'">
      <span>{{ t('hosts.https_benefits') }}</span>
      <a :href="hint.value" tabindex="0">{{ t('hosts.https_open') }}</a>
    </template>
    <template v-else-if="hint.kind === 'copy'">
      <span class="copy-instruction">{{ hint.faster ? t('hosts.https_faster_copy') : t('hosts.https_benefits_copy') }}</span>
      <div class="secure-address">
        <span ref="address" class="address-text">{{ hint.value }}</span>
        <button type="button" @click="copy">{{ t('hosts.https_copy') }}</button>
      </div>
    </template>
    <span v-else>{{ sentences([
      hint.faster ? t('hosts.https_faster') : t('hosts.https_benefits'),
      t('hosts.https_scan', { way: hint.value }),
      t('hosts.https_router'),
    ]) }}</span>
  </div>
</template>

<style scoped>
.secure-hint { color: var(--color-muted); font-size: var(--size-text-s); line-height: 1.4;
  display: flex; flex-wrap: wrap; align-items: baseline; gap: var(--size-space-1); overflow-wrap: anywhere; }
.secure-hint a { color: var(--color-accent); display: inline-flex; align-items: center; min-height: var(--size-touch); }
.copy-instruction { width: 100%; }
.secure-address { display: flex; align-items: center; gap: var(--size-space-2); width: 100%; }
.address-text { user-select: text; -webkit-user-select: text; min-width: 0; overflow-wrap: anywhere; color: var(--color-text); }
.secure-address button, #hosts .secure-address button { flex: none; min-height: var(--size-touch); padding: 0 var(--size-space-2);
  border: var(--size-hairline) solid var(--color-edge); border-radius: var(--size-radius-s);
  background: var(--color-raised); color: var(--color-text); font-size: var(--size-text-s); }
</style>
