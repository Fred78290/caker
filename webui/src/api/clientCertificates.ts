import type { CakerClientCertificate, CakerCreatedClientCertificate, LXDResponse } from '../types/lxd';
import client from './client';

// Caker extension, not part of the LXD API: the client certificates `caked auth create` issues with caked's own CA.
// They are accepted by the gRPC service and by this REST API until deleted or expired.
export const listClientCertificates = () =>
  client.get<LXDResponse<CakerClientCertificate[]>>('/1.0/client-certificates')

export const createClientCertificate = (name: string, days?: number) =>
  client.post<LXDResponse<CakerCreatedClientCertificate>>('/1.0/client-certificates', { name, days })

export const deleteClientCertificate = (fingerprint: string) =>
  client.delete<LXDResponse<unknown>>(`/1.0/client-certificates/${fingerprint}`)
