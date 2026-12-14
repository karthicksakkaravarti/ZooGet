export class PaymentFault extends Error {
  readonly httpStatus: number;
  readonly code: string;

  constructor(httpStatus: number, code: string) {
    super(code);
    this.httpStatus = httpStatus;
    this.code = code;
  }
}

export const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
export const zooGetStagingOrigin = 'https://ylmsejecbgavymaqscjt.supabase.co';

export function record(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new PaymentFault(400, 'invalid_request');
  return value as Record<string, unknown>;
}

export async function readBody(request: Request, maxBytes: number): Promise<Uint8Array<ArrayBuffer>> {
  if (Number(request.headers.get('content-length')) > maxBytes) throw new PaymentFault(413, 'invalid_request');
  const reader = request.body?.getReader();
  if (!reader) throw new PaymentFault(400, 'invalid_request');

  const bytes = new Uint8Array(maxBytes);
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) return bytes.subarray(0, size);
      if (size + value.length > maxBytes) {
        void reader.cancel().catch(() => undefined);
        throw new PaymentFault(413, 'invalid_request');
      }
      bytes.set(value, size);
      size += value.length;
    }
  } finally {
    reader.releaseLock();
  }
}

export function parseJson(bytes: Uint8Array<ArrayBuffer>): Record<string, unknown> {
  try {
    return record(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)));
  } catch {
    throw new PaymentFault(400, 'invalid_request');
  }
}

export async function fetchJson(fetcher: typeof fetch, url: string, init: RequestInit) {
  try {
    const response = await fetcher(url, { ...init, signal: AbortSignal.timeout(5_000) });
    const data: unknown = await response.json().catch(() => null);
    return { response, data };
  } catch {
    throw new PaymentFault(503, 'payment_pending');
  }
}

export async function signedInPaymentUser(
  fetcher: typeof fetch, databaseUrl: string, anonKey: string, request: Request
) {
  const authorization = request.headers.get('authorization');
  if (!authorization || !/^Bearer [^\s]+$/i.test(authorization)) {
    throw new PaymentFault(401, 'unauthorized');
  }
  const { response, data } = await fetchJson(fetcher, `${databaseUrl}/auth/v1/user`, {
    headers: { apikey: anonKey, Authorization: authorization }, redirect: 'error'
  });
  if (response.status >= 500) throw new PaymentFault(503, 'payment_pending');
  if (!response.ok) throw new PaymentFault(401, 'unauthorized');
  const id = data && typeof data === 'object' && !Array.isArray(data)
    ? (data as Record<string, unknown>).id : undefined;
  if (typeof id !== 'string' || !uuid.test(id)) throw new PaymentFault(401, 'unauthorized');
  return id;
}

export async function signedInPilotStaffUser(
  fetcher: typeof fetch, databaseUrl: string, anonKey: string, request: Request
) {
  const authorization = request.headers.get('authorization') ?? '';
  const token = /^Bearer [A-Za-z0-9_-]+\.([A-Za-z0-9_-]+)\.[A-Za-z0-9_-]+$/i.exec(authorization);
  if (!token) throw new PaymentFault(401, 'unauthorized');

  // Read claims only after Auth verifies this exact bearer and returns its user.
  const userId = await signedInPaymentUser(fetcher, databaseUrl, anonKey, request);
  let claims: Record<string, unknown>;
  try {
    const binary = atob(token[1].replaceAll('-', '+').replaceAll('_', '/'));
    const payload = new TextDecoder('utf-8', { fatal: true }).decode(Uint8Array.from(binary, char => char.charCodeAt(0)));
    claims = record(JSON.parse(payload));
  } catch {
    throw new PaymentFault(401, 'unauthorized');
  }

  const { sub, role, iss, session_id, aal } = claims;
  if (sub !== userId || role !== 'authenticated' || iss !== `${databaseUrl}/auth/v1` ||
      typeof session_id !== 'string' || !uuid.test(session_id)) {
    throw new PaymentFault(401, 'unauthorized');
  }
  if (aal !== 'aal2') throw new PaymentFault(403, 'mfa_required');
  return userId;
}

export function json(value: unknown, status = 200, headers: HeadersInit = {}) {
  const responseHeaders = new Headers(headers);
  responseHeaders.set('cache-control', 'no-store');
  return Response.json(value, { status, headers: responseHeaders });
}

export function failure(error: unknown, headers?: HeadersInit) {
  if (error instanceof PaymentFault) return json({ code: error.code }, error.httpStatus, headers);
  return json({ code: 'payment_pending' }, 503, headers);
}
