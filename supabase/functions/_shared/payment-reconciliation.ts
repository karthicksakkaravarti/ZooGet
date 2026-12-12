import { paymentConfig } from './checkout-payment.ts';
import {
  failure, fetchJson, json, parseJson, PaymentFault, readBody, signedInPaymentUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import { isProviderRefundStatus, providerRefundId, refundReceipt, type ProviderRefundStatus } from './razorpay-refund.ts';
import { providerOrderId, providerPaymentId, testKeyId } from './razorpay.ts';

type ReconciliationConfig = NonNullable<ReturnType<typeof paymentConfig>>;
type ReconciliationStatus = 'matched' | 'needs_review' | 'mismatch';
type LedgerRefund = { refundId: string | null; receipt: string; amountPaise: number; status: ProviderRefundStatus };
type Capture = { paymentId: string; orderId: string; amountPaise: number; refunds: LedgerRefund[] };

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};
const refundPageSize = 100;
const maxRefunds = 500;

export function reconciliationConfig(env: (key: string) => string | undefined): ReconciliationConfig | null {
  return env('ZOOGET_ENABLE_RAZORPAY_TEST_RECONCILIATION') === '1' ? paymentConfig(env) : null;
}

function fields(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

function unavailable() {
  return new PaymentFault(503, 'reconciliation_unavailable');
}

function isPaise(value: unknown, minimum = 100): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= minimum;
}

function readCapture(data: unknown, caseId: string): Capture {
  if (Array.isArray(data) && data.length === 0) throw new PaymentFault(404, 'reconciliation_not_found');
  const row = Array.isArray(data) && data.length === 1 ? fields(data[0]) : {};
  const { case_id, provider_payment_id, provider_order_id, amount_paise, currency, refunds } = row;
  if (case_id !== caseId || typeof provider_payment_id !== 'string' || !providerPaymentId.test(provider_payment_id) ||
      typeof provider_order_id !== 'string' || !providerOrderId.test(provider_order_id) ||
      !isPaise(amount_paise) || currency !== 'INR' || !Array.isArray(refunds) || refunds.length > maxRefunds) {
    throw unavailable();
  }

  const ids = new Set<string>();
  const receipts = new Set<string>();
  const expected = refunds.map((value): LedgerRefund => {
    const { refund_id, receipt, amount_paise: refundAmount, status } = fields(value);
    if (typeof receipt !== 'string' || !refundReceipt.test(receipt) || receipts.has(receipt) ||
        !isPaise(refundAmount) || refundAmount > amount_paise || !isProviderRefundStatus(status) ||
        (refund_id === null && status !== 'pending') ||
        (refund_id !== null && (typeof refund_id !== 'string' || !providerRefundId.test(refund_id) || ids.has(refund_id)))) {
      throw unavailable();
    }
    receipts.add(receipt);
    if (typeof refund_id === 'string') ids.add(refund_id);
    return { refundId: refund_id, receipt, amountPaise: refundAmount, status };
  });
  return { paymentId: provider_payment_id, orderId: provider_order_id, amountPaise: amount_paise, refunds: expected };
}

async function checkProvider(
  fetcher: typeof fetch, capture: Capture, authorization: string
): Promise<ReconciliationStatus> {
  const endpoint = `https://api.razorpay.com/v1/payments/${capture.paymentId}`;
  const options: RequestInit = { method: 'GET', headers: { Authorization: authorization }, redirect: 'error' };
  const { response, data } = await fetchJson(fetcher, endpoint, options);
  if (!response.ok) {
    const { code, description } = fields(fields(data).error);
    if (response.status === 404 ||
        (response.status === 400 && code === 'BAD_REQUEST_ERROR' && description === 'The id provided does not exist')) {
      return 'mismatch';
    }
    throw unavailable();
  }
  const { id, entity, order_id, amount, currency, status, captured, amount_refunded } = fields(data);
  if (id !== capture.paymentId || entity !== 'payment' || order_id !== capture.orderId ||
      amount !== capture.amountPaise || currency !== 'INR' || captured !== true ||
      (status !== 'captured' && status !== 'refunded')) return 'mismatch';
  if (!isPaise(amount_refunded, 0)) throw unavailable();
  if (amount_refunded > capture.amountPaise) return 'mismatch';

  const remaining = new Map(capture.refunds.map(refund => [refund.receipt, refund]));
  const seen = new Set<string>();
  const needsReview = capture.refunds.some(refund => refund.status !== 'processed');
  let hasPending = false;
  let processedAmount = 0;
  for (let offset = 0; ; offset += refundPageSize) {
    const params = new URLSearchParams({ count: String(refundPageSize), skip: String(offset) });
    const page = await fetchJson(fetcher, `${endpoint}/refunds?${params}`, options);
    const { items } = fields(page.data);
    if (!page.response.ok || !Array.isArray(items) || items.length > refundPageSize || offset + items.length > maxRefunds) {
      throw unavailable();
    }
    for (const item of items) {
      const { id, entity, payment_id, amount, currency, receipt, status } = fields(item);
      if (typeof id !== 'string' || !providerRefundId.test(id) || seen.has(id) ||
          !isPaise(amount) || !isProviderRefundStatus(status)) throw unavailable();
      seen.add(id);
      const expected = typeof receipt === 'string' ? remaining.get(receipt) : undefined;
      if (entity !== 'refund' || payment_id !== capture.paymentId || currency !== 'INR' ||
          !expected || amount !== expected.amountPaise ||
          (expected.refundId !== null && id !== expected.refundId) ||
          (expected.status !== 'pending' && status !== expected.status)) return 'mismatch';
      remaining.delete(expected.receipt);
      if (status === 'pending') hasPending = true;
      if (status === 'processed') {
        processedAmount += amount;
        if (processedAmount > capture.amountPaise) return 'mismatch';
      }
    }
    if (items.length < refundPageSize) break;
  }
  if ([...remaining.values()].some(refund => refund.refundId !== null)) return 'mismatch';
  if (!hasPending && processedAmount !== amount_refunded) return 'mismatch';
  return needsReview ? 'needs_review' : 'matched';
}

export function reconciliationHandler(config: ReconciliationConfig | null, fetcher: typeof fetch = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    if (!config || config.databaseUrl !== zooGetStagingOrigin || !testKeyId.test(config.razorpay.keyId)) {
      return json({ code: 'reconciliation_disabled' }, 503, cors);
    }
    try {
      const { caseId: providedId, ...extra } = parseJson(await readBody(request, 1024));
      if (typeof providedId !== 'string' || !uuid.test(providedId) || Object.keys(extra).length > 0) {
        throw new PaymentFault(400, 'invalid_request');
      }
      const caseId = providedId.toLowerCase();
      const { databaseUrl, serviceRoleKey } = config;
      const actorId = await signedInPaymentUser(fetcher, databaseUrl, config.anonKey, request);
      const { response, data } = await fetchJson(fetcher, `${databaseUrl}/rest/v1/rpc/staging_reconciliation_capture_v1`, {
        method: 'POST',
        headers: {
          apikey: serviceRoleKey, Authorization: `Bearer ${serviceRoleKey}`, 'Content-Type': 'application/json'
        },
        body: JSON.stringify({ p_actor_id: actorId, p_case_id: caseId }),
        redirect: 'error'
      });
      if (!response.ok) {
        const { code, message } = fields(data);
        if (code === '42501' || (code === 'P0001' && message === 'forbidden')) throw new PaymentFault(403, 'forbidden');
        if (code === 'P0001' && message === 'invalid_request') throw new PaymentFault(400, 'invalid_request');
        throw unavailable();
      }
      const capture = readCapture(data, caseId);
      const authorization = `Basic ${btoa(`${config.razorpay.keyId}:${config.razorpay.keySecret}`)}`;
      const status = await checkProvider(fetcher, capture, authorization);
      return json({ caseId, status, checkedAt: new Date().toISOString() }, 200, cors);
    } catch (error) {
      return failure(error instanceof PaymentFault && error.code !== 'payment_pending' ? error : unavailable(), cors);
    }
  };
}
