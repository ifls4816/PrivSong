import type { ErrorCode } from '../shared/types'

const STATUS: Record<ErrorCode, number> = {
  signed_out: 401, expired: 401, credentials: 401, forbidden: 403, invalid: 400, not_found: 404, conflict: 409,
  unreachable: 502, upstream: 502, netease_signed_out: 401, netease_account: 502,
}

/** An error whose message is written for the person using the player. */
export class GatewayError extends Error {
  readonly status: number

  constructor(readonly code: ErrorCode, message: string) {
    super(message)
    this.status = STATUS[code]
  }
}
