import { useState } from 'react'
import { coverUrl } from '../library/covers'
import { Icon, type IconName } from './Icon'

interface Props {
  cover: string | undefined
  /** The width it's shown at, in CSS pixels. */
  size: number
  icon?: IconName
  round?: boolean
}

/** Cover art over a placeholder, which stays when there's no picture. Decorative: the title is always beside it. */
export function Cover({ cover, size, icon = 'music', round = false }: Props) {
  const url = coverUrl(cover, size * Math.min(window.devicePixelRatio || 1, 2))
  const [loaded, setLoaded] = useState<string | null>(null)
  return (
    <div className={round ? 'cover round' : 'cover'}>
      <Icon name={icon} size={Math.round(Math.min(size * 0.36, 72))} />
      {url && (
        <img key={url} src={url} alt="" loading="lazy" decoding="async" draggable={false} data-loaded={loaded === url || undefined}
          onLoad={() => setLoaded(url)} />
      )}
    </div>
  )
}
