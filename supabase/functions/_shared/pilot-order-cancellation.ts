import {
  failure, json, parseJson, PaymentFault, readBody, signedInPaymentUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import { pilotPaymentRpc, pilotRazorpayConfig, type PilotPaymentConfig } from './pilot-payment-config.ts';
import { isProviderRefundStatus, providerRefundId, reconcilePilotCaptureRefund, type ProviderRefundStatus } from './razorpay-refund.ts';
import { liveKeyId, providerOrderId, providerPaymentId } from './razorpay.ts';

type RefundStatus = ProviderRefundStatus | 'needs_review';
type Cancellation = {
  orderId: string;
  attemptId: string;
  cancelledAt: string;
  amountPaise: number;
  paymentId: string;
  providerOrderId: string;
  refundId: string | null;
  receipt: string;
  status: RefundStatus;
  shouldSubmit: boolean;
};

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

export function pilotOrderCancellationConfig(env: (key: string) => string | undefined) {
  return env('ZOOGET_ENABLE_RAZORPAY_PILOT_ORDER_CANCELLATIONS') === '1' ? pilotRazorpayConfig(env) : null;
}

function refundPending() {
  return new PaymentFault(503, 'refund_pending');
}

function parseCancellation(data: unknown, orderId: string): Cancellation {
  if (Array.isArray(data) && data.length === 0) throw new PaymentFault(404, 'order_not_found');
  if (!Array.isArray(data) || data.length !== 1 || !data[0] || typeof data[0] !== 'object' || Array.isArray(data[0])) {
    throw refundPending();
  }
  const {
    order_id, attempt_id, cancelled_at, refund_status, amount_paise, currency, provider_payment_id,
    provider_order_id, provider_refund_id, refund_receipt, should_submit
  } = data[0];
  if (order_id !== orderId || typeof attempt_id !== 'string' || attempt_id.length !== 36 || !uuid.test(attempt_id) ||
      typeof cancelled_at !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(cancelled_at) ||
      !Number.isFinite(Date.parse(cancelled_at)) || (refund_status !== 'needs_review' && !isProviderRefundStatus(refund_status)) ||
      typeof amount_paise !== 'number' || !Number.isSafeInteger(amount_paise) || amount_paise < 100 || currency !== 'INR' ||
      typeof provider_payment_id !== 'string' || !providerPaymentId.test(provider_payment_id) ||
      typeof provider_order_id !== 'string' || !providerOrderId.test(provider_order_id) ||
      (provider_refund_id !== null && (typeof provider_refund_id !== 'string' || !providerRefundId.test(provider_refund_id))) ||
      (provider_refund_id === null && (refund_status === 'processed' || refund_status === 'failed')) ||
      typeof should_submit !== 'boolean' || (should_submit && (refund_status !== 'pending' || provider_refund_id !== null)) ||
      refund_receipt !== `ZG-C-${attempt_id.replaceAll('-', '')}`) {
    throw refundPending();
  }
  return {
    orderId, attemptId: attempt_id, cancelledAt: cancelled_at, amountPaise: amount_paise, paymentId: provider_payment_id,
    providerOrderId: provider_order_id, refundId: provider_refund_id, receipt: refund_receipt,
    status: refund_status, shouldSubmit: should_submit
  };
}

function databaseFault(data: unknown) {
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

function cancellationResponse(cancellation: Cancellation) {
  return json({
    orderId: cancellation.orderId, status: 'cancelled', cancelledAt: cancellation.cancelledAt,
    refundStatus: cancellation.status, refundAmountPaise: cancellation.amountPaise
  }, 200, cors);
}

export function pilotOrderCancellationHandler(config: PilotPaymentConfig | null, fetcher: typeof fetch = fetch) {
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
        if (!response.ok) throw databaseFault(data);
        return parseCancellation(data, orderId);
      }

      const original = await rpc('pilot_order_cancellation_v1', { p_action: action === 'cancel' ? 'prepare' : 'status' });
      if (original.status === 'processed' || original.status === 'failed') return cancellationResponse(original);

      let current = original;
      const authorize = action === 'cancel' && original.shouldSubmit ? async () => {
        current = sameAttempt(await rpc('pilot_order_cancellation_v1', { p_action: 'authorize' }), original);
        return current.shouldSubmit;
      } : undefined;

      async function recordOutcome(status: RefundStatus, refundId: string | null) {
        const saved = await rpc('record_pilot_order_refund_v1', {
          p_attempt_id: current.attemptId, p_provider_payment_id: current.paymentId, p_provider_order_id: current.providerOrderId,
          p_provider_refund_id: refundId, p_refund_receipt: current.receipt, p_amount_paise: current.amountPaise,
          p_currency: 'INR', p_status: status
        });
        return sameAttempt(saved, current, refundId ?? current.refundId);
      }

      try {
        let outcome: { status: RefundStatus; id: string | null } | null;
        try {
          outcome = await reconcilePilotCaptureRefund(config.razorpay, fetcher, {
            ...original, orderId: original.providerOrderId, idempotencyKey: original.receipt
          }, authorize);
        } catch (error) {
          if (!(error instanceof PaymentFault) || error.code !== 'refund_needs_review') throw error;
          outcome = current.status === 'needs_review' ? null : { status: 'needs_review', id: null };
        }
        if (outcome) current = await recordOutcome(outcome.status, outcome.id);
      } catch (error) {
        if (!(error instanceof PaymentFault) || (error.code !== 'refund_pending' && error.code !== 'payment_pending')) throw error;
        // The cancelled order is durable even if the provider response or ledger update was lost.
      }
      return cancellationResponse(current);
    } catch (error) {
      return failure(error instanceof PaymentFault && error.code !== 'payment_pending' ? error : refundPending(), cors);
    }
  };
}
