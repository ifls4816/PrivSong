import { use, useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { navigate } from '../router'
import { IconButton, Link } from './controls'
import { Cover } from './Cover'
import type { IconName } from './Icon'
import { Icon } from './Icon'
import { openMenu, type MenuItem } from './Menu'
import { ScrollContext, VirtualRows } from './VirtualRows'

export interface CardData {
  key: string
  title: string
  detail?: string
  cover?: string
  icon?: IconName
  round?: boolean
  /** Where it leads; a card without one plays when it's pressed. */
  to?: string
  play?: () => void
  menu?: () => MenuItem[]
}

export function Card({ title, detail, cover, icon, round, to, play, menu }: CardData) {
  const inside = (
    <>
      <Cover cover={cover} size={180} icon={icon} round={round} />
      <span className="card-title">{title}</span>
      {detail && <span className="card-detail">{detail}</span>}
    </>
  )
  return (
    <div className="card" data-round={round || undefined} onContextMenu={menu && ((event) => openMenu(event, title, menu()))}>
      {to ? <Link to={to} className="card-main" title={title}>{inside}</Link>
        : <button type="button" className="card-main" title={title} onClick={play}>{inside}</button>}
      {play && (to
        ? <button type="button" className="card-play" aria-label={`播放：${title}`} onClick={play}><Icon name="play" size={18} filled /></button>
        : <span className="card-play" aria-hidden="true"><Icon name="play" size={18} filled /></span>)}
    </div>
  )
}

const GAP = 20
/** The two lines of text under a cover. */
const CAPTION = 62

/** Cards in as many columns as fit, of which only the rows in view exist. */
export function CardGrid({ cards, label }: { cards: CardData[]; label: string }) {
  const scroller = use(ScrollContext)
  const box = useRef<HTMLDivElement>(null)
  const [width, setWidth] = useState(0)
  useLayoutEffect(() => {
    const measure = () => { if (box.current) setWidth(box.current.clientWidth) }
    measure()
    const observer = new ResizeObserver(measure)
    observer.observe(box.current!)
    return () => observer.disconnect()
  }, [scroller])
  const gap = width < 560 ? 14 : GAP
  const columns = Math.max(2, Math.floor((width + gap) / ((width < 560 ? 150 : 168) + gap)))
  const cell = (width - gap * (columns - 1)) / columns
  return (
    <div ref={box} role="list" aria-label={label}>
      {width > 0 && (
        <VirtualRows count={Math.ceil(cards.length / columns)} rowHeight={Math.round(cell + CAPTION)} label={label} role="presentation" render={(row) => (
          <div className="card-row" style={{ gap, gridTemplateColumns: `repeat(${columns}, minmax(0, 1fr))` }}>
            {cards.slice(row * columns, (row + 1) * columns).map(({ key, ...card }) => <div key={key} role="listitem"><Card {...card} key={key} /></div>)}
          </div>
        )} />
      )}
    </div>
  )
}

interface ShelfProps { title: string; action?: string; onAction?: () => void; to?: string; children: ReactNode; rows?: 1 | 2 }

/** A titled row that scrolls sideways, by touch, by wheel or with its arrows. */
export function Shelf({ title, action, onAction, to, children, rows = 1 }: ShelfProps) {
  const strip = useRef<HTMLDivElement>(null)
  const [ends, setEnds] = useState({ left: true, right: true })
  const look = useCallback(() => {
    const { scrollLeft, clientWidth, scrollWidth } = strip.current!
    const [left, right] = [scrollLeft < 4, scrollLeft + clientWidth > scrollWidth - 4]
    setEnds((e) => (e.left === left && e.right === right ? e : { left, right }))
  }, [])
  useEffect(() => {
    const observer = new ResizeObserver(look)
    observer.observe(strip.current!)
    return () => observer.disconnect()
  }, [look, children])
  const turn = (by: 1 | -1) => strip.current!.scrollBy({ left: by * strip.current!.clientWidth * 0.85, behavior: 'smooth' })
  return (
    <section className="shelf" aria-label={title}>
      <header>
        <h2>{title}</h2>
        {action && <button type="button" className="text-button" onClick={onAction ?? (() => navigate(to!))}>{action}</button>}
        {!(ends.left && ends.right) && (
          <div className="shelf-arrows">
            <IconButton icon="left" size={18} label="向左" disabled={ends.left} onClick={() => turn(-1)} />
            <IconButton icon="right" size={18} label="向右" disabled={ends.right} onClick={() => turn(1)} />
          </div>
        )}
      </header>
      <div ref={strip} className={rows === 2 ? 'strip two-rows' : 'strip'} onScroll={look}>{children}</div>
    </section>
  )
}
