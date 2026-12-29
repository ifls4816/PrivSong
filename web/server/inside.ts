// Telling the addresses behind the gateway from those of the internet. A music server can redirect the
// gateway anywhere, and without PRIVSONG_SERVER the music server is anyone's.
import { lookup } from 'node:dns'
import { BlockList, isIP, type LookupFunction } from 'node:net'
import { GatewayError } from './errors'

const INSIDE = new BlockList()
// 198.18.0.0/15 isn't among them: proxies on home routers answer with it for names on the internet.
for (const [net, bits] of [
  ['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10], ['127.0.0.0', 8], ['169.254.0.0', 16], ['172.16.0.0', 12],
  ['192.0.0.0', 24], ['192.168.0.0', 16], ['224.0.0.0', 3],
] as const) INSIDE.addSubnet(net, bits, 'ipv4')
for (const [net, bits] of [['::', 127], ['fc00::', 7], ['fe80::', 10], ['ff00::', 8]] as const) INSIDE.addSubnet(net, bits, 'ipv6')

/** An IPv4 address that came in over an IPv6 socket is written as one. */
export const plainAddress = (address: string): string => address.replace(/^::ffff:(?=\d+\.)/i, '')

export const isInside = (address: string): boolean => INSIDE.check(address, isIP(address) === 6 ? 'ipv6' : 'ipv4')

const refusal = (): GatewayError => new GatewayError('upstream', '文件不在允许的地址上')

/** Throws for a host written as an address behind the gateway, unless it's `home`. Names are for `lookupOutside`. */
export function checkHost({ hostname }: URL, home: string): void {
  const host = plainAddress(hostname.replace(/^\[|]$/g, ''))
  if (isIP(host) && host !== home && isInside(host)) throw refusal()
}

/**
 * Finds a name's addresses, leaving out those behind the gateway but for `home`. As part of connecting:
 * looked up beforehand, the name could lead somewhere else a moment later.
 */
export const lookupOutside = (home: string): LookupFunction => (host, options, done) => {
  lookup(host, { ...options, all: true }, (error, found) => {
    const outside = error ? [] : found.filter(({ address }) => address === home || !isInside(address))
    const [first] = outside
    if (!first) done(error ?? refusal(), '')
    else if (options.all) done(null, outside)
    else done(null, first.address, first.family)
  })
}
