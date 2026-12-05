import { useCallback, useEffect, useState } from 'react';
import { deleteNetwork, listNetworks, setNetworkState } from '../api/networks';
import { ConfirmDialog, openModal } from '../components/ConfirmDialog';
import { PageHeader } from '../components/PageHeader';
import { PageSpinner, Spinner } from '../components/Spinner';
import { StatusBadge } from '../components/StatusBadge';
import type { LXDNetwork } from '../types/lxd';
import { CreateNetworkModal } from './CreateNetworkModal';

export function NetworksPage() {
  const [networks, setNetworks] = useState<LXDNetwork[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState<string | null>(null)
  const [selected, setSelected] = useState<LXDNetwork | null>(null)

  // Only the first load replaces the page by a spinner: the "New Network" dialog lives in the page and must stay mounted.
  const refresh = useCallback(() => {
    listNetworks()
      .then((r) => setNetworks((r.data.metadata ?? []).filter((net) => net.name !== 'imds')))
      .catch((e) => setError(String(e)))
      .finally(() => setLoading(false))
  }, [])

  useEffect(() => { refresh() }, [refresh])

  const changeState = async (name: string, action: 'start' | 'stop') => {
    setBusy(name)
    setError(null)
    try {
      await setNetworkState(name, action)
    } catch (e) {
      const err = e as { response?: { data?: { error?: string } } }
      setError(err?.response?.data?.error || String(e))
    } finally {
      setBusy(null)
      refresh()
    }
  }

  const doDelete = async () => {
    if (!selected) return
    const name = selected.name
    setBusy(name)
    setError(null)
    try {
      await deleteNetwork(name)
    } catch (e) {
      const err = e as { response?: { data?: { error?: string } } }
      setError(err?.response?.data?.error || String(e))
    } finally {
      setBusy(null)
      setSelected(null)
      refresh()
    }
  }

  if (loading) return <PageSpinner />

  return (
    <>
      <PageHeader
        title="Networks"
        subtitle={`${networks.length} network${networks.length !== 1 ? 's' : ''}`}
        actions={
          <>
            <button className="btn btn-primary btn-sm me-2" onClick={() => openModal('createNetworkModal')}>
              <i className="bi bi-plus-lg me-1" />
              New Network
            </button>
            <button className="btn btn-outline-secondary btn-sm" onClick={refresh}>
              <i className="bi bi-arrow-clockwise me-1" />
              Refresh
            </button>
          </>
        }
      />

      {error && (
        <div className="alert alert-danger alert-dismissible">
          {error}
          <button className="btn-close" onClick={() => setError(null)} />
        </div>
      )}

      <div className="card border-0 shadow-sm">
        <div className="table-responsive">
          <table className="table table-hover mb-0 align-middle">
            <thead className="table-light">
              <tr>
                <th>Name</th>
                <th>Type</th>
                <th>Status</th>
                <th>Managed</th>
                <th>Used by</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {networks.length === 0 && (
                <tr>
                  <td colSpan={6} className="text-center text-muted py-4">
                    No networks found
                  </td>
                </tr>
              )}
              {networks.map((net) => (
                <tr key={net.name}>
                  <td className="fw-medium">{net.name}</td>
                  <td>
                    <span className="badge bg-light text-dark border">{net.type}</span>
                  </td>
                  <td>
                    <StatusBadge status={net.status || 'Unknown'} />
                  </td>
                  <td>
                    {net.managed ? (
                      <i className="bi bi-check-circle text-success" />
                    ) : (
                      <i className="bi bi-dash text-muted" />
                    )}
                  </td>
                  <td>
                    <small className="text-muted">
                      {(net.used_by ?? []).length} instance
                      {(net.used_by ?? []).length !== 1 ? 's' : ''}
                    </small>
                  </td>
                  <td className="text-end text-nowrap">
                    {net.managed && busy === net.name && <Spinner size="sm" />}
                    {net.managed && busy !== net.name && net.status === 'Stopped' && (
                      <button
                        className="btn btn-outline-success btn-sm"
                        disabled={busy !== null}
                        onClick={() => changeState(net.name, 'start')}
                      >
                        <i className="bi bi-play-fill me-1" />
                        Start
                      </button>
                    )}
                    {net.managed && busy !== net.name && net.status === 'Running' && (
                      <button
                        className="btn btn-outline-danger btn-sm"
                        disabled={busy !== null}
                        onClick={() => changeState(net.name, 'stop')}
                      >
                        <i className="bi bi-stop-fill me-1" />
                        Stop
                      </button>
                    )}
                    {net.managed && net.name !== 'default' && net.type !== 'bridged' && busy !== net.name && (
                      <button
                        className="btn btn-outline-secondary btn-sm ms-2"
                        title={net.status === 'Running' ? 'Stop the network before deleting it' : 'Delete network'}
                        disabled={busy !== null || net.status === 'Running'}
                        onClick={() => {
                          setSelected(net)
                          openModal('confirmDeleteNetwork')
                        }}
                      >
                        <i className="bi bi-trash" />
                      </button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      <ConfirmDialog
        id="confirmDeleteNetwork"
        title="Delete Network"
        message={`Are you sure you want to delete network "${selected?.name}"? This cannot be undone.`}
        onConfirm={doDelete}
      />

      <CreateNetworkModal onCreated={refresh} />
    </>
  )
}
