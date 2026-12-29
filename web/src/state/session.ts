import type { Account, SessionInfo, SignInRequest, SourceKind } from '../../shared/types'
import { api, whenExpired } from '../api'
import { confirmNetease } from './netease'
import { readLocal, writeLocal } from './storage'
import { Store } from './store'

export interface Session {
  account: Account | null
  fixedKind: SourceKind | null
  /** Until the gateway has said who is signed in. An account remembered here shows meanwhile. */
  checking: boolean
  /** The server turned the login down. What's cached can still be browsed. */
  expired: boolean
}

/** What the sign-in form starts with. Never the password. */
export interface LastSignIn { kind: SourceKind; server: string; username: string }

export const session = new Store<Session>({ account: readLocal<Account | null>('account', null), fixedKind: null, checking: true, expired: false })

export const lastSignIn = (): LastSignIn => readLocal<LastSignIn>('last-sign-in', { kind: 'fnos', server: '', username: '' })

whenExpired(() => { if (session.get().account) session.patch({ expired: true }) })

function accept({ account, fixedKind, netease }: SessionInfo): void {
  confirmNetease(netease)
  writeLocal('account', account)
  session.set({ account, fixedKind, checking: false, expired: false })
}

/** Asks the gateway who is signed in. Without a connection the last account stays, for its cached library. */
export async function checkSession(): Promise<void> {
  try {
    const info = await api.session()
    const known = session.get().account
    // The cookie ran out or was cleared, but this browser still has the account's library.
    if (!info.account && known) session.set({ account: known, fixedKind: info.fixedKind, checking: false, expired: true })
    else accept(info)
  } catch {
    session.patch({ checking: false })
  }
}

export async function signIn(request: SignInRequest): Promise<void> {
  const info = await api.signIn(request)
  writeLocal('last-sign-in', { kind: info.account!.kind, server: info.fixedKind ? '' : request.server.trim(), username: request.username })
  accept(info)
}

/** Throws when the gateway can't be reached: only it can take back the cookie. */
export async function signOut(): Promise<void> {
  accept(await api.signOut())
}
