import { useEffect, useState } from 'react';
import { consoleInstance } from '../api/instances';
import { VGAConsole } from './VGAConsole';

interface Props {
  /** The instance being built or provisioned. */
  name: string
  height?: number
}

interface Session {
  operationId: string
  fds: Record<string, string>
}

const RETRY_MS = 3000

/**
 * Read-only live view of a VM while PackerLite drives it (macOS Setup Assistant, a Linux installer).
 * The VM's display only exists from some point of the build, and goes away when the guest restarts,
 * so the console is opened again until the operation ends.
 */
export function ProvisioningView({ name, height = 360 }: Props) {
  const [session, setSession] = useState<Session | null>(null)
  const [connected, setConnected] = useState(false)
  const [waiting, setWaiting] = useState<string | null>(null)

  useEffect(() => {
    if (session) return
    let cancelled = false
    let timer: number | undefined

    const open = async () => {
      try {
        const res = await consoleInstance(name, 'vga')
        if (cancelled) return
        const meta = res.data.metadata
        setSession({ operationId: meta.id, fds: meta.metadata.fds })
        setWaiting(null)
      } catch (e) {
        if (cancelled) return
        const err = e as { response?: { data?: { error?: string } } }
        setWaiting(err?.response?.data?.error ?? String(e))
        timer = window.setTimeout(open, RETRY_MS)
      }
    }

    open()
    return () => {
      cancelled = true
      window.clearTimeout(timer)
    }
  }, [name, session])

  return (
    <div className="card border-0 shadow-sm mb-3">
      <div className="card-header bg-transparent d-flex align-items-center justify-content-between py-2">
        <span className="fw-medium">
          <i className="bi bi-display me-2" />
          Provisioning view
        </span>
        <small className="text-muted">Read only</small>
      </div>
      <div style={{ height, position: 'relative', background: '#000' }}>
        {session ? (
          <VGAConsole
            operationId={session.operationId}
            fds={session.fds}
            viewOnly
            scale
            onConnected={() => setConnected(true)}
            onDisconnected={() => {
              // The guest restarted (or the display went away): open the console again.
              setConnected(false)
              setSession(null)
            }}
          />
        ) : null}
        {!connected && !session && (
          <div className="position-absolute top-0 start-0 w-100 h-100 d-flex flex-column align-items-center justify-content-center text-white-50 small">
            <div className="spinner-border spinner-border-sm mb-2" />
            Waiting for the VM display…
            {waiting && <div className="mt-1 px-3 text-center opacity-75">{waiting}</div>}
          </div>
        )}
      </div>
    </div>
  )
}
