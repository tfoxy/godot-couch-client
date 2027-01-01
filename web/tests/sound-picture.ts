// A still picture in place of the renderer. The page opens its normal relay
// and the test host decides when the picture is ready.
import type { RenderStreamClientOptions } from '@scenewire/render-stream-client'

export class MovementReceiver {}

// It loads no resource files to keep.
export class ResourceMemory {
  clear() {}
}

export function createRenderStreamClient({ transport, endpoint, onPresentation }: RenderStreamClientOptions) {
  if ('audio' in endpoint) throw new Error('Sound credential reached the picture')
  const relay = transport!(endpoint, 'picture', {
    open() { relay.send('picture') },
    message() { onPresentation?.(endpoint.presentation!, 'view') },
    close() {},
  })
  return {
    connect() {},
    stats: () => ({ deferredPayloads: 0 }),
    dispose() { relay.close(1000, 'Closed') },
    cssToPresentation: () => ({ x: 100, y: 100 }),
  }
}
