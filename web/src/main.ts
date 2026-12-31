import { mountAddress } from './address'
import { createJoin } from './join'
import './style.css'
import './address/style.css'

const form = document.querySelector<HTMLFormElement>('#hosts')!
mountAddress(form, page => createJoin(form, page))
