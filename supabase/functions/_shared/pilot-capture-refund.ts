import { failure, json, parseJson, PaymentFault, readBody, signedInPilotStaffUser, uuid } from './payment-http.ts';
import { pilotPaymentRpc, pilotRazorpayConfig, type PilotPaymentConfig } from './pilot-payment-config.ts';
import { isProviderRefundStatus, providerRefundId, reconcilePilotCaptureRefund, type ProviderRefundStatus } from './razorpay-refund.ts';
import { providerOrderId, providerPaymentId } from './razorpay.ts';

type RefundStatus = 'not_started' | 'needs_review' | ProviderRefundStatus;
type RefundRequest = { caseId: string } & (
  { action: 'preview' | 'status' } | { action: 'refund'; attemptId: string; reason: string }
);
type RefundCase = {
  caseId: string;
  amountPaise: number;
  currency: 'INR';
  paymentId: string;
  orderId: string;
} & (
  { status: 'not_started' } | {
    status: Exclude<RefundStatus, 'not_started'>;
    attemptId: string;
    refundId: string | null;
    receipt: string;
    idempotencyKey: string;
    shouldSubmit: boolean;
    reason: string;
    updatedAt: string;
  }
);
type RefundAttempt = Exclude<RefundCase, { status: 'not_started' }>;

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

export function pilotCaptureRefundConfig(env: (key: string) => string | undefined) {
  return env('ZOOGET_ENABLE_RAZORPAY_PILOT_CAPTURE_REFUNDS') === '1' ? pilotRazorpayConfig(env) : null;
}

function normalizeReason(value: unknown) {
  if (typeof value !== 'string' || /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/u.test(value)) return null;
  const reason = value.trim().replace(/ +/g, ' ');
  const length = Array.from(reason).length;
  return length >= 3 && length <= 240 ? reason : null;
}

function parseRequest(input: Record<string, unknown>): RefundRequest {
  const { action, caseId, attemptId, reason: rawReason } = input;
  const fields = Object.keys(input).length;
  if (typeof caseId === 'string' && uuid.test(caseId)) {
    if ((action === 'preview' || action === 'status') && fields === 2) return { action, caseId: caseId.toLowerCase() };
    if (action === 'refund' && fields === 4 && typeof attemptId === 'string' && uuid.test(attemptId)) {
      const reason = normalizeReason(rawReason);
      if (reason) return { action, caseId: caseId.toLowerCase(), attemptId: attemptId.toLowerCase(), reason };
    }
  }
  throw new PaymentFault(400, 'invalid_request');
}

function pending() { return new PaymentFault(503, 'refund_pending'); }

function parseRefundCase(data: unknown, caseId: string): RefundCase {
  if (Array.isArray(data) && data.length === 0) throw new PaymentFault(404, 'refund_not_found');
  if (!Array.isArray(data) || data.length !== 1 || !data[0] || typeof data[0] !== 'object' || Array.isArray(data[0])) {
    throw pending();
  }
  const { case_id, attempt_id, amount_paise, currency, status, provider_payment_id, provider_order_id,
    provider_refund_id, refund_receipt, idempotency_key, should_submit, reason, updated_at } = data[0];
  if (case_id !== caseId || typeof amount_paise !== 'number' || !Number.isSafeInteger(amount_paise) || amount_paise < 100 ||
      currency !== 'INR' || typeof provider_payment_id !== 'string' || !providerPaymentId.test(provider_payment_id) ||
      typeof provider_order_id !== 'string' || !providerOrderId.test(provider_order_id)) throw pending();
  const base = { caseId, amountPaise: amount_paise, currency, paymentId: provider_payment_id, orderId: provider_order_id } as const;

  if (status === 'not_started') {
    if (attempt_id !== null || provider_refund_id !== null || refund_receipt !== null || idempotency_key !== null ||
        reason !== null || updated_at !== null || should_submit !== false) throw pending();
    return { ...base, status };
  }

  if ((!isProviderRefundStatus(status) && status !== 'needs_review') ||
      typeof attempt_id !== 'string' || !uuid.test(attempt_id) || typeof should_submit !== 'boolean' ||
      (provider_refund_id !== null && (typeof provider_refund_id !== 'string' || !providerRefundId.test(provider_refund_id))) ||
      ((status === 'processed' || status === 'failed') && provider_refund_id === null) ||
      (should_submit && (status !== 'pending' || provider_refund_id !== null)) ||
      refund_receipt !== `ZG-P-${attempt_id.replaceAll('-', '')}` || idempotency_key !== refund_receipt ||
      typeof reason !== 'string' || normalizeReason(reason) !== reason ||
      typeof updated_at !== 'string' || !Number.isFinite(Date.parse(updated_at))) throw pending();
  return {
    ...base, status, attemptId: attempt_id, refundId: provider_refund_id, receipt: refund_receipt,
    idempotencyKey: idempotency_key, reason, updatedAt: updated_at, shouldSubmit: should_submit
  };
}

function databaseFault(data: unknown) {
  const error = data && typeof data === 'object' ? data as Record<string, unknown> : {};
  if (error.code === '42501') return new PaymentFault(403, 'forbidden');
  if (error.code === 'P0001') {
    if (error.message === 'checkout_closed') return new PaymentFault(503, 'capture_refund_disabled');
    if (error.message === 'forbidden') return new PaymentFault(403, 'forbidden');
    if (error.message === 'invalid_request') return new PaymentFault(400, 'invalid_request');
    if (error.message === 'refund_conflict') return new PaymentFault(409, 'refund_conflict');
    if (error.message === 'refund_not_found') return new PaymentFault(404, 'refund_not_found');
  }
  return pending();
}

function checkSameAttempt(current: RefundCase, expected: RefundAttempt, refundId = expected.refundId): RefundAttempt {
  if (current.status === 'not_started' || current.attemptId !== expected.attemptId || current.reason !== expected.reason ||
      current.receipt !== expected.receipt || current.idempotencyKey !== expected.idempotencyKey ||
      current.amountPaise !== expected.amountPaise || current.currency !== expected.currency ||
      current.paymentId !== expected.paymentId || current.orderId !== expected.orderId ||
      (refundId !== null && current.refundId !== refundId)) throw pending();
  return current;
}

function view(refund: RefundCase) {
  const { caseId, amountPaise, currency, status } = refund;
  const attempt = refund.status === 'not_started' ? null : refund;
  return json({ caseId, amountPaise, currency, status, attemptId: attempt?.attemptId ?? null,
    reason: attempt?.reason ?? null, updatedAt: attempt?.updatedAt ?? null }, 200, cors);
}

export function pilotCaptureRefundHandler(config: PilotPaymentConfig | null, fetcher: typeof fetch = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    if (!config) return json({ code: 'capture_refund_disabled' }, 503, cors);
    const credentials = config;

    try {
      const input = parseRequest(parseJson(await readBody(request, 4096)));
      const actorId = await signedInPilotStaffUser(fetcher, config.databaseUrl, config.anonKey, request);
      const scope = { p_user_id: actorId, p_case_id: input.caseId };
      const claim = input.action === 'refund'
        ? { ...scope, p_action: 'prepare', p_attempt_id: input.attemptId, p_reason: input.reason }
        : { ...scope, p_action: input.action, p_attempt_id: null, p_reason: null };

      async function rpc(name: 'pilot_capture_refund_v1' | 'record_pilot_capture_refund_v1', args: Record<string, unknown>) {
        const { response, data } = await pilotPaymentRpc(credentials, fetcher, name, args);
        if (!response.ok) throw databaseFault(data);
        return parseRefundCase(data, input.caseId);
      }

      const first = await rpc('pilot_capture_refund_v1', claim);
      if (input.action === 'refund' && (first.status === 'not_started' || first.attemptId !== input.attemptId ||
          first.reason !== input.reason)) throw pending();
      if (input.action === 'preview' || first.status === 'not_started' || first.status === 'processed' ||
          first.status === 'failed') return view(first);

      let current: RefundAttempt = first;
      const authorizeSubmission = input.action === 'refund' && first.shouldSubmit ? async () => {
        current = checkSameAttempt(await rpc('pilot_capture_refund_v1', claim), first);
        return current.status === 'pending' && current.shouldSubmit;
      } : undefined;

      async function recordOutcome(status: 'needs_review' | ProviderRefundStatus, refundId: string | null) {
        const saved = await rpc('record_pilot_capture_refund_v1', {
          ...scope, p_attempt_id: current.attemptId, p_provider_payment_id: current.paymentId, p_provider_order_id: current.orderId,
          p_provider_refund_id: refundId, p_amount_paise: current.amountPaise, p_currency: current.currency,
          p_refund_receipt: current.receipt, p_status: status
        });
        return checkSameAttempt(saved, current, refundId ?? current.refundId);
      }

      try {
        const evidence = await reconcilePilotCaptureRefund(config.razorpay, fetcher, first, authorizeSubmission);
        if (evidence) current = await recordOutcome(evidence.status, evidence.id);
      } catch (error) {
        if (error instanceof PaymentFault) {
          if (error.code === 'refund_needs_review') current = await recordOutcome('needs_review', null);
          else if (error.code !== 'refund_pending' && error.code !== 'payment_pending') throw error;
        } else {
          throw error;
        }
        // A lost provider response or database write-back stays tied to the existing attempt.
      }
      return view(current);
    } catch (error) {
      if (error instanceof PaymentFault && error.code !== 'payment_pending') return failure(error, cors);
      return failure(pending(), cors);
    }
  };
}
