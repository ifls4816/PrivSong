import { api } from '../api'

// fnOS knows a transcode by its song alone. Two decks can hold the same song, one after the other in
// the queue, and a song that starts over is asked for again while its last transcode is being ended.

/** How many decks hold each song's transcode. */
const holders = new Map<string, number>()
/** The requests to end a transcode that haven't been answered yet. */
const endings = new Map<string, Promise<void>>()

/** Counts a deck in. Returns what has to be over before the transcode is asked for, if anything. */
export function holdTranscode(id: string): Promise<void> | undefined {
  holders.set(id, (holders.get(id) ?? 0) + 1)
  return endings.get(id)
}

/** Counts a deck out, and ends the transcode with the last one. */
export function dropTranscode(id: string, playId: string): void {
  const left = (holders.get(id) ?? 1) - 1
  if (left > 0) {
    holders.set(id, left)
    return
  }
  holders.delete(id)
  const ending = api.endTranscode(id, playId).then(() => {}, () => {}).then(() => { if (endings.get(id) === ending) endings.delete(id) })
  endings.set(id, ending)
}
