import { coverUrl } from '../library/covers'
import { artistLine } from '../library/models'
import { player } from './player'
import { currentEntry } from './queue'

const SKIP = 10_000

/** The song in the tab's title, for as long as it plays. */
export function connectTitle(): void {
  player.state.subscribe(() => {
    const { queue, playing } = player.state.get()
    const track = playing ? currentEntry(queue)?.track : undefined
    document.title = track ? `${track.title} - ${artistLine(track)}` : '私音'
  })
}

/** The system's own controls: media keys, the lock screen, headsets. */
export function connectMediaSession(): void {
  if (!('mediaSession' in navigator)) return
  const session = navigator.mediaSession
  const handle = (action: MediaSessionAction, handler: MediaSessionActionHandler) => {
    try {
      session.setActionHandler(action, handler)
    } catch { /* An action this browser doesn't know. */ }
  }
  handle('play', () => player.resume())
  handle('pause', () => player.pause())
  handle('stop', () => player.pause())
  handle('previoustrack', () => player.previous())
  handle('nexttrack', () => player.next())
  handle('seekbackward', ({ seekOffset }) => player.seek(player.position.get() - (seekOffset ? seekOffset * 1000 : SKIP)))
  handle('seekforward', ({ seekOffset }) => player.seek(player.position.get() + (seekOffset ? seekOffset * 1000 : SKIP)))
  handle('seekto', ({ seekTime }) => { if (seekTime !== undefined) player.seek(seekTime * 1000) })

  let shown: string | undefined
  player.state.subscribe(() => {
    const { queue, playing, duration } = player.state.get()
    const track = currentEntry(queue)?.track
    if (track?.id !== shown) {
      shown = track?.id
      session.metadata = track ? new MediaMetadata({
        title: track.title, artist: artistLine(track), album: track.album ?? '',
        artwork: track.cover ? [256, 512].map((size) => ({ src: coverUrl(track.cover!, size)!, sizes: `${size}x${size}` })) : [],
      }) : null
    }
    session.playbackState = track ? (playing ? 'playing' : 'paused') : 'none'
    showPosition(session, duration)
  })
  // The system counts on by itself; it only needs telling when the position isn't where it would think.
  let expected = 0
  player.position.subscribe(() => {
    const position = player.position.get()
    if (Math.abs(position - expected) > 1_500) showPosition(session, player.state.get().duration)
    expected = position
  })
}

function showPosition(session: MediaSession, duration: number): void {
  if (!session.setPositionState) return
  const position = Math.min(player.position.get(), duration)
  session.setPositionState(duration > 0 ? { duration: duration / 1000, position: position / 1000, playbackRate: 1 } : undefined)
}
