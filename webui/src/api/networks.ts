import type { LXDNetwork, LXDResponse } from '../types/lxd';
import client from './client';

export const listNetworks = () =>
  client.get<LXDResponse<LXDNetwork[]>>('/1.0/networks?recursion=1')

export const getNetwork = (name: string) =>
  client.get<LXDResponse<LXDNetwork>>(`/1.0/networks/${name}`)

export interface CreateNetworkRequest {
  name: string
  description?: string
  /** `shared` (default) or `host`. */
  type?: 'shared' | 'host'
  /** `ipv4.address` (gateway/prefix), `ipv4.dhcp.ranges` (start-end), `ipv4.dhcp.expiry` (seconds),
   *  `ipv6.nat66.prefix`, `caker.dns` (true/false), `caker.interface_id`. */
  config?: Record<string, string>
}

export const createNetwork = (request: CreateNetworkRequest) =>
  client.post<LXDResponse<unknown>>('/1.0/networks', request)

/** Starts or stops the vmnet service of a managed network (a Caker extension). */
export const setNetworkState = (name: string, action: 'start' | 'stop') =>
  client.put<LXDResponse<unknown>>(`/1.0/networks/${encodeURIComponent(name)}/state`, { action })

/** Deletes a managed network that isn't running. */
export const deleteNetwork = (name: string) =>
  client.delete<LXDResponse<unknown>>(`/1.0/networks/${encodeURIComponent(name)}`)

/** Changes the `config` keys present (same keys as {@link createNetwork}; the type and `ipv6.nat66.prefix` can't change). */
export const updateNetwork = (name: string, request: { config: Record<string, string> }) =>
  client.put<LXDResponse<unknown>>(`/1.0/networks/${encodeURIComponent(name)}`, request)
