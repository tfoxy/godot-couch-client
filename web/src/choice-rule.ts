/** Segments hold two or three short labels, as in the native client; any longer list steps. */
export function segmented(labels: readonly string[]): boolean {
  return labels.length >= 2 && labels.length <= 3 && labels.every(label => [...label].length <= 12)
}
