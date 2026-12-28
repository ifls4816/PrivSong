import type { ReactNode } from 'react'
import { Cover } from '../ui/Cover'
import type { IconName } from '../ui/Icon'
import { Page } from './Page'

interface Props { title: string; kind: string; detail?: ReactNode; meta: string; cover?: string; icon: IconName; round?: boolean; buttons: ReactNode; actions?: ReactNode; children: ReactNode }

/** One album, artist, playlist or book: its cover and name over what it holds. */
export function Detail({ title, kind, detail, meta, cover, icon, round, buttons, actions, children }: Props) {
  return (
    <Page title={title} back quiet actions={actions}>
      <header className="detail-header">
        <Cover cover={cover} size={220} icon={icon} round={round} />
        <div>
          <p className="muted small">{kind}</p>
          <h1>{title}</h1>
          {detail && <p className="detail-by">{detail}</p>}
          <p className="muted small">{meta}</p>
          {buttons}
        </div>
      </header>
      {children}
    </Page>
  )
}
