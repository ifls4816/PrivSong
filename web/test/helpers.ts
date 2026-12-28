import type { Track } from '../shared/types'

export const track = (id: string, more: Partial<Track> = {}): Track => ({ id, title: id, artists: [], duration: 600_000, ...more })

/** One song per letter. */
export const tracks = (ids: string): Track[] => [...ids].map((id) => track(id))
