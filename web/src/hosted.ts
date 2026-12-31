import { language, localizeDocument } from './i18n'
import { createJoin } from './join'
import { preferences, validName } from './join/preferences'
import './style.css'

localizeDocument()

const name = new URLSearchParams(location.search).get('name')
if (name !== null && validName(name)) preferences.name = name.trim()

const picker = createJoin(document.querySelector<HTMLFormElement>('#hosts')!)
void picker.start(location.origin)
// pagehide releases the session, including when the browser keeps this document for Back.
window.addEventListener('pageshow', event => {
  if (event.persisted) void picker.start(location.origin)
})

if (location.protocol === 'https:' && 'serviceWorker' in navigator) {
  void navigator.serviceWorker.register(language === 'en' ? '/sw.js' : `/sw.js?lang=${language}`, { updateViaCache: 'none' }).catch(() => {
    // The offline message is optional. The live page works without storage.
  })
}
