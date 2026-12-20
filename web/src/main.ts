import { createApp } from 'vue'
import App from './App.vue'
import { loadCore } from '../core'
import wasmUrl from '../core/pkg/couch_client_core_wasm_bg.wasm?url'
import { WasmCoreAdapter } from './wasm-core'
import { parseMetricsScenario } from './fixture-metrics'
import { fixturePack } from './fixture-pack'
import './style.css'

const scenario = parseMetricsScenario(new URLSearchParams(location.search).get('metrics'))
const core = await loadCore(wasmUrl)
const api = new WasmCoreAdapter(core, fixturePack.manifest, {}, () => app.unmount(), scenario)
const app = createApp(App, { pack: fixturePack, api })
app.mount('#app')
