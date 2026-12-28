import { closePlaying, navigate, openPlaying, route } from '../router'
import { panels } from '../state/ui'
import { player } from './player'

const SKIP = 10_000

/** Whether the focus got where it is by the keyboard. Space then presses what has it, as usual. */
let focusedByKey = false

function run(event: KeyboardEvent): boolean {
  const { key } = event
  const held = event.ctrlKey || event.metaKey
  if (event.altKey) return false
  if (held) {
    switch (key) {
      case 'ArrowRight': player.next(); return true
      case 'ArrowLeft': player.previous(); return true
      case 'ArrowUp': player.setVolume(player.volume + 0.05); return true
      case 'ArrowDown': player.setVolume(player.volume - 0.05); return true
      case 'k': openSearch(); return true
      default: return false
    }
  }
  switch (key.length === 1 ? key.toLowerCase() : key) {
    case ' ': player.toggle(); return true
    case 'ArrowRight': player.seek(player.position.get() + SKIP); return true
    case 'ArrowLeft': player.seek(player.position.get() - SKIP); return true
    case 'm': player.toggleMute(); return true
    case 's': player.toggleShuffle(); return true
    case 'r': player.cycleRepeat(); return true
    case 'l': toggleLyrics(); return true
    case 'q': panels.patch(route.get().playing ? { playing: 'queue' } : { queueOpen: !panels.get().queueOpen }); return true
    case '/': openSearch(); return true
    case 'Escape': if (!route.get().playing) return false; closePlaying(); return true
    default: return false
  }
}

function openSearch(): void {
  if (route.get().path === '/search' && !route.get().playing) document.querySelector<HTMLInputElement>('.search-box input')?.focus()
  else navigate('/search')
}

function toggleLyrics(): void {
  if (route.get().playing && panels.get().playing === 'lyrics') closePlaying()
  else {
    panels.patch({ playing: 'lyrics' })
    if (player.current) openPlaying()
  }
}

export function connectShortcuts(): () => void {
  const onKeyDown = (event: KeyboardEvent) => {
    if (event.key === 'Tab') focusedByKey = true
    const target = event.target as HTMLElement
    if (event.defaultPrevented || event.isComposing || target.closest('input:not([type=range]), textarea, select')) return
    if (event.key === ' ' && focusedByKey && target.closest('button, a, [role=menuitem]')) return
    if (run(event)) event.preventDefault()
  }
  const onPointerDown = () => { focusedByKey = false }
  window.addEventListener('keydown', onKeyDown)
  window.addEventListener('pointerdown', onPointerDown, true)
  return () => { window.removeEventListener('keydown', onKeyDown); window.removeEventListener('pointerdown', onPointerDown, true) }
}
