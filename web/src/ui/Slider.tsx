import { useEffect, useRef, useState, type CSSProperties } from 'react'

interface Props {
  label: string
  value: number
  max: number
  /** How far an arrow key goes. */
  step: number
  /** While the thumb is held. */
  onDrag?: (value: number | null) => void
  onChange: (value: number) => void
  describe: (value: number) => string
  disabled?: boolean
}

/** A native range input. While it's held it shows where the thumb is rather than `value`, and only letting go counts. */
export function Slider({ label, value, max, step, onDrag, onChange, describe, disabled }: Props) {
  const input = useRef<HTMLInputElement>(null)
  const [held, setHeld] = useState<number | null>(null)
  const shown = Math.min(held ?? value, max)

  // React's onChange is the browser's `input`; the `change` that comes on letting go has to be listened for.
  const commit = useRef(onChange)
  useEffect(() => { commit.current = onChange })
  useEffect(() => {
    const element = input.current!
    const done = () => { setHeld(null); commit.current(Number(element.value)) }
    element.addEventListener('change', done)
    return () => element.removeEventListener('change', done)
  }, [])

  return (
    <input ref={input} type="range" className="slider" aria-label={label} aria-valuetext={describe(shown)} min={0} max={max || 1} step="any" value={shown}
      disabled={disabled} style={{ '--fill': `${max > 0 ? (shown / max) * 100 : 0}%` } as CSSProperties}
      onChange={(event) => { setHeld(Number(event.target.value)); onDrag?.(Number(event.target.value)) }}
      // After `change`, which doesn't come at all when the thumb ends up where it began.
      onPointerUp={() => setTimeout(() => { setHeld(null); onDrag?.(null) })}
      onKeyDown={(event) => {
        const move = { ArrowRight: step, ArrowUp: step, ArrowLeft: -step, ArrowDown: -step }[event.key]
        if (move === undefined || event.ctrlKey || event.metaKey) return
        event.preventDefault()
        event.stopPropagation()
        onChange(Math.min(Math.max(value + move, 0), max))
      }} />
  )
}
