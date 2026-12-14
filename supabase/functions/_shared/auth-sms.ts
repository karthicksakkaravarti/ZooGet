import { json, PaymentFault, readBody, record, uuid, zooGetStagingOrigin } from './payment-http.ts';

const msg91FlowUrl = 'https://control.msg91.com/api/v5/flow';
const reservedVariables = ['mobiles', '__proto__', 'constructor', 'prototype'];

type SmsConfig = {
  databaseUrl: string;
  serviceKey: string;
  hookSecret: string;
  msg91Key: string;
  templateId: string;
  otpVariable: string;
};
type Verify = (secret: string, payload: string, headers: Record<string, string>) => unknown;
type SmsOutcome = 'provider_accepted' | 'provider_rejected' | 'provider_rate_limited'
  | 'provider_unavailable' | 'receipt_unavailable';

function getServiceKey(get: (key: string) => string | undefined) {
  const keys = get('SUPABASE_SECRET_KEYS');
  if (keys) {
    try {
      const key = record(JSON.parse(keys)).default;
      if (typeof key === 'string' && /^sb_secret_[A-Za-z0-9_-]+$/.test(key)) return key;
    } catch {
      // Older deployments can use the injected legacy service-role JWT.
    }
  }
  return get('SUPABASE_SERVICE_ROLE_KEY');
}

export function authSmsConfig(get: (key: string) => string | undefined): SmsConfig | undefined {
  const databaseUrl = get('SUPABASE_URL');
  const serviceKey = getServiceKey(get);
  const hookSecret = get('ZOOGET_AUTH_SMS_HOOK_SECRET');
  const msg91Key = get('MSG91_AUTH_KEY');
  const templateId = get('MSG91_AUTH_SMS_TEMPLATE_ID');
  const otpVariable = get('MSG91_AUTH_SMS_OTP_VARIABLE');
  if (get('ZOOGET_ENABLE_MSG91_AUTH_SMS') !== '1' || !databaseUrl
    || databaseUrl !== get('ZOOGET_MSG91_AUTH_PROJECT_URL') || databaseUrl === zooGetStagingOrigin
    || !/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(databaseUrl)
    || !serviceKey || !/^[\x21-\x7e]+$/.test(serviceKey)
    || !hookSecret || !/^v1,whsec_[A-Za-z0-9+/]{43}=$/.test(hookSecret)
    || !msg91Key || !/^[\x21-\x7e]+$/.test(msg91Key)
    || !templateId || !/^[A-Fa-f0-9]{24}$/.test(templateId)
    || !otpVariable || !/^[A-Za-z_][A-Za-z0-9_]{0,63}$/.test(otpVariable)
    || reservedVariables.includes(otpVariable.toLowerCase())) return undefined;

  return { databaseUrl, serviceKey, hookSecret: hookSecret.slice('v1,'.length), msg91Key, templateId, otpVariable };
}

function hookError(status: number, headers?: HeadersInit) {
  const message = status === 503 ? 'SMS delivery unavailable.' : 'Invalid SMS hook request.';
  return json({ error: { http_code: status, message } }, status, headers);
}

export function sendSmsHandler(
  config: SmsConfig | undefined,
  verify: Verify,
  fetcher: typeof fetch = fetch,
  measure: (outcome: SmsOutcome) => void = () => undefined,
) {
  return async function sendSms(request: Request): Promise<Response> {
    if (request.method !== 'POST') return hookError(405, { allow: 'POST' });
    if (!config) return hookError(503);

    const eventId = request.headers.get('webhook-id');
    const timestamp = request.headers.get('webhook-timestamp');
    const signature = request.headers.get('webhook-signature');
    if (!eventId || !/^[A-Za-z0-9_-]{1,128}$/.test(eventId)
      || !timestamp || !/^\d{1,12}$/.test(timestamp) || !signature) return hookError(401);

    let body: Uint8Array<ArrayBuffer>;
    try {
      body = await readBody(request, 20 * 1024);
    } catch (error) {
      return hookError(error instanceof PaymentFault ? error.httpStatus : 400);
    }

    let payload: unknown;
    try {
      const raw = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(body);
      payload = verify(config.hookSecret, raw, {
        'webhook-id': eventId,
        'webhook-timestamp': timestamp,
        'webhook-signature': signature,
      });
    } catch {
      return hookError(401);
    }

    let phone: unknown;
    let otp: unknown;
    let deliveryId = eventId;
    try {
      const hook = record(payload);
      const sms = record(hook.sms);
      phone = 'phone' in sms ? sms.phone : record(hook.user).phone;
      otp = sms.otp;
      if (hook.metadata !== undefined) {
        const metadata = record(hook.metadata);
        if ((metadata.name !== undefined && metadata.name !== 'send-sms')
          || typeof metadata.uuid !== 'string' || !uuid.test(metadata.uuid)) return hookError(400);
        // GoTrue can change the transport ID when retrying the same Auth action.
        deliveryId = metadata.uuid.toLowerCase();
      }
    } catch {
      return hookError(400);
    }
    if (typeof phone !== 'string' || !/^\+?91[6-9]\d{9}$/.test(phone)
      || typeof otp !== 'string' || !/^\d{6}$/.test(otp)) return hookError(400);

    const deadline = AbortSignal.timeout(4_300);
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(deliveryId));
    const eventHash = Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, '0')).join('');
    const { databaseUrl, serviceKey } = config;
    const databaseHeaders = { apikey: serviceKey, 'content-type': 'application/json' };
    const headers = serviceKey.startsWith('sb_secret_')
      ? databaseHeaders : { ...databaseHeaders, authorization: `Bearer ${serviceKey}` };

    async function receiptCall(action: 'claim' | 'finish', fields: Record<string, unknown> = {}) {
      const response = await fetcher(`${databaseUrl}/rest/v1/rpc/${action}_auth_sms_delivery_v1`, {
        method: 'POST',
        headers,
        body: JSON.stringify({ p_event_hash: eventHash, ...fields }),
        redirect: 'error',
        signal: AbortSignal.any([deadline, AbortSignal.timeout(950)]),
      });
      if (!response.ok) throw new Error('SMS delivery receipt unavailable');
      return await response.json() as unknown;
    }

    try {
      const claim = await receiptCall('claim');
      if (claim === 'sent') return json({});
      if (claim !== 'claimed') return hookError(503);
    } catch {
      return hookError(503);
    }

    let outcome: SmsOutcome;
    try {
      const response = await fetcher(msg91FlowUrl, {
        method: 'POST',
        headers: { authkey: config.msg91Key, 'content-type': 'application/json', accept: 'application/json' },
        body: JSON.stringify({
          template_id: config.templateId,
          recipients: [{ mobiles: phone.replace(/^\+/, ''), [config.otpVariable]: otp }],
        }),
        redirect: 'error',
        signal: AbortSignal.any([deadline, AbortSignal.timeout(2_250)]),
      });
      if (response.status === 429) outcome = 'provider_rate_limited';
      else if (!response.ok) outcome = 'provider_rejected';
      else {
        const data: unknown = await response.json();
        outcome = record(data).type === 'success' ? 'provider_accepted' : 'provider_rejected';
      }
    } catch {
      outcome = 'provider_unavailable';
    }
    measure(outcome);

    const accepted = outcome === 'provider_accepted';
    try {
      if (await receiptCall('finish', { p_sent: accepted }) !== true) measure('receipt_unavailable');
    } catch {
      measure('receipt_unavailable');
    }
    // A lost receipt after acceptance leaves the event claimed so a redelivery cannot send twice.
    return accepted ? json({}) : hookError(503);
  };
}
