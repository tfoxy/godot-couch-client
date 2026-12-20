import { createApp } from 'vue'
import FixtureView from './FixtureView.vue'
import type { WebPack } from './core-api'

export const fixturePack: WebPack = {
  manifest: {
    format: 3,
    game: 'Fixture game',
    packId: 'fixture',
    packVersion: '1',
    coreApi: { min: 2, max: 2 },
    settings: [
      {
        key: 'refresh_rate', type: 'range', label: 'Refresh rate', default: 30,
        min: 15, max: 60, step: 15, group: 'performance', impact: ['fps', 'battery'],
        applies: 'live', help: 'Smoother motion uses more power.',
      },
      {
        key: 'effects_quality', type: 'enum', label: 'Effects quality', default: 'balanced',
        options: [
          { value: 'low', label: 'Low' }, { value: 'balanced', label: 'Balanced' }, { value: 'high', label: 'High' },
        ], group: 'performance', impact: ['fps', 'sharpness'], applies: 'live',
        help: 'Reduce detail on slower devices.',
      },
      {
        key: 'freeze_background', type: 'bool', label: 'Freeze background on host', default: false,
        group: 'performance', impact: ['delay'], scope: 'host', applies: 'reconnect',
        help: 'Reduce host work between frames.',
      },
      {
        key: 'native_renderer', type: 'bool', label: 'Native renderer', default: true,
        group: 'performance', platforms: ['native'], impact: ['fps'],
      },
      {
        key: 'custom_scale', type: 'bool', label: 'Custom render scale', default: false,
        group: 'display', applies: 'live', help: 'Choose the resolution used for the game.',
      },
      {
        key: 'render_scale', type: 'range', label: 'Render scale', default: 1,
        min: 0.5, max: 1, step: 0.1, group: 'display', impact: ['sharpness', 'fps'], applies: 'live',
        visibleWhen: { key: 'custom_scale', equals: true }, help: 'Lower values can improve frame rate.',
      },
      {
        key: 'touch_feedback', type: 'bool', label: 'Touch feedback', default: true,
        group: 'controls', applies: 'live', help: 'Show a visual response when you touch the game.',
      },
      {
        key: 'volume', type: 'range', label: 'Volume', default: 80,
        min: 0, max: 100, step: 10, group: 'sound', applies: 'live', help: 'Adjust the game audio level.',
      },
      {
        key: 'frame_pacing', type: 'enum', label: 'Frame pacing', default: 'balanced',
        options: [{ value: 'low_delay', label: 'Low delay' }, { value: 'balanced', label: 'Balanced' }],
        group: 'advanced', impact: ['delay'], applies: 'reconnect', help: 'Choose how frames are queued for display.',
      },
      {
        key: 'cache_assets', type: 'bool', label: 'Cache assets', default: true,
        group: 'advanced', applies: 'session', help: 'Reuse game assets during the next session.',
      },
    ],
    presets: [
      { id: 'smooth', label: 'Smooth', hint: 'Steady frames', values: { refresh_rate: 30, effects_quality: 'low' } },
      { id: 'balanced', label: 'Balanced', hint: 'Everyday play', values: { refresh_rate: 30, effects_quality: 'balanced' } },
      { id: 'quality', label: 'Quality', hint: 'Maximum detail', values: { refresh_rate: 60, effects_quality: 'high' } },
      { id: 'native_only', label: 'Native only', values: { native_renderer: false } },
    ],
  },
  mount(el, api) {
    api.set_health_hints({ fps: ['smooth'], game: ['smooth'] })
    const app = createApp(FixtureView, { api })
    app.mount(el)
    return () => app.unmount()
  },
}
