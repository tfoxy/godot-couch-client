import { onBeforeUnmount, ref, watch, type Ref } from 'vue'

export const KEEP_MS = 120_000

/** False once something has been closed for a while, which is when it is freed. */
export function keptWhileClosed(open: Ref<boolean>): Ref<boolean> {
  const kept = ref(true)
  let expiry: number | undefined
  watch(open, on => {
    window.clearTimeout(expiry)
    if (on) kept.value = true
    else expiry = window.setTimeout(() => { kept.value = false }, KEEP_MS)
  }, { flush: 'sync' })
  onBeforeUnmount(() => window.clearTimeout(expiry))
  return kept
}
