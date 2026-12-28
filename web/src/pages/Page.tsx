import type { ReactNode } from 'react'
import { goBack } from '../router'
import { IconButton } from '../ui/controls'

interface Props { title: string; back?: boolean; actions?: ReactNode; children: ReactNode; /** The title is already somewhere in the page. */ quiet?: boolean }

export function Page({ title, back = false, actions, children, quiet = false }: Props) {
  return (
    <div className="page">
      <header className="page-header" data-quiet={quiet || undefined}>
        {back && <IconButton icon="left" size={22} label="返回" onClick={goBack} />}
        {quiet ? <span className="page-quiet-title ellipsis" aria-hidden="true">{title}</span> : <h1>{title}</h1>}
        <div className="page-actions">{actions}</div>
      </header>
      {children}
    </div>
  )
}
