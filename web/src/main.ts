import { localizeDocument } from './i18n'
import { mountAddress } from './address'
import { createJoin } from './join'
import { startExtensions } from './extensions'
import './style.css'
import './address/style.css'

localizeDocument()

const form = document.querySelector<HTMLFormElement>('#hosts')!
mountAddress(form, page => createJoin(form, page))
startExtensions(form)
