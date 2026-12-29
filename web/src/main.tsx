import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { App } from './App'
import { connectMediaSession, connectTitle } from './player/mediaSession'
import { player } from './player/player'
import { connectShortcuts } from './player/shortcuts'
import { wakeLibrary } from './state/library'
import { wakeNetease } from './state/netease'
import { checkSession } from './state/session'
import './styles/base.css'
import './styles/layout.css'
import './styles/components.css'
import './styles/pages.css'
import './styles/player.css'

void checkSession()
connectMediaSession()
connectTitle()
connectShortcuts()

window.addEventListener('pagehide', () => player.suspend())
const wake = () => { wakeLibrary(); wakeNetease() }
document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') wake() })
// A page left open overnight still gets the new day's picks.
setInterval(wake, 10 * 60_000)

createRoot(document.getElementById('root')!).render(<StrictMode><App /></StrictMode>)

// Only there over HTTPS and on localhost; without it the app needs the network to open.
if (import.meta.env.PROD && 'serviceWorker' in navigator) void navigator.serviceWorker.register('/sw.js').catch(() => {})
