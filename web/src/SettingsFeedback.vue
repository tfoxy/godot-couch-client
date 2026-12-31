<script setup lang="ts">
import { t } from './i18n'
import ConfirmDialog from './ConfirmDialog.vue'
import type { SettingChange } from './setting-kinds'

defineProps<{
  confirming: boolean; changes: SettingChange[]; error: string; viewOnly?: boolean
  /** Where focus goes after the dialog when its control is gone. */
  fallback?: () => HTMLElement | null
}>()
const emit = defineEmits<{ cancel: []; confirm: [] }>()
</script>

<template>
  <ConfirmDialog v-if="confirming" :changes="changes" :fallback="fallback"
    @cancel="emit('cancel')" @confirm="emit('confirm')" />
  <p v-if="error" class="settings-banner settings-error" role="alert">{{ error }}</p>
  <p v-else-if="viewOnly" class="settings-banner view-only" role="status">{{ t('settings.view_only') }}</p>
</template>

<style scoped>
.settings-banner { margin: 0; padding: var(--size-space-2) var(--size-space-3); border-bottom: var(--size-hairline) solid var(--color-line); background: var(--color-danger-back); color: var(--color-danger); font-size: var(--size-text-s); }
</style>
