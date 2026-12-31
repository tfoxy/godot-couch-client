<script setup lang="ts">
import { t } from './i18n'
import type { SessionProfile } from './session-profile'

const props = defineProps<{ profile: SessionProfile }>()
const { choices, pending, status, definition } = props.profile
</script>

<template>
  <section class="session-controls" :aria-label="t('session.controls')">
    <div v-if="definition.actions.length">
      <h3>{{ t('session.game_controls') }}</h3>
      <div class="choices">
        <button v-for="item in definition.actions" :key="item.id" :data-action-id="item.id"
          :disabled="pending || !choices?.actions.includes(item.id)"
          @click="profile.select('action', item.id)">{{ item.label }}</button>
      </div>
    </div>
    <div v-if="definition.seats.length">
      <h3>{{ t('session.change_seat') }}</h3>
      <div v-if="choices?.seats.length" class="choices">
        <button v-for="item in definition.seats.filter(s => choices?.seats.includes(s.id))"
          :key="item.id" :data-seat-id="item.id" :disabled="pending"
          @click="profile.select('seat', item.id)">{{ item.label }}</button>
      </div>
      <p v-else>{{ t('session.no_seats') }}</p>
    </div>
    <p class="control-status" role="status">{{ status }}</p>
  </section>
</template>

<style scoped>
.choices { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(var(--size-game-button), 100%), 1fr)); gap: var(--size-space-2); }
button { min-height: var(--size-touch); padding: var(--size-space-1) var(--size-space-3); border: var(--size-hairline) solid var(--color-edge); border-radius: var(--size-radius-s); background: var(--color-raised); font-size: var(--size-text-m); overflow-wrap: anywhere; }
button:focus-visible { outline: var(--size-focus) solid var(--color-accent); outline-offset: calc(-1 * var(--size-focus)); }
button:disabled { border-color: var(--color-line); color: var(--color-muted); cursor: default; }
p { margin: 0; color: var(--color-muted); font-size: var(--size-text-m); }
.control-status:not(:empty) { margin-top: var(--size-space-2); }
</style>
