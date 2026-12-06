import { useCallback, useEffect, useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { deleteNetwork, getNetwork, setNetworkState } from '../api/networks';
import { ConfirmDialog, openModal } from '../components/ConfirmDialog';
import { PageSpinner, Spinner } from '../components/Spinner';
import { StatusBadge } from '../components/StatusBadge';
import type { LXDNetwork } from '../types/lxd';
import { activeInstances, canEditNetwork, NETWORK_MODAL_ID, NetworkModal } from './NetworkModal';

const CONFIG_LABELS: Record<string, string> = {
  'ipv4.address': 'Gateway',
  'ipv4.dhcp': 'DHCP',
  'ipv4.dhcp.ranges': 'DHCP range',
  'ipv4.dhcp.expiry': 'DHCP lease (s)',
  'caker.dns': 'DNS',
  'caker.interface_id': 'Interface ID',
  'caker.active_instances': 'Running instances',
}

const TYPE_LABELS: Record<string, string> = {
  shared: 'Shared (NAT)',
  host: 'Host only',
  bridged: 'Bridged to a physical interface',
  nat: 'Default network',
}

/** `used_by` holds instance names; an LXD client may send `/1.0/instances/<name>` paths. */
const instanceName = (entry: string) => entry.split('/').filter(Boolean).pop() ?? entry

const errorText = (e: unknown) => {
  const err = e as { response?: { data?: { error?: string } } }
  return err?.response?.data?.error || String(e)
}

function Row({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <tr>
      <th className="fw-medium text-muted" style={{ width: '35%' }}>{label}</th>
      <td>{children}</td>
    </tr>
  )
}

export function NetworkDetailPage() {
  const { name = '' } = useParams<{ name: string }>()
  const navigate = useNavigate()
  const [network, setNetwork] = useState<LXDNetwork | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const refresh = useCallback(() => {
    getNetwork(name)
      .then((r) => {
        setNetwork(r.data.metadata)
        setError(null)
      })
      .catch((e) => setError(errorText(e)))
      .finally(() => setLoading(false))
  }, [name])

  useEffect(() => {
    setLoading(true)
    refresh()
    const timer = setInterval(refresh, 10000)
    return () => clearInterval(timer)
  }, [refresh])

  const changeState = async (action: 'start' | 'stop') => {
    setBusy(true)
    setError(null)
    try {
      await setNetworkState(name, action)
    } catch (e) {
      setError(errorText(e))
    } finally {
      setBusy(false)
      refresh()
    }
  }

  const doDelete = async () => {
    setBusy(true)
    setError(null)
    try {
      await deleteNetwork(name)
      navigate('/networks')
    } catch (e) {
      setError(errorText(e))
      setBusy(false)
    }
  }

  if (loading) return <PageSpinner />

  if (!network) {
    return (
      <>
        <Link to="/networks" className="text-decoration-none small">
          <i className="bi bi-arrow-left me-1" />
          Networks
        </Link>
        <div className="alert alert-danger mt-3">{error ?? `Network "${name}" not found`}</div>
      </>
    )
  }

  const config = network.config ?? {}
  const usedBy = (network.used_by ?? []).map(instanceName)
  const running = network.status === 'Running'
  const canDelete = network.managed && network.name !== 'default' && network.type !== 'bridged'
  const extraConfig = Object.keys(config).filter((key) => !(key in CONFIG_LABELS))

  return (
    <>
      <Link to="/networks" className="text-decoration-none small">
        <i className="bi bi-arrow-left me-1" />
        Networks
      </Link>

      <div className="d-flex flex-wrap align-items-center justify-content-between gap-2 mt-2 mb-4">
        <div className="d-flex align-items-center gap-3">
          <h4 className="mb-0 fw-semibold">{network.name}</h4>
          <StatusBadge status={network.status || 'Unknown'} />
        </div>
        <div className="d-flex flex-wrap gap-2 align-items-center">
          {busy && <Spinner size="sm" />}
          {network.managed && network.status === 'Stopped' && (
            <button className="btn btn-outline-success btn-sm" disabled={busy} onClick={() => changeState('start')}>
              <i className="bi bi-play-fill me-1" />
              Start
            </button>
          )}
          {network.managed && running && (
            <button
              className="btn btn-outline-danger btn-sm"
              title={activeInstances(network) > 0 ? `Used by ${activeInstances(network)} running instance(s): stop them first` : 'Stop network'}
              disabled={busy || activeInstances(network) > 0}
              onClick={() => changeState('stop')}
            >
              <i className="bi bi-stop-fill me-1" />
              Stop
            </button>
          )}
          {canEditNetwork(network) && (
            <button className="btn btn-outline-secondary btn-sm" disabled={busy} onClick={() => openModal(NETWORK_MODAL_ID)}>
              <i className="bi bi-pencil me-1" />
              Edit
            </button>
          )}
          {canDelete && (
            <button
              className="btn btn-outline-secondary btn-sm"
              disabled={busy || running}
              title={running ? 'Stop the network before deleting it' : 'Delete network'}
              onClick={() => openModal('confirmDeleteNetwork')}
            >
              <i className="bi bi-trash me-1" />
              Delete
            </button>
          )}
        </div>
      </div>

      {error && (
        <div className="alert alert-danger alert-dismissible">
          {error}
          <button className="btn-close" onClick={() => setError(null)} />
        </div>
      )}

      <div className="row g-4">
        <div className="col-lg-7">
          <div className="card border-0 shadow-sm">
            <div className="card-header bg-transparent fw-semibold">Configuration</div>
            <table className="table mb-0">
              <tbody>
                <Row label="Type">{TYPE_LABELS[network.type] ?? network.type}</Row>
                {network.description && <Row label="Description">{network.description}</Row>}
                <Row label="Managed">
                  {network.managed ? <i className="bi bi-check-circle text-success" /> : <i className="bi bi-dash text-muted" />}
                </Row>
                {Object.keys(CONFIG_LABELS)
                  .filter((key) => key in config && key !== 'caker.active_instances')
                  .map((key) => (
                    <Row key={key} label={CONFIG_LABELS[key]}>
                      {key === 'caker.dns' ? (config[key] === 'true' ? 'Enabled' : 'Disabled') : <span className="font-monospace">{config[key]}</span>}
                    </Row>
                  ))}
                {extraConfig.map((key) => (
                  <Row key={key} label={key}>
                    <span className="font-monospace">{config[key]}</span>
                  </Row>
                ))}
              </tbody>
            </table>
          </div>
        </div>

        <div className="col-lg-5">
          <div className="card border-0 shadow-sm">
            <div className="card-header bg-transparent fw-semibold">
              Used by <span className="text-muted fw-normal">({usedBy.length})</span>
            </div>
            {usedBy.length === 0 ? (
              <div className="card-body text-muted">No instance uses this network.</div>
            ) : (
              <ul className="list-group list-group-flush">
                {usedBy.map((instance) => (
                  <li key={instance} className="list-group-item">
                    <Link to={`/instances/${encodeURIComponent(instance)}`} className="text-decoration-none">
                      <i className="bi bi-hdd me-2" />
                      {instance}
                    </Link>
                  </li>
                ))}
              </ul>
            )}
          </div>
        </div>
      </div>

      <ConfirmDialog
        id="confirmDeleteNetwork"
        title="Delete Network"
        message={`Are you sure you want to delete network "${network.name}"? This cannot be undone.`}
        onConfirm={doDelete}
      />

      <NetworkModal network={network} onSaved={refresh} />
    </>
  )
}
