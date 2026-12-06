import forge from 'node-forge';

/**
 * `<name>.cakercert` — what `caked auth create` writes: the client certificate, its private key and the CA in one PEM file.
 * A browser can't use PEM files: it needs a PKCS#12 (.p12) to import into its keystore. caked's certificates use ECDSA P-256 keys,
 * which node-forge can't parse (it only reads RSA), so the certificates and the PKCS#8 key stay opaque DER and only the PKCS#12
 * container is built here, with forge's own PKCS#12 writer fed pre-encoded ASN.1.
 */

export interface CakerCertificate {
  /** Common name of the client certificate. */
  name: string
  /** DER of the client certificate. */
  certificate: string
  /** DER of the CA certificates (any other certificate of the file). */
  authorities: string[]
  /** DER of the private key, PKCS#8. */
  privateKey: string
  /** SHA-256 fingerprint of the client certificate, lowercase hex (the one `auth list` shows). */
  fingerprint: string
}

const { asn1 } = forge

/** The issuer and the subject (DER) and the subject's common name of a certificate, read without interpreting its key. */
function certificateNames(der: string): { issuer: string; subject: string; commonName: string | null } {
  const cert = asn1.fromDer(forge.util.createBuffer(der, 'raw'))
  const tbs = (cert.value as forge.asn1.Asn1[])[0]
  const fields = tbs.value as forge.asn1.Asn1[]
  // [0] version is optional: without it the serial number comes first.
  const offset = fields[0].tagClass === asn1.Class.CONTEXT_SPECIFIC ? 1 : 0
  const issuer = fields[offset + 2]
  const subject = fields[offset + 4]
  let commonName: string | null = null

  for (const rdn of subject.value as forge.asn1.Asn1[]) {
    for (const attribute of rdn.value as forge.asn1.Asn1[]) {
      const [type, value] = attribute.value as forge.asn1.Asn1[]

      if (asn1.derToOid(type.value as string) === '2.5.4.3') {
        commonName = value.value as string
      }
    }
  }

  return {
    issuer: asn1.toDer(issuer).getBytes(),
    subject: asn1.toDer(subject).getBytes(),
    commonName,
  }
}

/** Reads a `.cakercert` (or any PEM text holding one private key and its certificates). Throws a readable error otherwise. */
export function parseCakercert(text: string): CakerCertificate {
  const messages = forge.pem.decode(text)
  const certificates = messages.filter((m) => m.type === 'CERTIFICATE').map((m) => m.body)
  const keys = messages.filter((m) => m.type.endsWith('PRIVATE KEY'))

  if (certificates.length === 0) throw new Error('The file holds no certificate.')
  if (keys.length === 0) throw new Error('The file holds no private key.')
  if (keys.length > 1) throw new Error('The file holds several private keys.')
  if (keys[0].type !== 'PRIVATE KEY') {
    throw new Error(`Unsupported private key format (${keys[0].type}): expected an unencrypted PKCS#8 key.`)
  }

  // The client certificate is the one that isn't self-signed; the others are the CA.
  const described = certificates.map((der) => ({ der, ...certificateNames(der) }))
  const leaves = described.filter((c) => c.issuer !== c.subject)

  if (leaves.length === 0) throw new Error('The file holds no client certificate (only a CA).')

  const leaf = leaves[0]
  const md = forge.md.sha256.create()

  md.update(leaf.der)

  return {
    name: leaf.commonName ?? 'caker-client',
    certificate: leaf.der,
    authorities: described.filter((c) => c !== leaf).map((c) => c.der),
    privateKey: keys[0].body,
    fingerprint: md.digest().toHex(),
  }
}

/**
 * A PKCS#12 (what browsers and keychains import) holding the certificate, its key and the CA. Give it a password: the macOS keychain
 * refuses to import one whose password is empty ("MAC verification failed").
 */
export function buildPkcs12(parsed: CakerCertificate, password: string): Blob {
  const pki = forge.pki as unknown as Record<string, unknown>
  const saved = {
    certificateToAsn1: pki.certificateToAsn1,
    privateKeyToAsn1: pki.privateKeyToAsn1,
    wrapRsaPrivateKey: pki.wrapRsaPrivateKey,
  }

  // forge's writer takes parsed RSA objects; hand it the already encoded ASN.1 through these three hooks instead.
  const certificates = [parsed.certificate, ...parsed.authorities].map((der) => ({ der }))

  pki.certificateToAsn1 = (cert: { der: string }) => asn1.fromDer(forge.util.createBuffer(cert.der, 'raw'))
  pki.privateKeyToAsn1 = () => null
  pki.wrapRsaPrivateKey = () => asn1.fromDer(forge.util.createBuffer(parsed.privateKey, 'raw'))

  try {
    const p12 = forge.pkcs12.toPkcs12Asn1({} as forge.pki.rsa.PrivateKey, certificates as unknown as forge.pki.Certificate[], password, {
      algorithm: '3des',
      friendlyName: parsed.name,
    })
    const raw = asn1.toDer(p12).getBytes()
    const bytes = new Uint8Array(raw.length)

    for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i)

    return new Blob([bytes], { type: 'application/x-pkcs12' })
  } finally {
    Object.assign(pki, saved)
  }
}

export function pkcs12Filename(name: string): string {
  return `${name.replace(/[^a-zA-Z0-9_-]/g, '_')}.p12`
}

/** A short random password for the .p12, easy to type: letters and digits without look-alikes. */
export function generateP12Password(length = 10): string {
  const alphabet = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
  const bytes = new Uint8Array(length)

  crypto.getRandomValues(bytes)

  return Array.from(bytes, (b) => alphabet[b % alphabet.length]).join('')
}

/** `Caker-<service name>`, the default name of a certificate, kept to what caked accepts in a name (letters, digits, `.`, `_`, `-`). */
export function defaultCertificateName(service: string): string {
  const cleaned = service.trim().replace(/[^a-zA-Z0-9._-]+/g, '-').replace(/^[.-]+|-+$/g, '')

  return `Caker-${cleaned || 'client'}`.slice(0, 64)
}
