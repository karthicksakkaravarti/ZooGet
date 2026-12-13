import { fetchJson, json, parseJson, PaymentFault, readBody, uuid, zooGetStagingOrigin } from './payment-http.ts';

const webOrigin = 'https://zoo-get.vercel.app';
const receiptPattern = /^[0-9a-f]{64}$/;
const passwordFreshnessSeconds = 300;

type Config = { anonKey: string; serviceRoleKey: string };

export function accountDeletionConfig(env: (key: string) => string | undefined): Config | null {
  const anonKey = env('SUPABASE_ANON_KEY')?.trim();
  const serviceRoleKey = env('SUPABASE_SERVICE_ROLE_KEY')?.trim();
  if (env('SUPABASE_URL')?.trim().replace(/\/+$/, '') !== zooGetStagingOrigin ||
      env('ZOOGET_ENABLE_STAGING_ACCOUNT_DELETION') !== '1' || !anonKey || !serviceRoleKey) return null;
  return { anonKey, serviceRoleKey };
}

function object(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

async function recentSession(request: Request, fetcher: typeof fetch, anonKey: string, now: number) {
  const authorization = request.headers.get('authorization') ?? '';
  const token = /^Bearer ([A-Za-z0-9_-]+\.([A-Za-z0-9_-]+)\.[A-Za-z0-9_-]+)$/i.exec(authorization);
  if (!token || authorization.length > 4096) throw new PaymentFault(401, 'unauthorized');

  // Auth verifies the exact bearer before its claims are used. A refreshed token keeps its original AMR timestamp.
  const identity = await fetchJson(fetcher, `${zooGetStagingOrigin}/auth/v1/user`, {
    headers: { apikey: anonKey, Authorization: authorization }, redirect: 'error'
  });
  if (identity.response.status >= 500 || identity.response.status === 429) throw new PaymentFault(503, 'unavailable');
  const { id } = object(identity.data);
  if (!identity.response.ok || typeof id !== 'string' || !uuid.test(id)) throw new PaymentFault(401, 'unauthorized');

  let claims: Record<string, unknown>;
  try {
    const binary = atob(token[2].replaceAll('-', '+').replaceAll('_', '/'));
    const payload = new TextDecoder('utf-8', { fatal: true }).decode(Uint8Array.from(binary, char => char.charCodeAt(0)));
    claims = object(JSON.parse(payload));
  } catch {
    throw new PaymentFault(401, 'unauthorized');
  }
  const { sub, session_id, amr } = claims;
  if (sub !== id || typeof session_id !== 'string' || !uuid.test(session_id)) {
    throw new PaymentFault(401, 'unauthorized');
  }
  const recentPassword = Array.isArray(amr) && amr.some(entry => {
    const { method, timestamp } = object(entry);
    return method === 'password' && typeof timestamp === 'number' && Number.isSafeInteger(timestamp) &&
      timestamp >= now - passwordFreshnessSeconds && timestamp <= now + 5;
  });
  if (!recentPassword) throw new PaymentFault(403, 'recent_sign_in_required');
  return { id, sessionId: session_id };
}

const rejectedDeletions = {
  account_unavailable: 403,
  recent_sign_in_required: 403,
  account_in_use: 409,
  request_conflict: 409
} as const;

export function accountDeletionHandler(config: Config | null, fetcher: typeof fetch = fetch, now = Date.now) {
  return async (request: Request) => {
    const headers = new Headers({ Vary: 'Origin' });
    if (request.headers.get('origin') !== webOrigin) return json({ error: 'unauthorized' }, 403, headers);
    headers.set('Access-Control-Allow-Origin', webOrigin);
    if (request.method === 'OPTIONS') {
      headers.set('Access-Control-Allow-Methods', 'POST, OPTIONS');
      headers.set('Access-Control-Allow-Headers', 'authorization, apikey, content-type, x-client-info');
      return new Response(null, { status: 204, headers });
    }
    if (request.method !== 'POST') {
      headers.set('Allow', 'POST, OPTIONS');
      return json({ error: 'invalid_request' }, 405, headers);
    }
    if (!config) return json({ error: 'unavailable' }, 503, headers);

    try {
      const body = parseJson(await readBody(request, 512));
      const { action, request_id, receipt_secret } = body;
      if (Object.keys(body).length !== 3 || (action !== 'delete' && action !== 'status') ||
          typeof request_id !== 'string' || !uuid.test(request_id) ||
          typeof receipt_secret !== 'string' || !receiptPattern.test(receipt_secret)) {
        throw new PaymentFault(400, 'invalid_request');
      }
      const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(receipt_secret));
      const receipt = {
        p_request_id: request_id.toLowerCase(),
        p_receipt_hash: Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('')
      };
      const identity = action === 'delete'
        ? await recentSession(request, fetcher, config.anonKey, Math.floor(now() / 1000)) : null;
      const routine = identity ? 'staging_delete_disposable_account_v1' : 'staging_disposable_account_deletion_status_v1';
      const result = await fetchJson(fetcher, `${zooGetStagingOrigin}/rest/v1/rpc/${routine}`, {
        method: 'POST', redirect: 'error',
        headers: { apikey: config.serviceRoleKey, Authorization: `Bearer ${config.serviceRoleKey}`, 'Content-Type': 'application/json' },
        body: JSON.stringify(identity ? { ...receipt, p_user_id: identity.id, p_session_id: identity.sessionId } : receipt)
      });
      if (!result.response.ok) throw new PaymentFault(503, 'unavailable');
      if (identity ? result.data === 'deleted' : result.data === true) return json({ status: 'deleted' }, 200, headers);
      if (!identity && result.data === false) throw new PaymentFault(404, 'receipt_unavailable');
      if (identity && typeof result.data === 'string' && Object.hasOwn(rejectedDeletions, result.data)) {
        throw new PaymentFault(rejectedDeletions[result.data as keyof typeof rejectedDeletions], result.data);
      }
      throw new PaymentFault(503, 'unavailable');
    } catch (error) {
      if (error instanceof PaymentFault && error.httpStatus !== 503) return json({ error: error.code }, error.httpStatus, headers);
      return json({ error: 'unavailable' }, 503, headers);
    }
  };
}
