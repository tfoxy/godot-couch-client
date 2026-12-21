<script setup lang="ts">
import type { SessionProfile } from './session-profile'
import type { CoreAdapter } from './core-api'
import SettingRow from './SettingRow.vue'

const props = defineProps<{ profile: SessionProfile; api: CoreAdapter }>()
const { choices, pending, status, definition, awake } = props.profile
</script>

<template>
  <section class="session-controls" aria-label="Session controls">
    <div v-if="definition.actions.length">
      <h3>Game controls</h3>
      <div class="choices">
        <button v-for="item in definition.actions" :key="item.id" :data-action-id="item.id"
          :disabled="pending || !choices?.actions.includes(item.id)"
          @click="profile.select('action', item.id)">{{ item.label }}</button>
      </div>
    </div>
    <div v-if="definition.seats.length">
      <h3>Change seat</h3>
      <div v-if="choices?.seats.length" class="choices">
        <button v-for="item in definition.seats.filter(s => choices?.seats.includes(s.id))"
          :key="item.id" :data-seat-id="item.id" :disabled="pending"
          @click="profile.select('seat', item.id)">{{ item.label }}</button>
      </div>
      <p v-else>No other seats available.</p>
    </div>
    <p class="control-status" role="status">{{ status }}</p>
    <SettingRow :setting="{ key: 'shell:awake', type: 'bool', label: 'Keep screen on', default: false, applies: 'live' }"
      :value="awake" @change="awake = $event === true; api.set_keep_screen_on(awake)" />
  </section>
</template>

<style scoped>
.session-controls { margin-block: 12px; }
h3 { margin: 14px 0 8px; font-size: 12px; text-transform: uppercase; letter-spacing: .075em; color: var(--muted); }
.choices { display: grid; grid-template-columns: repeat(auto-fit, minmax(7rem, 1fr)); gap: 8px; }
button { min-height: 44px; border: 1px solid var(--line); background: var(--raised); border-radius: 8px; overflow-wrap: anywhere; }
button:disabled { opacity: .65; cursor: default; }
p { color: var(--muted); font-size: 14px; margin: 0; }
.control-status:not(:empty) { margin-top: 8px; }
</style>
