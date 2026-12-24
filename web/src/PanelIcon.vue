<script setup lang="ts">
import { icons, type IconName } from './icons'

defineProps<{ name: IconName }>()
</script>

<template>
  <svg class="panel-icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path :d="icons[name]" /></svg>
</template>

<style scoped>
.panel-icon { flex: none; width: var(--size-icon); height: var(--size-icon); fill: none; stroke: currentColor; stroke-width: var(--size-icon-stroke); stroke-linecap: round; stroke-linejoin: round; }
</style>
