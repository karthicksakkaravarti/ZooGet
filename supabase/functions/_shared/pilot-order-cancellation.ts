import {
  failure, json, parseJson, PaymentFault, readBody, signedInPaymentUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import { pilotPaymentRpc, pilotRazorpayConfig, type PilotPaymentConfig } from './pilot-payment-config.ts';
import { isProviderRefundStatus, providerRefundId, reconcilePilotCaptureRefund, type ProviderRefundStatus } from './razorpay-refund.ts';
import { liveKeyId, providerOrderId, providerPaymentId } from './razorpay.ts';

type RefundStatus = ProviderRefundStatus | 'needs_review';
type CancellationSummary = {
  orderId: string;
  cancelledAt: string;
  amountPaise: number;
  status: RefundStatus;
};
type Cancellation = CancellationSummary & {
  attemptId: string;
  paymentId: string;
  providerOrderId: string;
  refundId: string | null;
  receipt: string;
  shouldSubmit: boolean;
};

export const pilotCancellationCors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

export function pilotOrderCancellationConfig(env: (key: string) => string | undefined) {
  return env('ZOOGET_ENABLE_RAZORPAY_PILOT_ORDER_CANCELLATIONS') === '1' ? pilotRazorpayConfig(env) : null;
}

export function refundPending() {
  return new PaymentFault(503, 'refund_pending');
}

function cancellationRow(data: unknown): Record<string, unknown> {
  if (Array.isArray(data) && data.length === 0) throw new PaymentFault(404, 'order_not_found');
  if (!Array.isArray(data) || data.length !== 1 || !data[0] || typeof data[0] !== 'object' || Array.isArray(data[0])) {
    throw refundPending();
  }
  return data[0];
}

export function isCancellationTimestamp(value: unknown): value is string {
  return typeof value === 'string' &&
    /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value) &&
    Number.isFinite(Date.parse(value));
}

function parseCancellationSummary(row: Record<string, unknown>, orderId: string): CancellationSummary {
  const { order_id, cancelled_at, refund_status, amount_paise } = row;
  if (order_id !== orderId || !isCancellationTimestamp(cancelled_at) ||
      (refund_status !== 'needs_review' && !isProviderRefundStatus(refund_status)) ||
      typeof amount_paise !== 'number' || !Number.isSafeInteger(amount_paise) || amount_paise < 100) throw refundPending();
  return { orderId, cancelledAt: cancelled_at, amountPaise: amount_paise, status: refund_status };
}

export function parseCancellation(data: unknown, orderId: string): Cancellation {
  const row = cancellationRow(data);
  const summary = parseCancellationSummary(row, orderId);
  const { attempt_id, currency, provider_payment_id, provider_order_id, provider_refund_id, refund_receipt, should_submit } = row;
  if (typeof attempt_id !== 'string' || attempt_id.length !== 36 || !uuid.test(attempt_id) || currency !== 'INR' ||
      typeof provider_payment_id !== 'string' || !providerPaymentId.test(provider_payment_id) ||
      typeof provider_order_id !== 'string' || !providerOrderId.test(provider_order_id) ||
      (provider_refund_id !== null && (typeof provider_refund_id !== 'string' || !providerRefundId.test(provider_refund_id))) ||
      (provider_refund_id === null && (summary.status === 'processed' || summary.status === 'failed')) ||
      typeof should_submit !== 'boolean' || (should_submit && (summary.status !== 'pending' || provider_refund_id !== null)) ||
      refund_receipt !== `ZG-C-${attempt_id.replaceAll('-', '')}`) {
    throw refundPending();
  }
  return {
    ...summary, attemptId: attempt_id, paymentId: provider_payment_id, providerOrderId: provider_order_id,
    refundId: provider_refund_id, receipt: refund_receipt, shouldSubmit: should_submit
  };
}

export function cancellationDatabaseFault(data: unknown) {
  const error = data && typeof data === 'object' ? data as Record<string, unknown> : {};
  if (error.code === '42501') return new PaymentFault(403, 'forbidden');
  if (error.code === 'P0001') {
    switch (error.message) {
      case 'forbidden': return new PaymentFault(403, error.message);
      case 'invalid_request': return new PaymentFault(400, error.message);
      case 'order_not_found': return new PaymentFault(404, error.message);
      case 'not_cancelled':
      case 'not_cancellable':
      case 'refund_conflict': return new PaymentFault(409, error.message);
      case 'cancellation_disabled': return new PaymentFault(503, error.message);
    }
  }
  return refundPending();
}

function sameAttempt(current: Cancellation, expected: Cancellation, refundId = expected.refundId) {
  if (current.orderId !== expected.orderId || current.attemptId !== expected.attemptId ||
      current.cancelledAt !== expected.cancelledAt || current.amountPaise !== expected.amountPaise ||
      current.paymentId !== expected.paymentId || current.providerOrderId !== expected.providerOrderId ||
      current.receipt !== expected.receipt || (refundId !== null && current.refundId !== refundId)) {
    throw refundPending();
  }
  return current;
}

function cancellationResponse(cancellation: CancellationSummary) {
  return json({
    orderId: cancellation.orderId, status: 'cancelled', cancelledAt: cancellation.cancelledAt,
    refundStatus: cancellation.status, refundAmountPaise: cancellation.amountPaise
  }, 200, pilotCancellationCors);
}

export async function reconcileOrderCancellation(
  config: PilotPaymentConfig['razorpay'], fetcher: typeof fetch, original: Cancellation,
  authorize: (() => Promise<Cancellation>) | undefined,
  recordOutcome: (args: Record<string, unknown>) => Promise<Cancellation>
) {
  if (original.status === 'processed' || original.status === 'failed') return cancellationResponse(original);

  let current = original;
  const authorizeSubmission = authorize && original.shouldSubmit ? async () => {
    current = sameAttempt(await authorize(), original);
    return current.shouldSubmit;
  } : undefined;

  try {
    let outcome: { status: RefundStatus; id: string | null } | null;
    try {
      outcome = await reconcilePilotCaptureRefund(config, fetcher, {
        ...original, orderId: original.providerOrderId, idempotencyKey: original.receipt
      }, authorizeSubmission);
    } catch (error) {
      if (!(error instanceof PaymentFault) || error.code !== 'refund_needs_review') throw error;
      outcome = current.status === 'needs_review' ? null : { status: 'needs_review', id: null };
    }
    if (outcome) {
      const saved = await recordOutcome({
        p_attempt_id: current.attemptId, p_provider_payment_id: current.paymentId, p_provider_order_id: current.providerOrderId,
        p_provider_refund_id: outcome.id, p_refund_receipt: current.receipt, p_amount_paise: current.amountPaise,
        p_currency: 'INR', p_status: outcome.status
      });
      current = sameAttempt(saved, current, outcome.id ?? current.refundId);
    }
  } catch (error) {
    if (!(error instanceof PaymentFault) || (error.code !== 'refund_pending' && error.code !== 'payment_pending')) throw error;
    // The cancelled order is durable even if the provider response or ledger update was lost.
  }
  return cancellationResponse(current);
}

export function pilotOrderCancellationHandler(config: PilotPaymentConfig | null, fetcher: typeof fetch = fetch) {
  const cors = pilotCancellationCors;
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    if (!config || config.databaseUrl === zooGetStagingOrigin ||
        !/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(config.databaseUrl) || !liveKeyId.test(config.razorpay.keyId)) {
      return json({ code: 'cancellation_disabled' }, 503, cors);
    }
    const credentials = config;
    try {
      const { action, orderId: rawId, ...extra } = parseJson(await readBody(request, 1024));
      if ((action !== 'cancel' && action !== 'status') || typeof rawId !== 'string' ||
          rawId.length !== 36 || !uuid.test(rawId) || Object.keys(extra).length > 0) {
        throw new PaymentFault(400, 'invalid_request');
      }
      const orderId = rawId.toLowerCase();
      const userId = await signedInPaymentUser(fetcher, config.databaseUrl, config.anonKey, request);
      const scope = { p_user_id: userId, p_order_id: orderId };

      async function rpc(name: 'pilot_order_cancellation_v1' | 'record_pilot_order_refund_v1', args: Record<string, unknown>) {
        const { response, data } = await pilotPaymentRpc(credentials, fetcher, name, { ...scope, ...args });
        if (!response.ok) throw cancellationDatabaseFault(data);
        return parseCancellation(data, orderId);
      }

      const first = await pilotPaymentRpc(credentials, fetcher, 'pilot_order_cancellation_v1', {
        ...scope, p_action: action === 'cancel' ? 'prepare' : 'status'
      });
      if (!first.response.ok) {
        const error = first.data && typeof first.data === 'object' ? first.data as Record<string, unknown> : {};
        if (error.code !== 'P0001' || error.message !== 'safety_cancellation') throw cancellationDatabaseFault(first.data);
        if (action !== 'status') throw new PaymentFault(409, 'not_cancellable');
        const status = await pilotPaymentRpc(credentials, fetcher, 'pilot_safety_order_cancellation_owner_status_v1', scope);
        if (!status.response.ok) throw cancellationDatabaseFault(status.data);
        return cancellationResponse(parseCancellationSummary(cancellationRow(status.data), orderId));
      }

      const original = parseCancellation(first.data, orderId);
      const authorize = action === 'cancel' ? () => rpc('pilot_order_cancellation_v1', { p_action: 'authorize' }) : undefined;
      return await reconcileOrderCancellation(config.razorpay, fetcher, original, authorize,
        args => rpc('record_pilot_order_refund_v1', args));
    } catch (error) {
      return failure(error instanceof PaymentFault && error.code !== 'payment_pending' ? error : refundPending(), cors);
    }
  };
}
