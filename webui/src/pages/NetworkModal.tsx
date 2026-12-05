import { Modal } from 'bootstrap';
import { useEffect, useMemo, useRef, useState } from 'react';
import { useCapabilities } from '../api/capabilities';
import { createNetwork, updateNetwork } from '../api/networks';
import { Spinner } from '../components/Spinner';
import type { LXDNetwork } from '../types/lxd';

interface Props {
  /** The network being edited; `null` for the "New Network" dialog. */
  network: LXDNetwork | null
  onSaved: () => void
}

export const NETWORK_MODAL_ID = 'networkModal'

/** Running instances attached to the network: caked refuses to stop it while there are any. */
export const activeInstances = (net: LXDNetwork): number => Number(net.config?.['caker.active_instances'] ?? '0') || 0

/** Same rule as Caker.app: a managed shared/host network that no running instance uses. */
export const canEditNetwork = (net: LXDNetwork): boolean =>
  net.managed &&
  (net.type === 'shared' || net.type === 'host') &&
  net.name !== 'default' &&
  (net.config?.['caker.active_instances'] ?? '0') === '0'

const NAME_PATTERN = /^[A-Za-z0-9_][A-Za-z0-9_.-]*$/
const RESERVED_NAMES = ['default', 'imds']

const toNumber = (address: string): number | null => {
  const parts = address.trim().split('.')
  if (parts.length !== 4) return null
  let value = 0
  for (const part of parts) {
    if (!/^\d{1,3}$/.test(part) || Number(part) > 255) return null
    value = value * 256 + Number(part)
  }
  return value
}

const toAddress = (value: number): string =>
  [24, 16, 8, 0].map((shift) => Math.floor(value / 2 ** shift) % 256).join('.')

/** Last usable host address of the subnet the gateway lives in (broadcast - 1), like caked's default. */
const defaultDhcpEnd = (gateway: string, prefix: number): string => {
  const address = toNumber(gateway)
  if (address === null || prefix < 1 || prefix > 30) return ''
  const size = 2 ** (32 - prefix)
  const base = Math.floor(address / size) * size
  const end = base + size - 2
  return end > address ? toAddress(end) : ''
}

const randomGateway = () => `192.168.${100 + Math.floor(Math.random() * 100)}.1`

export function NetworkModal({ network, onSaved }: Props) {
  const editing = network !== null
  const capabilities = useCapabilities()
  const modalRef = useRef<HTMLDivElement>(null)
  const [name, setName] = useState('')
  const [type, setType] = useState<'shared' | 'host'>('shared')
  const [gateway, setGateway] = useState(randomGateway)
  const [prefix, setPrefix] = useState(24)
  const [dhcpEnd, setDhcpEnd] = useState('')
  const [dhcpEndEdited, setDhcpEndEdited] = useState(false)
  const [lease, setLease] = useState('')
  const [dns, setDns] = useState(false)
  const [nat66, setNat66] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const suggestedEnd = useMemo(() => defaultDhcpEnd(gateway, prefix), [gateway, prefix])
  const effectiveEnd = dhcpEndEdited ? dhcpEnd : suggestedEnd

  const reset = () => {
    setName('')
    setType('shared')
    setGateway(randomGateway())
    setPrefix(24)
    setDhcpEnd('')
    setDhcpEndEdited(false)
    setLease('')
    setDns(false)
    setNat66('')
    setError(null)
  }

  const load = (net: LXDNetwork) => {
    const config = net.config ?? {}
    const [address, cidr] = (config['ipv4.address'] ?? '').split('/')
    const ranges = config['ipv4.dhcp.ranges'] ?? ''
    setName(net.name)
    setType(net.type === 'host' ? 'host' : 'shared')
    setGateway(address ?? '')
    setPrefix(Number(cidr) || 24)
    setDhcpEnd(ranges.split('-').pop() ?? '')
    setDhcpEndEdited(true)
    setLease(config['ipv4.dhcp.expiry'] ?? '')
    setDns(config['caker.dns'] === 'true')
    setNat66('')
    setError(null)
  }

  // Start from a clean form (or the network's values) each time the dialog is shown.
  useEffect(() => {
    const el = modalRef.current
    if (!el) return
    const onShow = () => (network ? load(network) : reset())
    el.addEventListener('show.bs.modal', onShow)
    return () => el.removeEventListener('show.bs.modal', onShow)
  }, [network])

  const maxName = capabilities?.max_network_name_length || 0
  const trimmedName = name.trim()
  let nameProblem: string | null = null
  if (trimmedName) {
    if (!NAME_PATTERN.test(trimmedName)) nameProblem = "Use letters, digits, '-', '_' and '.' only."
    else if (RESERVED_NAMES.includes(trimmedName)) nameProblem = `'${trimmedName}' is reserved.`
    else if (maxName > 0 && trimmedName.length > maxName) nameProblem = `The name can't be longer than ${maxName} characters on this host.`
  }

  const gatewayValue = toNumber(gateway)
  const endValue = toNumber(effectiveEnd)
  let addressProblem: string | null = null
  if (gatewayValue === null) addressProblem = 'The gateway must be an IPv4 address.'
  else if (endValue === null) addressProblem = 'The DHCP end must be an IPv4 address.'
  else {
    const size = 2 ** (32 - prefix)
    const base = Math.floor(gatewayValue / size) * size
    if (endValue < base || endValue >= base + size) addressProblem = 'The DHCP end must be inside the network.'
    else if (endValue <= gatewayValue) addressProblem = 'The DHCP end must be after the gateway.'
  }

  const leaseValue = lease.trim() === '' ? null : Number(lease)
  const leaseProblem =
    leaseValue !== null && (!Number.isInteger(leaseValue) || leaseValue < 60 || leaseValue > 86400)
      ? 'The lease must be between 60 and 86400 seconds.'
      : null

  const problem = nameProblem ?? addressProblem ?? leaseProblem
  const canSubmit = trimmedName !== '' && !problem && !busy

  const handleSubmit = async () => {
    setBusy(true)
    setError(null)
    try {
      const config: Record<string, string> = {
        'ipv4.address': `${gateway.trim()}/${prefix}`,
        'ipv4.dhcp.ranges': `${gateway.trim()}-${effectiveEnd.trim()}`,
        'caker.dns': dns ? 'true' : 'false',
      }
      if (leaseValue !== null) config['ipv4.dhcp.expiry'] = String(leaseValue)
      if (!editing && nat66.trim()) config['ipv6.nat66.prefix'] = nat66.trim()

      if (network) {
        await updateNetwork(network.name, { config })
      } else {
        await createNetwork({ name: trimmedName, type, config })
      }

      if (modalRef.current) Modal.getOrCreateInstance(modalRef.current).hide()
      onSaved()
    } catch (e) {
      const err = e as { response?: { data?: { error?: string } } }
      setError(err?.response?.data?.error || String(e))
    } finally {
      setBusy(false)
    }
  }

  return (
    <div ref={modalRef} className="modal fade" id={NETWORK_MODAL_ID} tabIndex={-1} aria-hidden="true">
      <div className="modal-dialog modal-fullscreen-sm-down">
        <div className="modal-content">
          <div className="modal-header">
            <h5 className="modal-title">{editing ? `Edit ${network?.name}` : 'New Network'}</h5>
            <button type="button" className="btn-close" data-bs-dismiss="modal" aria-label="Close" disabled={busy} />
          </div>
          <div className="modal-body">
            {error && <div className="alert alert-danger py-2">{error}</div>}

            <div className="mb-3">
              <label className="form-label fw-medium">Name</label>
              <input
                className={`form-control${nameProblem ? ' is-invalid' : ''}`}
                value={name}
                disabled={editing}
                maxLength={maxName || undefined}
                placeholder="my-network"
                onChange={(e) => setName(e.target.value)}
                autoFocus
              />
              {nameProblem ? (
                <div className="invalid-feedback">{nameProblem}</div>
              ) : (
                !editing && maxName > 0 && <div className="form-text">Up to {maxName} characters on this host.</div>
              )}
            </div>

            <div className="mb-3">
              <label className="form-label fw-medium">Type</label>
              <select className="form-select" disabled={editing} value={type} onChange={(e) => setType(e.target.value as 'shared' | 'host')}>
                <option value="shared">Shared (NAT, guests reach the internet)</option>
                <option value="host">Host only (guests and the host only)</option>
              </select>
            </div>

            <div className="row g-3 mb-3">
              <div className="col-8">
                <label className="form-label fw-medium">Gateway</label>
                <input className="form-control" value={gateway} onChange={(e) => {
                    setGateway(e.target.value)
                    if (editing) setDhcpEndEdited(false)
                  }} />
              </div>
              <div className="col-4">
                <label className="form-label fw-medium">Prefix</label>
                <div className="input-group">
                  <span className="input-group-text">/</span>
                  <input
                    className="form-control"
                    type="number"
                    min={8}
                    max={30}
                    value={prefix}
                    onChange={(e) => {
                      setPrefix(Math.min(30, Math.max(1, Number(e.target.value) || 24)))
                      if (editing) setDhcpEndEdited(false)
                    }}
                  />
                </div>
              </div>
            </div>

            <div className="row g-3 mb-3">
              <div className="col-7">
                <label className="form-label fw-medium">DHCP end</label>
                <input
                  className="form-control"
                  value={effectiveEnd}
                  onChange={(e) => {
                    setDhcpEnd(e.target.value)
                    setDhcpEndEdited(true)
                  }}
                />
              </div>
              <div className="col-5">
                <label className="form-label fw-medium">Lease (s)</label>
                <input
                  className={`form-control${leaseProblem ? ' is-invalid' : ''}`}
                  value={lease}
                  placeholder="300"
                  onChange={(e) => setLease(e.target.value)}
                />
              </div>
            </div>
            {addressProblem && <div className="text-danger small mb-3">{addressProblem}</div>}
            {leaseProblem && <div className="text-danger small mb-3">{leaseProblem}</div>}

            <div className="form-check form-switch mb-3">
              <input className="form-check-input" type="checkbox" role="switch" id="network-dns" checked={dns} onChange={(e) => setDns(e.target.checked)} />
              <label className="form-check-label" htmlFor="network-dns">
                Enable DNS (guests resolve each other by name)
              </label>
            </div>

            {!editing && type === 'shared' && (
              <div className="mb-1">
                <label className="form-label fw-medium">IPv6 NAT66 prefix <span className="text-muted fw-normal">(optional)</span></label>
                <input className="form-control" value={nat66} placeholder="fd00:1::" onChange={(e) => setNat66(e.target.value)} />
              </div>
            )}
          </div>
          <div className="modal-footer">
            <button type="button" className="btn btn-secondary" data-bs-dismiss="modal" disabled={busy}>
              Cancel
            </button>
            <button type="button" className="btn btn-primary" disabled={!canSubmit} onClick={handleSubmit}>
              {busy ? <><Spinner size="sm" /> <span className="ms-1">{editing ? 'Saving...' : 'Creating...'}</span></> : editing ? 'Save' : 'Create'}
            </button>
          </div>
        </div>
      </div>
    </div>
  )
}
