import { useStore } from '../state/store'
import { toasts } from '../state/ui'

export function Toasts() {
  const shown = useStore(toasts)
  return (
    <div className="toasts" role="status" aria-live="polite">
      {shown.map((toast) => <div key={toast.id} className="toast">{toast.text}</div>)}
    </div>
  )
}
