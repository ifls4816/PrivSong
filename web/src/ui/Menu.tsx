import { useEffect, useLayoutEffect, useRef, type KeyboardEvent, type MouseEvent } from 'react'
import { Store, useStore } from '../state/store'
import { usePhone } from './hooks'
import { Icon, type IconName } from './Icon'

export type MenuItem =
  | { label: string; icon?: IconName; danger?: boolean; disabled?: boolean; checked?: boolean; action: () => void }
  | 'separator'

interface OpenMenu {
  items: MenuItem[]
  title: string
  /** The corner to open from, in the window. */
  x: number
  y: number
  /** Opens to the left of `x` or above `y` where there's no room otherwise. */
  opener: HTMLElement | null
}

const menu = new Store<OpenMenu | null>(null)

/** Opens at the pointer for a right click, else under the button that was pressed. */
export function openMenu(event: MouseEvent<HTMLElement>, title: string, items: MenuItem[]): void {
  event.preventDefault()
  event.stopPropagation()
  const button = event.currentTarget
  const box = button.getBoundingClientRect()
  const at = event.type === 'contextmenu' && event.clientX ? { x: event.clientX, y: event.clientY } : { x: box.left, y: box.bottom + 4 }
  menu.set({ items, title, ...at, opener: event.type === 'contextmenu' ? null : button })
}

const close = (): void => {
  menu.get()?.opener?.focus({ preventScroll: true })
  menu.set(null)
}

const EDGE = 8

/** The one menu of the app: at the pointer, or a sheet from the bottom on a phone. */
export function MenuHost() {
  const open = useStore(menu)
  const phone = usePhone()
  const box = useRef<HTMLDivElement>(null)

  useLayoutEffect(() => {
    const element = box.current
    if (!open || !element) return
    if (!phone) {
      const { offsetWidth: width, offsetHeight: height } = element
      const above = open.opener ? open.opener.getBoundingClientRect().top - height - 4 : open.y - height
      const top = open.y + height + EDGE <= window.innerHeight ? open.y : Math.max(EDGE, above)
      element.style.left = `${Math.max(EDGE, Math.min(open.x, window.innerWidth - width - EDGE))}px`
      element.style.top = `${top}px`
    }
    element.querySelector<HTMLElement>('[role^=menuitem]:not(:disabled)')?.focus({ preventScroll: true })
  }, [open, phone])

  useEffect(() => {
    if (!open) return
    const dismiss = () => menu.set(null)
    window.addEventListener('resize', dismiss)
    window.addEventListener('popstate', dismiss)
    return () => { window.removeEventListener('resize', dismiss); window.removeEventListener('popstate', dismiss) }
  }, [open])

  if (!open) return null

  const onKeyDown = (event: KeyboardEvent) => {
    event.stopPropagation()
    if (event.key === 'Escape' || event.key === 'Tab') { event.preventDefault(); close(); return }
    const move = { ArrowDown: 1, ArrowUp: -1 }[event.key]
    if (!move && event.key !== 'Home' && event.key !== 'End') return
    event.preventDefault()
    const items = [...box.current!.querySelectorAll<HTMLElement>('[role^=menuitem]:not(:disabled)')]
    const at = items.indexOf(document.activeElement as HTMLElement)
    items.at(event.key === 'Home' ? 0 : event.key === 'End' ? -1 : (at + move!) % items.length)?.focus()
  }

  return (
    <div className={phone ? 'menu-backdrop sheet' : 'menu-backdrop'} onClick={close} onContextMenu={(event) => { event.preventDefault(); close() }}>
      <div ref={box} className="menu" role="menu" aria-label={open.title} onKeyDown={onKeyDown} onClick={(event) => event.stopPropagation()}>
        {phone && <p className="menu-title">{open.title}</p>}
        {open.items.map((item, i) => item === 'separator' ? <hr key={i} /> : (
          <button key={i} type="button" role={item.checked === undefined ? 'menuitem' : 'menuitemradio'} aria-checked={item.checked} disabled={item.disabled}
            className={item.danger ? 'danger' : ''} onClick={() => { close(); item.action() }}>
            {item.icon ? <Icon name={item.icon} size={18} /> : null}
            <span>{item.label}</span>
            {item.checked && <Icon name="check" size={18} />}
          </button>
        ))}
      </div>
    </div>
  )
}
