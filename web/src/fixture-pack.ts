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

// A long profile for the session-backed fixture: one group holds twelve
// settings, there are 22 in all, and a session offers as many seats as it may.
const flag = (key: string, label: string, group: string, more: object = {}) =>
  ({ key, label, type: 'bool', default: false, group, applies: 'live', help: `${label} for this game.`, ...more })
const level = (key: string, label: string, group: string, more: object = {}) =>
  ({ key, label, type: 'range', default: 50, min: 0, max: 100, step: 5, group, applies: 'live', ...more })
const choice = (key: string, label: string, group: string, labels: string[], more: object = {}) => ({
  key, label, type: 'enum', default: 'o0', group, applies: 'live',
  options: labels.map((text, index) => ({ value: `o${index}`, label: text })), ...more,
})

export const fixtureProfile = {
  schema: 1,
  gestures: { peek: false, drag: false, scroll: false },
  settings: [
    level('frame_rate', 'Refresh rate', 'performance', { default: 30, min: 15, max: 60, step: 15 }),
    choice('effects', 'Effects quality', 'performance', ['Low', 'Balanced', 'High']),
    flag('freeze', 'Freeze background on host', 'performance', { scope: 'host', applies: 'reconnect' }),
    flag('particles', 'Particles', 'performance'),
    flag('shadows', 'Shadows', 'performance'),
    flag('reflections', 'Reflections', 'performance'),
    level('detail', 'Detail distance', 'performance'),
    choice('textures', 'Texture size', 'performance', ['Small', 'Medium', 'Large', 'Original']),
    choice('pacing', 'Frame pacing', 'performance', ['Low delay', 'Balanced'], { applies: 'reconnect' }),
    flag('battery', 'Battery saver', 'performance'),
    flag('host_effects', 'Host effects', 'performance', { scope: 'host' }),
    level('host_rate', 'Host frame limit', 'performance', { default: 60, min: 30, max: 120, step: 10, scope: 'host' }),
    choice('text_size', 'Card text size', 'display', ['Normal', 'Large']),
    flag('contrast', 'High contrast', 'display'),
    flag('motion', 'Reduce motion', 'display'),
    flag('vibration', 'Vibration', 'controls'),
    flag('left_handed', 'Left-handed layout', 'controls'),
    level('hold_delay', 'Hold delay', 'controls'),
    level('volume', 'Volume', 'sound', { default: 80 }),
    flag('voices', 'Voices', 'sound'),
    flag('cache', 'Cache assets', 'advanced', { applies: 'session' }),
    flag('diagnostics', 'Diagnostics', 'advanced'),
  ],
  presets: [
    { id: 'smooth', label: 'Smooth', hint: 'Steady frames', values: { frame_rate: 30, effects: 'o0' } },
    { id: 'balanced', label: 'Balanced', hint: 'Everyday play', values: { frame_rate: 30, effects: 'o1' } },
    { id: 'quality', label: 'Quality', hint: 'Maximum detail', values: { frame_rate: 60, effects: 'o2' } },
  ],
  actions: [
    { id: 'end_turn', kind: 'confirm', label: 'End turn' },
    { id: 'ping', kind: 'trigger', label: 'Ping' },
    { id: 'map', kind: 'trigger', label: 'Open map' },
    { id: 'deck', kind: 'trigger', label: 'View deck' },
  ],
  seats: Array.from({ length: 32 }, (_, index) => ({ id: `s${index + 1}`, label: `Seat ${index + 1}` })),
}

// The long profile in other languages, by key. A key without an entry keeps its
// English label. One preset name has 24 letters and one stepper value is long.
const translations: Record<string, { labels: Record<string, string>; options: Record<string, string[]>; seat: string }> = {
  es: {
    seat: 'Asiento del jugador número',
    labels: {
      frame_rate: 'Frecuencia de actualización', effects: 'Calidad de los efectos visuales',
      freeze: 'Congelar el fondo en el anfitrión', particles: 'Partículas', shadows: 'Sombras dinámicas',
      reflections: 'Reflejos', detail: 'Distancia de detalle', textures: 'Tamaño de las texturas',
      pacing: 'Cadencia de fotogramas', battery: 'Ahorro de batería', host_effects: 'Efectos del anfitrión',
      host_rate: 'Límite de fotogramas del anfitrión', text_size: 'Tamaño del texto de las cartas',
      contrast: 'Contraste alto', motion: 'Reducir el movimiento', vibration: 'Vibración',
      left_handed: 'Disposición para personas zurdas', hold_delay: 'Retardo al mantener pulsado',
      volume: 'Volumen', voices: 'Voces', cache: 'Guardar recursos descargados', diagnostics: 'Diagnósticos',
      smooth: 'Fluidez', balanced: 'Equilibrado', quality: 'Máxima calidad de imagen',
      end_turn: 'Terminar el turno', ping: 'Avisar a los demás', map: 'Abrir el mapa', deck: 'Ver la baraja',
    },
    options: {
      effects: ['Baja', 'Equilibrada', 'Alta'],
      textures: ['Pequeñas', 'Medianas', 'Grandes', 'Originales sin comprimir, máxima nitidez'],
      pacing: ['Poca demora', 'Equilibrada'], text_size: ['Normal', 'Grande'],
    },
  },
  zh: {
    seat: '玩家座位',
    labels: {
      frame_rate: '画面刷新率', effects: '视觉特效质量', freeze: '在主机上冻结静止的背景画面', particles: '粒子效果',
      shadows: '动态阴影', reflections: '反射效果', detail: '细节显示距离', textures: '纹理尺寸',
      pacing: '帧节奏', battery: '省电模式', host_effects: '主机端特效', host_rate: '主机端帧数上限',
      text_size: '卡牌文字大小', contrast: '高对比度', motion: '减少动态效果', vibration: '振动反馈',
      left_handed: '左手操作布局', hold_delay: '长按判定延迟', volume: '音量', voices: '语音',
      cache: '缓存游戏资源', diagnostics: '诊断信息', smooth: '流畅优先', balanced: '均衡', quality: '画质优先并启用全部细节效果',
      end_turn: '结束回合', ping: '提醒其他玩家', map: '打开地图', deck: '查看牌组',
    },
    options: {
      effects: ['低', '均衡', '高'], textures: ['小', '中', '大', '原始尺寸不压缩以获得最清晰的画面效果'],
      pacing: ['低延迟', '均衡'], text_size: ['普通', '大号'],
    },
  },
}

// A short list: one page on a large screen, and a lone preset whose 24-letter
// name has nowhere to break.
const shortProfile = {
  schema: 1,
  gestures: { peek: false, drag: false, scroll: false },
  settings: [
    level('frame_rate', 'Refresh rate', 'performance', { default: 30, min: 15, max: 60, step: 15 }),
    choice('effects', 'Effects quality', 'performance', ['Low', 'Balanced', 'High']),
    flag('particles', 'Particles', 'performance'),
    flag('shadows', 'Shadows', 'performance'),
    flag('contrast', 'High contrast', 'display'),
  ],
  presets: [{
    id: 'solo', label: 'Ultraperformancesettings', hint: 'Steady frames on older phones',
    values: { frame_rate: 30, effects: 'o0' },
  }],
  actions: [],
  seats: [],
}

// The same list, opening on a row whose help is much longer than two lines.
const longHelpProfile = {
  ...shortProfile,
  settings: shortProfile.settings.map((setting, index) => index ? setting : {
    ...setting,
    help: 'Smoother motion uses more power. Lower it on an older phone, or when the game is busy and the ' +
      'picture starts to stutter, and raise it again once there is room to draw every frame without loss.',
  }),
  presets: [],
}

// Two rows with labels of one length: segments of wide letters, which fit the
// row but not beside the label, and segments of short words.
const wideProfile = {
  ...shortProfile,
  settings: [
    choice('wide', 'Wide glyph options', 'performance', ['WWWWWWWW', 'MMMMMMMM', 'WWWWWWW']),
    choice('narrow', 'Narrow glyph words', 'performance', ['Low', 'Mid', 'High']),
  ],
  presets: [],
}

// A help as long as one may be, with nowhere to break.
const unbrokenHelpProfile = {
  ...shortProfile,
  settings: shortProfile.settings.map((setting, index) => index ? setting : { ...setting, help: 'n'.repeat(200) }),
  presets: [],
}

// Every kind of control that can ask about all seats: a switch, a slider,
// segments, a stepper and the presets.
const hostProfile = (presets: number) => ({
  ...shortProfile,
  settings: [
    flag('host_flag', 'Host effects', 'performance', { scope: 'host' }),
    level('host_rate', 'Host frame limit', 'performance', { default: 60, min: 30, max: 120, step: 10, scope: 'host' }),
    choice('host_mode', 'Host mode', 'performance', ['Low', 'High'], { scope: 'host' }),
    choice('host_size', 'Host size', 'performance', ['One', 'Two', 'Three', 'Four'], { scope: 'host' }),
  ],
  presets: ['Eco', 'Fast', 'Fine', 'Full'].slice(0, presets).map((label, index) =>
    ({ id: `p${index}`, label, values: { host_rate: 70 + index * 10 } })),
})

// A range whose number is far longer than a slider's row has room for.
const tinyProfile = {
  ...shortProfile,
  settings: [level('tiny', 'Tiny', 'performance', { default: 0, min: 0, max: 1e-9, step: 1e-11 })],
  presets: [],
}

/** The profile the session fixture runs, chosen by `?profile=short|help|wide|word|tiny|host|host-steps` and `?labels=es|zh`. */
export function sessionFixtureProfile(query: URLSearchParams) {
  if (query.get('profile') === 'short') return shortProfile
  if (query.get('profile') === 'help') return longHelpProfile
  if (query.get('profile') === 'wide') return wideProfile
  if (query.get('profile') === 'word') return unbrokenHelpProfile
  if (query.get('profile') === 'tiny') return tinyProfile
  if (query.get('profile') === 'host') return hostProfile(2)
  if (query.get('profile') === 'host-steps') return hostProfile(4)
  const words = translations[query.get('labels') ?? '']
  if (!words) return fixtureProfile
  const named = <T extends { id: string; label: string }>(item: T) => ({ ...item, label: words.labels[item.id] ?? item.label })
  return {
    ...fixtureProfile,
    settings: fixtureProfile.settings.map(setting => ({
      ...setting,
      label: words.labels[setting.key] ?? setting.label,
      ...'options' in setting ? {
        options: setting.options.map((option, index) => ({ ...option, label: words.options[setting.key]?.[index] ?? option.label })),
      } : {},
    })),
    presets: fixtureProfile.presets.map(named),
    actions: fixtureProfile.actions.map(named),
    seats: fixtureProfile.seats.map((seat, index) => ({ ...seat, label: `${words.seat} ${index + 1}` })),
  }
}
