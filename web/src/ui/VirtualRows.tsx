import { createContext, use, useLayoutEffect, useRef, useState, type ReactNode, type RefObject } from 'react'

/** The element that scrolls whatever is inside it. */
export const ScrollContext = createContext<RefObject<HTMLElement | null>>({ current: null })

interface Props {
  count: number
  rowHeight: number
  /** Names the list for those who can't see it. */
  label: string
  render: (index: number) => ReactNode
  /** For keeping a row's element when rows move. */
  keyOf?: (index: number) => string | number
  className?: string
  role?: 'list' | 'presentation'
}

const OVERSCAN = 8

/**
 * Rows of one height, of which only those in view exist: a library can hold 20,000 songs. The full
 * height is always there, so the scroll bar and a restored position are right from the start.
 */
export function VirtualRows({ count, rowHeight, label, render, keyOf = (i) => i, className, role = 'list' }: Props) {
  const scroller = use(ScrollContext)
  const list = useRef<HTMLDivElement>(null)
  const [range, setRange] = useState({ from: 0, to: Math.min(count, 30) })

  useLayoutEffect(() => {
    const view = scroller.current
    if (!view) return
    const update = () => {
      if (!list.current) return
      const top = view.getBoundingClientRect().top - list.current.getBoundingClientRect().top
      const from = Math.max(0, Math.floor(top / rowHeight) - OVERSCAN)
      const to = Math.min(count, Math.ceil((top + view.clientHeight) / rowHeight) + OVERSCAN)
      setRange((r) => (r.from === from && r.to === to ? r : { from, to }))
    }
    update()
    view.addEventListener('scroll', update, { passive: true })
    // Something above growing or the window changing moves the rows without a scroll.
    const observer = new ResizeObserver(update)
    observer.observe(view)
    for (const child of view.children) observer.observe(child)
    return () => { view.removeEventListener('scroll', update); observer.disconnect() }
  }, [scroller, rowHeight, count])

  const rows = []
  for (let i = range.from; i < Math.min(range.to, count); i++) {
    rows.push(
      <div key={keyOf(i)} className="virtual-row" style={{ height: rowHeight, transform: `translateY(${i * rowHeight}px)` }}
        {...(role === 'list' ? { role: 'listitem', 'aria-setsize': count, 'aria-posinset': i + 1 } : {})}>
        {render(i)}
      </div>,
    )
  }
  return <div ref={list} role={role} aria-label={role === 'list' ? label : undefined} className={`virtual ${className ?? ''}`} style={{ height: count * rowHeight }}>{rows}</div>
}
