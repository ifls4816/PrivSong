import { useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react'
import { errorText } from '../api'
import { Store, useStore } from '../state/store'
import { Button, IconButton } from './controls'

const dialog = new Store<ReactNode>(null)

export const openDialog = (content: ReactNode): void => dialog.set(content)
export const closeDialog = (): void => dialog.set(null)
export const DialogHost = () => useStore(dialog)

/** The browser's own modal dialog: it holds the focus, closes on Escape and hides the rest from screen readers. */
export function Dialog({ title, onClose = closeDialog, children, wide = false }: { title: string; onClose?: () => void; children: ReactNode; wide?: boolean }) {
  const element = useRef<HTMLDialogElement>(null)
  useEffect(() => {
    const shown = element.current!
    shown.showModal()
    return () => shown.close()
  }, [])
  return (
    <dialog ref={element} className={wide ? 'dialog wide' : 'dialog'} aria-labelledby="dialog-title"
      onCancel={(event) => { event.preventDefault(); onClose() }}
      onClick={(event) => { if (event.target === element.current) onClose() }}
      onKeyDown={(event) => event.stopPropagation()}>
      <div className="dialog-body">
        <header>
          <h2 id="dialog-title">{title}</h2>
          {wide && <IconButton icon="close" label="关闭" onClick={onClose} />}
        </header>
        {children}
      </div>
    </dialog>
  )
}

interface ConfirmProps { title: string; children?: ReactNode; confirm: string; working?: string; danger?: boolean; cancel?: string; onConfirm: () => unknown; onClose?: () => void }

/** Asks first; stays open with the reason when what was asked for fails. */
export function ConfirmDialog({ title, children, confirm, working = confirm, danger = false, cancel = '取消', onConfirm, onClose = closeDialog }: ConfirmProps) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const run = async () => {
    setBusy(true)
    try {
      await onConfirm()
      onClose()
    } catch (failure) {
      setError(errorText(failure))
      setBusy(false)
    }
  }
  return (
    <Dialog title={title} onClose={busy ? () => {} : onClose}>
      {children && <p>{children}</p>}
      {error && <p className="error" role="alert">{error}</p>}
      <footer>
        <Button look="plain" disabled={busy} onClick={onClose}>{cancel}</Button>
        <Button look={danger ? 'danger' : 'filled'} disabled={busy} onClick={run}>{busy ? working : confirm}</Button>
      </footer>
    </Dialog>
  )
}

interface NameProps { title: string; initial?: string; limit: number; onSave: (name: string) => Promise<unknown> }

export function NameDialog({ title, initial = '', limit, onSave }: NameProps) {
  const [name, setName] = useState(initial)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const ready = !busy && name.trim() !== '' && name.trim() !== initial
  const save = async (event: FormEvent) => {
    event.preventDefault()
    if (!ready) return
    setBusy(true)
    try {
      await onSave(name.trim())
    } catch (failure) {
      setError(errorText(failure))
      setBusy(false)
    }
  }
  return (
    <Dialog title={title} onClose={busy ? () => {} : closeDialog}>
      <form onSubmit={save}>
        <label className="field">
          <span>名称</span>
          <input autoFocus value={name} maxLength={limit} disabled={busy} aria-invalid={error !== null} onFocus={(event) => event.target.select()}
            onChange={(event) => { setName(event.target.value); setError(null) }} />
        </label>
        {error && <p className="error" role="alert">{error}</p>}
        <footer>
          <Button look="plain" disabled={busy} onClick={closeDialog}>取消</Button>
          <Button look="filled" type="submit" disabled={!ready}>{busy ? '保存中…' : '保存'}</Button>
        </footer>
      </form>
    </Dialog>
  )
}
