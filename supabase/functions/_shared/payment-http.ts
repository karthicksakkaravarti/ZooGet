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

export function json(value: unknown, status = 200, headers: HeadersInit = {}) {
  const responseHeaders = new Headers(headers);
  responseHeaders.set('cache-control', 'no-store');
  return Response.json(value, { status, headers: responseHeaders });
}

export function failure(error: unknown, headers?: HeadersInit) {
  if (error instanceof PaymentFault) return json({ code: error.code }, error.httpStatus, headers);
  return json({ code: 'payment_pending' }, 503, headers);
}
