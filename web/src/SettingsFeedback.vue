<script setup lang="ts">
defineProps<{ confirming: boolean; affected: string[]; error: string }>()
const emit = defineEmits<{ cancel: []; confirm: [] }>()
</script>

<template>
  <section v-if="confirming" class="host-confirmation" role="alertdialog" aria-label="Confirm host settings">
    <p><strong>{{ affected.join(', ') }}</strong> affects everyone connected to this host.</p>
    <div class="confirm-actions">
      <button type="button" @click="emit('cancel')">Cancel</button>
      <button class="confirm-primary" type="button" @click="emit('confirm')">Apply to everyone</button>
    </div>
  </section>
  <p v-if="error" class="settings-error" role="alert">{{ error }}</p>
</template>

<style scoped>
.host-confirmation { padding: 10px 18px; background: #3d3325; border-bottom: 1px solid #756348; color: #ffe3af; }
.host-confirmation p { font-size: 13px; margin: 0 0 8px; line-height: 1.4; }
.confirm-actions { display: flex; gap: 8px; }
.confirm-actions button { min-height: 44px; padding: 8px 12px; background: transparent; border: 1px solid #a58d69; border-radius: 7px; }
.confirm-actions .confirm-primary { color: #1e281f; background: #e9c98b; font-weight: 650; }
.settings-error { color: #ffb7ab; padding: 0 18px; font-size: 13px; }
</style>
