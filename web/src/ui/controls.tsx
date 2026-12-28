import type { ButtonHTMLAttributes, MouseEvent, ReactNode } from 'react'
import { navigate } from '../router'
import { Icon, type IconName } from './Icon'

interface IconButtonProps extends Omit<ButtonHTMLAttributes<HTMLButtonElement>, 'children'> {
  icon: IconName
  label: string
  size?: number
  filled?: boolean
  /** For a button that stays on or off. */
  active?: boolean
}

export function IconButton({ icon, label, size = 20, filled, active, className = '', ...rest }: IconButtonProps) {
  return (
    <button type="button" className={`icon-button ${className}`} aria-label={label} title={label} aria-pressed={active} {...rest}>
      <Icon name={icon} size={size} filled={filled} />
    </button>
  )
}

interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> { icon?: IconName; look?: 'filled' | 'tonal' | 'plain' | 'danger'; iconFilled?: boolean }

export function Button({ icon, iconFilled, look = 'tonal', children, className = '', ...rest }: ButtonProps) {
  return (
    <button type="button" className={`button ${look} ${className}`} {...rest}>
      {icon && <Icon name={icon} size={18} filled={iconFilled} />}
      {children}
    </button>
  )
}

/** A real link, so that it can be opened in a new tab, but followed without loading the page again. */
export function Link({ to, children, ...rest }: { to: string; children: ReactNode; className?: string; 'aria-current'?: 'page'; 'aria-label'?: string; title?: string }) {
  const follow = (event: MouseEvent) => {
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    event.preventDefault()
    navigate(to)
  }
  return <a href={to} onClick={follow} draggable={false} {...rest}>{children}</a>
}

export const Spinner = ({ label = '正在载入' }: { label?: string }) => <div className="spinner" role="status" aria-label={label} />

export function EmptyState({ icon = 'music', children, action }: { icon?: IconName; children: ReactNode; action?: ReactNode }) {
  return (
    <div className="empty">
      <Icon name={icon} size={40} />
      <p>{children}</p>
      {action}
    </div>
  )
}

export function LoadFailed({ message, retry }: { message: string; retry: () => void }) {
  return <EmptyState icon="alert" action={<Button onClick={retry}>重试</Button>}>{message}</EmptyState>
}
