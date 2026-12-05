import { useEffect, useMemo, useState } from 'react';
import { buildPkcs12, generateP12Password, parseCakercert, pkcs12Filename } from '../utils/cakercert';

interface Props {
  /** The text of a `<name>.cakercert`: certificate, private key and CA in one PEM. */
  cakercert: string
}

/**
 * Turns a `.cakercert` into what a browser can use: a `.p12` to import into the browser or OS keystore (with a generated password,
 * because the macOS keychain refuses an empty one). Everything happens in the page; nothing is sent anywhere.
 */
export function CakercertDownload({ cakercert }: Props) {
  const parsed = useMemo(() => {
    try {
      return { value: parseCakercert(cakercert), error: null as string | null }
    } catch (e) {
      return { value: null, error: e instanceof Error ? e.message : String(e) }
    }
  }, [cakercert])
  const [password] = useState(() => generateP12Password())
  const [urls, setUrls] = useState<{ p12: string; cakercert: string } | null>(null)

  useEffect(() => {
    if (!parsed.value) return
    const p12 = URL.createObjectURL(buildPkcs12(parsed.value, password))
    const raw = URL.createObjectURL(new Blob([cakercert], { type: 'application/x-pem-file' }))

    setUrls({ p12, cakercert: raw })

    return () => {
      URL.revokeObjectURL(p12)
      URL.revokeObjectURL(raw)
    }
  }, [parsed, password, cakercert])

  if (parsed.error || !parsed.value) {
    return <div className="alert alert-danger py-2">{parsed.error}</div>
  }

  const name = parsed.value.name

  return (
    <div>
      <div className="alert alert-success d-flex align-items-start gap-2 py-2">
        <i className="bi bi-check-circle-fill mt-1" />
        <div>
          Certificate <strong>{name}</strong> is ready.
          <div className="small font-monospace text-break">SHA-256: {parsed.value.fingerprint}</div>
        </div>
      </div>

      <div className="card mb-3 border-0 bg-light">
        <div className="card-body">
          <h6 className="card-title mb-1">
            <span className="badge bg-primary rounded-circle me-2">1</span>
            Download &amp; import in your browser
          </h6>
          <p className="small text-muted mb-2">
            Import the <code>.p12</code> into your browser or OS keychain with this password:{' '}
            <code className="user-select-all fs-6">{password}</code>
            <br />
            macOS: double-click the file. Firefox: Settings → Privacy → Certificates → Import.
          </p>
          {urls && (
            <a href={urls.p12} download={pkcs12Filename(name)} className="btn btn-primary">
              <i className="bi bi-download me-2" />
              Download {pkcs12Filename(name)}
            </a>
          )}
        </div>
      </div>

      <div className="card mb-3 border-0 bg-light">
        <div className="card-body">
          <h6 className="card-title mb-1">
            <span className="badge bg-primary rounded-circle me-2">2</span>
            Reload and connect
          </h6>
          <p className="small text-muted mb-3">
            Restart the browser or open a new private window: it offers the certificate when the server asks for one.
          </p>
          <button onClick={() => window.location.reload()} className="btn btn-sm btn-outline-primary">
            <i className="bi bi-arrow-clockwise me-1" />
            Reload page
          </button>
        </div>
      </div>

      {urls && (
        <p className="small text-muted mb-0">
          The same file works for <code>cakectl --connect &lt;address&gt; --cakercert {name}.cakercert</code> and imports in the Caker apps:{' '}
          <a href={urls.cakercert} download={`${name}.cakercert`}>
            download {name}.cakercert
          </a>
        </p>
      )}
    </div>
  )
}
