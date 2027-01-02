<script setup lang="ts">
import { onBeforeUnmount, ref } from 'vue'
import type { CoreAdapter } from './core-api'

const props = defineProps<{ api: CoreAdapter }>()
const effects = ref(props.api.settings.effects_quality)
const touchFeedback = ref(props.api.settings.touch_feedback)
const selected = ref(2)
const tiles = ['01', '02', '03', '04', '05']

function refreshSettings() {
  effects.value = props.api.settings.effects_quality
  touchFeedback.value = props.api.settings.touch_feedback
}
props.api.addEventListener('settings_changed', refreshSettings)
onBeforeUnmount(() => props.api.removeEventListener('settings_changed', refreshSettings))
</script>

<template>
  <div class="fixture-scene" :class="`effects-${effects}`" aria-label="Fixture game">
    <div class="fixture-title">Fixture game</div>
    <div class="fixture-board" aria-hidden="true">
      <div class="orbit orbit-outer"></div>
      <div class="orbit orbit-inner"></div>
      <div class="fixture-core"><span></span></div>
      <div class="fixture-node node-left"></div>
      <div class="fixture-node node-right"></div>
    </div>
    <div class="fixture-hand" aria-label="Game controls">
      <button v-for="(tile, index) in tiles" :key="tile" type="button"
        :class="{ selected: touchFeedback && selected === index }" :aria-label="`Select tile ${tile}`"
        @click="selected = index">
        <span class="tile-symbol" aria-hidden="true"></span>
        <span>{{ tile }}</span>
      </button>
    </div>
  </div>
</template>

<style scoped>
/* A stand-in for a game's picture, in the shared colours so that the panel is seen over one. */
.fixture-scene { position: absolute; inset: 0; overflow: hidden; background: radial-gradient(ellipse at 38% 44%, var(--color-selected), var(--color-ground) 70%); color: var(--color-text); }
.fixture-title { position: absolute; top: var(--size-space-6); left: var(--size-space-6); font-size: var(--size-text-l); font-weight: 650; }
.fixture-board { position: absolute; height: 60%; aspect-ratio: 1; top: 42%; left: 38%; transform: translate(-50%, -50%); display: grid; place-items: center; }
.orbit { position: absolute; border: var(--size-hairline) solid var(--color-edge); border-radius: 50%; }
.orbit-outer { width: 90%; height: 90%; border-style: dashed; }
.orbit-inner { width: 68%; height: 68%; box-shadow: 0 0 var(--size-space-6) var(--color-selected); }
.fixture-core { width: 36%; aspect-ratio: 1; border: var(--size-hairline) solid var(--color-accent); transform: rotate(45deg); display: grid; place-items: center; background: var(--color-selected); }
.fixture-core span { width: 58%; height: 58%; border: var(--size-focus) solid var(--color-accent); }
.fixture-node { position: absolute; width: 12%; aspect-ratio: 1; border: var(--size-hairline) solid var(--color-edge); border-radius: 30%; background: var(--color-raised); transform: rotate(45deg); }
.node-left { left: 5%; top: 44%; }
.node-right { right: 5%; top: 44%; }
.effects-low .orbit-inner { box-shadow: none; }
.effects-high .orbit-inner, .effects-high .fixture-core { box-shadow: 0 0 var(--size-space-6) var(--color-accent); }
.fixture-hand { position: absolute; bottom: 5%; left: 38%; transform: translateX(-50%); display: flex; gap: var(--size-space-2); }
.fixture-hand button { display: grid; justify-items: center; align-content: center; gap: var(--size-space-3); width: var(--size-touch); height: calc(var(--size-touch) * 2); background: var(--color-raised); color: var(--color-text); border: var(--size-hairline) solid var(--color-edge); border-radius: var(--size-radius-s); font-size: var(--size-text-s); font-weight: bold; }
.fixture-hand button.selected { background: var(--color-selected); border-color: var(--color-accent); transform: translateY(calc(-1 * var(--size-space-2))); }
.tile-symbol { width: var(--size-space-6); aspect-ratio: 1; border: var(--size-hairline) solid currentColor; transform: rotate(45deg); }
@container picture (orientation: portrait) {
  .fixture-board { top: 23%; left: 50%; height: auto; width: 72%; }
  .fixture-hand { left: 50%; }
}
</style>
