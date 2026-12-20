import { createApp } from 'vue'
import App from './App.vue'
import { FakeCoreAdapter } from './fake-core'
import { parseMetricsScenario } from './fake-metrics'
import { fixturePack } from './fixture-pack'
import './style.css'

const scenario = parseMetricsScenario(new URLSearchParams(location.search).get('metrics'))
createApp(App, { pack: fixturePack, api: new FakeCoreAdapter(fixturePack.manifest, {}, undefined, scenario) }).mount('#app')
