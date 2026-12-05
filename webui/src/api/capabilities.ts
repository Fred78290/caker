import { useEffect, useState } from 'react';
import type { CakerCapabilities, LXDResponse } from '../types/lxd';
import client from './client';

// Caker extension, not part of the LXD API: the limits of the connected caked. A caked that predates it answers 404.
export const getCapabilities = (socketPaths: string[] = []) =>
  client.get<LXDResponse<CakerCapabilities>>('/1.0/capabilities', {
    params: socketPaths.length > 0 ? { socket_path: socketPaths } : undefined,
    paramsSerializer: { indexes: null },
  })

let cached: Promise<CakerCapabilities | null> | null = null

/** The capabilities, fetched once per page load; `null` while loading or when caked doesn't have the endpoint. */
export function useCapabilities(): CakerCapabilities | null {
  const [capabilities, setCapabilities] = useState<CakerCapabilities | null>(null)

  useEffect(() => {
    let alive = true

    cached ??= getCapabilities()
      .then((r) => r.data.metadata ?? null)
      .catch(() => {
        cached = null // retry next time (a 401 before signing in, or an older caked)
        return null
      })

    cached.then((value) => {
      if (alive) setCapabilities(value)
    })

    return () => {
      alive = false
    }
  }, [])

  return capabilities
}
