import { fetchJson, zooGetStagingOrigin } from './payment-http.ts';
import { liveKeyId, type RazorpayConfig } from './razorpay.ts';
import { supabasePublishableKey, supabaseServiceRoleKey } from './supabase-api-keys.ts';

type Environment = (key: string) => string | undefined;

export type PilotPaymentConfig = {
  databaseUrl: string;
  anonKey: string;
  serviceRoleKey: string;
  razorpay: Pick<RazorpayConfig, 'keyId' | 'keySecret'>;
};

export function pilotPaymentProject(env: Environment): Pick<PilotPaymentConfig, 'databaseUrl' | 'serviceRoleKey'> | null {
  const databaseUrl = env('SUPABASE_URL');
  if (!databaseUrl || databaseUrl === zooGetStagingOrigin ||
      databaseUrl !== env('ZOOGET_PILOT_RAZORPAY_SUPABASE_URL') || !/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(databaseUrl)) {
    return null;
  }

  const serviceRoleKey = supabaseServiceRoleKey(env);
  if (!serviceRoleKey || !/^[\x21-\x7e]+$/.test(serviceRoleKey)) return null;
  return { databaseUrl, serviceRoleKey };
}

export function pilotRazorpayConfig(env: Environment): PilotPaymentConfig | null {
  const project = pilotPaymentProject(env);
  const anonKey = supabasePublishableKey(env);
  const keyId = env('RAZORPAY_LIVE_KEY_ID');
  const keySecret = env('RAZORPAY_LIVE_KEY_SECRET');
  const headerValue = /^[\x21-\x7e]+$/;
  if (!project || !anonKey || !headerValue.test(anonKey) || project.serviceRoleKey === anonKey ||
      !keyId || !liveKeyId.test(keyId) || !keySecret || !headerValue.test(keySecret)) {
    return null;
  }
  return { ...project, anonKey, razorpay: { keyId, keySecret } };
}

export function pilotPaymentConfig(env: Environment): PilotPaymentConfig | null {
  return env('ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS') === '1' ? pilotRazorpayConfig(env) : null;
}

export function pilotPaymentRpc(
  config: Pick<PilotPaymentConfig, 'databaseUrl' | 'serviceRoleKey'>, fetcher: typeof fetch,
  name: 'pilot_checkout_payment_attempt_v1' | 'pilot_bind_checkout_payment_v1' |
    'pilot_record_checkout_capture_v1' | 'pilot_receive_razorpay_capture_v1' |
    'pilot_capture_refund_v1' | 'record_pilot_capture_refund_v1' |
    'pilot_order_cancellation_v1' | 'record_pilot_order_refund_v1' |
    'pilot_safety_order_cancellation_v1' | 'pilot_safety_order_cancellation_v2' | 'pilot_safety_order_cancellation_v3' |
    'record_pilot_safety_order_refund_v1' |
    'pilot_safety_order_cancellation_owner_status_v1' |
    'pilot_item_refund_v1' | 'record_pilot_item_refund_v1' |
    'pilot_settlement_access_v1' | 'pilot_settlement_evidence_v1',
  body: Record<string, unknown>
) {
  const { databaseUrl, serviceRoleKey } = config;
  const headers = new Headers({ apikey: serviceRoleKey, 'Content-Type': 'application/json' });
  if (!serviceRoleKey.startsWith('sb_secret_')) headers.set('Authorization', `Bearer ${serviceRoleKey}`);
  return fetchJson(fetcher, `${databaseUrl}/rest/v1/rpc/${name}`, {
    method: 'POST', headers, body: JSON.stringify(body), redirect: 'error'
  });
}
