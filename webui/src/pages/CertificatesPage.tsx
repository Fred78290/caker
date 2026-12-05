import { useCallback, useEffect, useState } from 'react';
import { deleteCertificate, listCertificates } from '../api/auth';
import { createClientCertificate, deleteClientCertificate, listClientCertificates } from '../api/clientCertificates';
import { getServerInfo } from '../api/server';
import { CakercertDownload } from '../components/CakercertDownload';
import { defaultCertificateName } from '../utils/cakercert';
import { ConfirmDialog, openModal } from '../components/ConfirmDialog';
import { PageHeader } from '../components/PageHeader';
import { PageSpinner } from '../components/Spinner';
import type { CakerClientCertificate, LXDCertificate } from '../types/lxd';

export function CertificatesPage() {
  const [certs, setCerts] = useState<LXDCertificate[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [selected, setSelected] = useState<LXDCertificate | null>(null)

  const refresh = useCallback(() => {
    setLoading(true)
    listCertificates()
      .then((r) => setCerts(r.data.metadata ?? []))
      .catch((e) => setError(String(e)))
      .finally(() => setLoading(false))
  }, [])

  useEffect(() => { refresh() }, [refresh])

  const doDelete = async () => {
    if (!selected) return
    try {
      await deleteCertificate(selected.fingerprint)
      refresh()
    } catch (e) {
      setError(String(e))
    } finally {
      setSelected(null)
    }
  }

  if (loading) return <PageSpinner />

  return (
    <>
      <PageHeader
        title="Certificates"
        subtitle={`${certs.length} certificate${certs.length !== 1 ? 's' : ''}`}
        actions={
          <button className="btn btn-outline-secondary btn-sm" onClick={refresh}>
            <i className="bi bi-arrow-clockwise me-1" />
            Refresh
          </button>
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
                <th>Fingerprint</th>
                <th>Type</th>
                <th>Restricted</th>
                <th>Projects</th>
                <th className="text-end">Actions</th>
              </tr>
            </thead>
            <tbody>
              {certs.length === 0 && (
                <tr>
                  <td colSpan={6} className="text-center text-muted py-4">
                    No certificates found
                  </td>
                </tr>
              )}
              {certs.map((cert) => (
                <tr key={cert.fingerprint}>
                  <td className="fw-medium">{cert.name || '—'}</td>
                  <td>
                    <code className="small">{cert.fingerprint.slice(0, 16)}</code>
                  </td>
                  <td>
                    <span className="badge bg-light text-dark border">
                      {cert.type}
                    </span>
                  </td>
                  <td>
                    {cert.restricted ? (
                      <i className="bi bi-lock-fill text-warning" />
                    ) : (
                      <i className="bi bi-unlock text-muted" />
                    )}
                  </td>
                  <td>
                    <small className="text-muted">
                      {(cert.projects ?? []).join(', ') || 'all'}
                    </small>
                  </td>
                  <td className="text-end">
                    <button
                      className="btn btn-sm btn-outline-danger"
                      onClick={() => {
                        setSelected(cert)
                        openModal('confirmDeleteCert')
                      }}
                    >
                      <i className="bi bi-trash" />
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      <CakerCertificatesSection />

      <ConfirmDialog
        id="confirmDeleteCert"
        title="Delete Certificate"
        message={`Are you sure you want to delete certificate "${selected?.name || selected?.fingerprint.slice(0, 16)}"?`}
        onConfirm={doDelete}
      />
    </>
  )
}

/**
 * The certificates issued with caked's own CA (`caked auth create`): the same ones the gRPC service and the REST API accept
 * until they are deleted or expire. Creating one returns the `.cakercert` once; the browser needs it as a `.p12`.
 */
export function CakerCertificatesSection() {
  const [issued, setIssued] = useState<CakerClientCertificate[]>([])
  const [error, setError] = useState<string | null>(null)
  const [name, setName] = useState('')
  const [serviceName, setServiceName] = useState(window.location.hostname)
  const [days, setDays] = useState('365')
  const [creating, setCreating] = useState(false)
  const [created, setCreated] = useState<string | null>(null)

  const refresh = useCallback(() => {
    listClientCertificates()
      .then((r) => setIssued(r.data.metadata ?? []))
      .catch((e) => setError(e?.response?.data?.error ?? String(e)))
  }, [])

  useEffect(() => { refresh() }, [refresh])

  // `Caker-<service name>`, the name of the server (its `server_name`), as the default certificate name.
  useEffect(() => {
    getServerInfo().then((r) => setServiceName(r.data.metadata.environment.server_name || window.location.hostname)).catch(() => {})
  }, [])

  const create = async (e: React.FormEvent) => {
    e.preventDefault()
    setError(null)
    setCreating(true)
    try {
      const r = await createClientCertificate(name.trim() || defaultCertificateName(serviceName), Number(days) || undefined)
      setCreated(r.data.metadata.cakercert)
      setName('')
      refresh()
    } catch (err: any) {
      setError(err?.response?.data?.error ?? String(err))
    } finally {
      setCreating(false)
    }
  }

  const remove = async (cert: CakerClientCertificate) => {
    try {
      await deleteClientCertificate(cert.fingerprint)
      refresh()
    } catch (err: any) {
      setError(err?.response?.data?.error ?? String(err))
    }
  }

  return (
    <div className="card border-0 shadow-sm mt-4">
      <div className="card-header bg-white">
        <h6 className="mb-0">caked client certificates</h6>
        <small className="text-muted">
          Signed by caked's CA, accepted by the gRPC service (<code>cakectl --cakercert</code>) and this API until deleted or expired.
        </small>
      </div>
      <div className="card-body">
        {error && (
          <div className="alert alert-danger alert-dismissible py-2">
            {error}
            <button className="btn-close" onClick={() => setError(null)} />
          </div>
        )}

        <form className="row g-2 align-items-end mb-3" onSubmit={create}>
          <div className="col-sm-5">
            <label htmlFor="caked-cert-name" className="form-label small mb-1">Name</label>
            <input id="caked-cert-name" className="form-control form-control-sm" placeholder={defaultCertificateName(serviceName)} value={name} onChange={(e) => setName(e.target.value)} />
          </div>
          <div className="col-sm-3">
            <label htmlFor="caked-cert-days" className="form-label small mb-1">Valid (days)</label>
            <input id="caked-cert-days" type="number" min={1} max={3650} className="form-control form-control-sm" value={days} onChange={(e) => setDays(e.target.value)} />
          </div>
          <div className="col-sm-4">
            <button type="submit" className="btn btn-primary btn-sm w-100" disabled={creating}>
              <i className="bi bi-shield-plus me-1" />
              {creating ? 'Creating…' : 'Create certificate'}
            </button>
          </div>
        </form>

        {created && (
          <div className="border rounded p-3 mb-3">
            <CakercertDownload key={created} cakercert={created} />
            <p className="small text-warning mb-0 mt-2">
              <i className="bi bi-exclamation-triangle me-1" />
              The private key is shown once: caked doesn't keep it.
            </p>
          </div>
        )}

        <div className="table-responsive">
          <table className="table table-sm mb-0 align-middle">
            <thead className="table-light">
              <tr><th>Name</th><th>Fingerprint</th><th>Expires</th><th>Status</th><th className="text-end">Actions</th></tr>
            </thead>
            <tbody>
              {issued.length === 0 && (
                <tr><td colSpan={5} className="text-center text-muted py-3">No caked client certificate</td></tr>
              )}
              {issued.map((c) => (
                <tr key={c.fingerprint}>
                  <td className="fw-medium">{c.name}</td>
                  <td><code className="small">{c.fingerprint.slice(0, 16)}</code></td>
                  <td>{new Date(c.expires).toLocaleDateString()}</td>
                  <td>
                    <span className={`badge ${c.expired ? 'bg-danger' : 'bg-success'}`}>{c.expired ? 'expired' : 'valid'}</span>
                  </td>
                  <td className="text-end">
                    <button className="btn btn-sm btn-outline-danger" title="Delete (revokes it)" onClick={() => remove(c)}>
                      <i className="bi bi-trash" />
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  )
}
