<script setup lang="ts">
import { onBeforeUnmount, ref } from 'vue'
import type { CoreApi } from './core-api'

const props = defineProps<{ api: CoreApi }>()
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
.fixture-scene {
  position: absolute;
  inset: 0;
  overflow: hidden;
  background: radial-gradient(ellipse at 38% 44%, #385e62 0%, #203c49 35%, #13262e 68%, #0c171e 100%);
  color: #d5e6e6;
}
.fixture-title { position: absolute; top: 22px; left: 24px; font-size: 15px; font-weight: 650; letter-spacing: .06em; }
.fixture-board {
  position: absolute;
  width: min(60vw, 62vh);
  aspect-ratio: 1;
  top: 42%; left: 38%;
  transform: translate(-50%, -50%);
  display: grid;
  place-items: center;
}
.orbit { position: absolute; border: 1px solid #92cdcb66; border-radius: 50%; }
.orbit-outer { width: 90%; height: 90%; border-style: dashed; }
.orbit-inner { width: 68%; height: 68%; box-shadow: 0 0 48px #79b9af44, inset 0 0 48px #79b9af44; }
.fixture-core { width: 36%; aspect-ratio: 1; border: 1px solid #a1e1d2; transform: rotate(45deg); display: grid; place-items: center; background: #31595d; box-shadow: 0 0 40px #95d4cc55; }
.fixture-core span { width: 58%; height: 58%; border: 2px solid #b8e4d4; background: #97c9bb44; }
.fixture-node { position: absolute; width: 12%; aspect-ratio: 1; border: 1px solid #8ac8be; border-radius: 30%; background: #28494f; transform: rotate(45deg); }
.node-left { left: 5%; top: 44%; }
.node-right { right: 5%; top: 44%; }
.effects-low .orbit-inner, .effects-low .fixture-core { box-shadow: none; }
.effects-high .orbit-inner { box-shadow: 0 0 70px #8edddc88, inset 0 0 70px #8edddc88; }
.fixture-hand { position: absolute; bottom: max(18px, 5%); left: 38%; transform: translateX(-50%); display: flex; gap: 8px; }
.fixture-hand button { display: grid; justify-items: center; align-content: center; gap: 12px; width: clamp(44px, 8vw, 84px); height: clamp(64px, 13vh, 116px); background: #254650; color: #c5e2dd; border: 1px solid #608b88; border-radius: 9px; font-size: 12px; font-weight: bold; }
.fixture-hand button.selected { background: #456969; border-color: #bcf0d7; transform: translateY(-8px); }
.tile-symbol { width: 24px; aspect-ratio: 1; border: 1px solid currentColor; transform: rotate(45deg); }
@media (orientation: portrait) {
  .fixture-board { top: 23%; left: 50%; width: min(72vw, 43vh); }
  .fixture-hand { left: 50%; }
}
</style>
