import { fetchJson, json, parseJson, PaymentFault, readBody, record, uuid, zooGetStagingOrigin } from './payment-http.ts';
import { supabasePublishableKey, supabaseServiceRoleKey } from './supabase-api-keys.ts';

const stagingWebOrigin = 'https://zoo-get.vercel.app';
const supabaseOrigin = /^https:\/\/[a-z0-9]{20}\.supabase\.co$/;
const phoneNumber = /^\+91[6-9][0-9]{9}$/;
const accessTokenPattern = /^[A-Za-z0-9_-]+\.([A-Za-z0-9_-]+)\.[A-Za-z0-9_-]+$/;
const timestampPattern = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/;
const otpFreshnessSeconds = 300;

type Config = { databaseUrl: string; webOrigin: string; publishableKey: string; serviceRoleKey: string };
type Receipt = { requestId: string; secret: string };
type DeletionRequest = Receipt & ({ action: 'status' } | { action: 'request'; phone: string; code: string });

function canonicalWebOrigin(value: string | undefined): value is string {
  if (!value || value === stagingWebOrigin) return false;
  try {
    const origin = new URL(value);
    return origin.protocol === 'https:' && origin.origin === value && !origin.port &&
      /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(origin.hostname) &&
      !/\.(?:localhost|internal|local|test|invalid|example)$/.test(origin.hostname);
  } catch {
    return false;
  }
}

export function pilotAccountDeletionConfig(env: (key: string) => string | undefined): Config | null {
  const databaseUrl = env('SUPABASE_URL');
  const webOrigin = env('ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN');
  const publishableKey = supabasePublishableKey(env);
  const serviceRoleKey = supabaseServiceRoleKey(env);
  const headerValue = /^[\x21-\x7e]+$/;
  if (env('ZOOGET_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS') !== '1' || !databaseUrl ||
      databaseUrl !== env('ZOOGET_PILOT_ACCOUNT_DELETION_SUPABASE_URL') || databaseUrl === zooGetStagingOrigin ||
      supabaseOrigin.exec(databaseUrl)?.[0] !== databaseUrl || !canonicalWebOrigin(webOrigin) ||
      !publishableKey || !serviceRoleKey || publishableKey === serviceRoleKey ||
      headerValue.exec(publishableKey)?.[0] !== publishableKey || headerValue.exec(serviceRoleKey)?.[0] !== serviceRoleKey) {
    return null;
  }
  return { databaseUrl, webOrigin, publishableKey, serviceRoleKey };
}

function canonicalUuid(value: unknown): value is string {
  return typeof value === 'string' && value.length === 36 && value === value.toLowerCase() && uuid.test(value);
}

function parseRequest(value: Record<string, unknown>): DeletionRequest {
  const { action, request_id, receipt_secret, phone, code } = value;
  const fields = Object.keys(value).length;
  if (!canonicalUuid(request_id) || typeof receipt_secret !== 'string' || !/^[a-f0-9]{64}$/.test(receipt_secret) ||
      receipt_secret.length !== 64) throw new PaymentFault(400, 'invalid_request');
  const receipt = { requestId: request_id, secret: receipt_secret };
  if (action === 'status' && fields === 3) return { ...receipt, action };
  if (action === 'request' && fields === 5 && typeof phone === 'string' && phone.length === 13 && phoneNumber.test(phone) &&
      typeof code === 'string' && code.length === 6 && /^[0-9]{6}$/.test(code)) return { ...receipt, action, phone, code };
  throw new PaymentFault(400, 'invalid_request');
}

function unavailable() {
  return new PaymentFault(503, 'unavailable');
}

function parseSmsSession(data: unknown, config: Config, phone: string, now: number) {
  const { access_token, user } = record(data);
  const { id, phone: actualPhone } = record(user);
  const proof = typeof access_token === 'string' && access_token.length <= 4096
    ? accessTokenPattern.exec(access_token) : null;
  if (!proof || proof[0] !== access_token || !canonicalUuid(id) ||
      (actualPhone !== phone && actualPhone !== phone.slice(1))) throw unavailable();

  const binary = atob(proof[1].replaceAll('-', '+').replaceAll('_', '/'));
  const payload = new TextDecoder('utf-8', { fatal: true }).decode(Uint8Array.from(binary, char => char.charCodeAt(0)));
  const claims = record(JSON.parse(payload));
  const { sub, session_id, role, iss, amr } = claims;
  if (sub !== id || !canonicalUuid(session_id) || role !== 'authenticated' || iss !== `${config.databaseUrl}/auth/v1`) {
    throw unavailable();
  }
  const recentOtp = Array.isArray(amr) && amr.some(entry => {
    if (!entry || typeof entry !== 'object') return false;
    const { method, timestamp } = entry;
    return method === 'otp' && typeof timestamp === 'number' && Number.isSafeInteger(timestamp) &&
      timestamp >= now - otpFreshnessSeconds && timestamp <= now + 5;
  });
  if (!recentOtp) throw new PaymentFault(403, 'recent_sign_in_required');
  return { userId: id, sessionId: session_id };
}

async function useFreshSmsSession<T>(
  config: Config, input: Extract<DeletionRequest, { action: 'request' }>, fetcher: typeof fetch, now: () => number,
  run: (session: ReturnType<typeof parseSmsSession>) => Promise<T>
) {
  // Verifying the SMS code here avoids trusting a generic OTP claim from a caller's email or existing session.
  const { response, data } = await fetchJson(fetcher, `${config.databaseUrl}/auth/v1/verify`, {
    method: 'POST', redirect: 'error',
    headers: { apikey: config.publishableKey, 'Content-Type': 'application/json', 'X-Supabase-API-Version': '2024-01-01' },
    body: JSON.stringify({ type: 'sms', phone: input.phone, token: input.code })
  });
  if (response.status === 429) throw new PaymentFault(429, 'verification_rate_limited');
  if ([400, 401, 403, 422].includes(response.status)) throw new PaymentFault(403, 'verification_failed');
  if (!response.ok) throw unavailable();
  const accessToken = data && typeof data === 'object' ? (data as Record<string, unknown>).access_token : undefined;
  try {
    let session;
    try {
      session = parseSmsSession(data, config, input.phone, Math.floor(now() / 1000));
    } catch (error) {
      if (error instanceof PaymentFault && error.code === 'recent_sign_in_required') throw error;
      throw unavailable();
    }
    return await run(session);
  } finally {
    // This session exists only for verification. Other sessions still need access to existing orders.
    if (typeof accessToken === 'string' && accessToken.length <= 4096 && accessTokenPattern.exec(accessToken)?.[0] === accessToken) {
      await fetchJson(fetcher, `${config.databaseUrl}/auth/v1/logout?scope=local`, {
        method: 'POST', redirect: 'error', headers: { apikey: config.publishableKey, Authorization: `Bearer ${accessToken}` }
      }).catch(() => undefined);
    }
  }
}

const databaseErrors = {
  invalid_request: 400, deletion_unavailable: 503, account_unavailable: 403, recent_sign_in_required: 403,
  request_conflict: 409, already_requested: 409
} as const;

export function pilotAccountDeletionHandler(config: Config | null, fetcher: typeof fetch = fetch, now = Date.now) {
  return async (request: Request) => {
    const headers = new Headers({ Vary: 'Origin' });
    if (!config || config.databaseUrl === zooGetStagingOrigin) return json({ error: 'deletion_unavailable' }, 503, headers);
    if (request.headers.get('origin') !== config.webOrigin) return json({ error: 'account_unavailable' }, 403, headers);
    headers.set('Access-Control-Allow-Origin', config.webOrigin);
    if (request.method === 'OPTIONS') {
      headers.set('Access-Control-Allow-Methods', 'POST, OPTIONS');
      headers.set('Access-Control-Allow-Headers', 'apikey, content-type, x-client-info');
      return new Response(null, { status: 204, headers });
    }
    if (request.method !== 'POST') {
      headers.set('Allow', 'POST, OPTIONS');
      return json({ error: 'invalid_request' }, 405, headers);
    }
    try {
      const input = parseRequest(parseJson(await readBody(request, 512)));
      const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(input.secret));
      const proof = {
        p_request_id: input.requestId,
        p_receipt_hash: Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('')
      };
      const { databaseUrl, serviceRoleKey: key } = config;
      async function rpc(name: 'request_pilot_account_deletion_v1' | 'pilot_account_deletion_request_status_v1', args: Record<string, unknown>) {
        const { response, data } = await fetchJson(fetcher, `${databaseUrl}/rest/v1/rpc/${name}`, {
          method: 'POST', redirect: 'error',
          headers: { apikey: key, 'Content-Type': 'application/json', ...(!key.startsWith('sb_secret_') && { Authorization: `Bearer ${key}` }) },
          body: JSON.stringify({ ...proof, ...args })
        });
        if (!response.ok) {
          const { code, message } = data && typeof data === 'object' ? data as Record<string, unknown> : {};
          if (code === 'P0001' && typeof message === 'string' && Object.hasOwn(databaseErrors, message)) {
            throw new PaymentFault(databaseErrors[message as keyof typeof databaseErrors], message);
          }
          throw unavailable();
        }
        if (!Array.isArray(data) || data.length !== 1) {
          if (Array.isArray(data) && data.length === 0 && input.action === 'status') {
            throw new PaymentFault(404, 'receipt_unavailable');
          }
          throw unavailable();
        }
        const { status, requested_at } = record(data[0]);
        const isReviewStatus = input.action === 'status' && (status === 'under_review' || status === 'ready_for_erasure');
        if ((status !== 'requested' && !isReviewStatus) || typeof requested_at !== 'string' ||
            timestampPattern.exec(requested_at)?.[0] !== requested_at || !Number.isFinite(Date.parse(requested_at))) throw unavailable();
        return json({ status, requested_at }, 200, headers);
      }

      if (input.action === 'status') return await rpc('pilot_account_deletion_request_status_v1', {});
      return await useFreshSmsSession(config, input, fetcher, now, session => rpc('request_pilot_account_deletion_v1', {
        p_user_id: session.userId, p_session_id: session.sessionId, p_phone: input.phone
      }));
    } catch (error) {
      const fault = error instanceof PaymentFault && error.code !== 'payment_pending' ? error : unavailable();
      return json({ error: fault.code }, fault.httpStatus, headers);
    }
  };
}
