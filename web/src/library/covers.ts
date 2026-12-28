import { session } from '../state/session'

/** Sizes covers are asked for in, so that one picture isn't fetched in a dozen of them. */
const SIZES = [96, 200, 400, 800]

/** The account is part of the address: two servers can use the same ids for different pictures. */
export function coverUrl(cover: string | undefined, size: number): string | null {
  const account = session.get().account?.id
  if (!cover || !account) return null
  const step = SIZES.find((s) => s >= size) ?? 800
  return `/api/cover?account=${account}&id=${encodeURIComponent(cover)}&size=${step}`
}
