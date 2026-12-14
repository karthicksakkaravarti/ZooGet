import {
  failure, json, parseJson, PaymentFault, readBody, signedInPilotStaffUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import { pilotPaymentRpc, pilotRazorpayConfig, type PilotPaymentConfig } from './pilot-payment-config.ts';
import {
  isProviderRefundStatus, providerRefundId, reconcilePilotCaptureRefund, type PilotPriorRefund, type ProviderRefundStatus
} from './razorpay-refund.ts';
import { liveKeyId, providerOrderId, providerPaymentId } from './razorpay.ts';

type Reason = 'missing' | 'damaged' | 'recalled';
type Selection = { productId: string; quantity: number; reason: Reason };
type Inquiry = { orderId: string; requestId: string; selection: Selection | null };
type RefundStatus = ProviderRefundStatus | 'needs_review';
type ItemRefund = Selection & {
  orderId: string;
  requestId: string;
  attemptId: string;
  status: RefundStatus;
  amountPaise: number;
  capturedAmountPaise: number;
  paymentId: string;
  providerOrderId: string;
  refundId: string | null;
  receipt: string;
  shouldSubmit: boolean;
  priorRefunds: PilotPriorRefund[];
};

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

export function pilotItemRefundConfig(env: (key: string) => string | undefined) {
  return env('ZOOGET_ENABLE_RAZORPAY_PILOT_ITEM_REFUNDS') === '1' ? pilotRazorpayConfig(env) : null;
}

function isUuid(value: unknown): value is string {
  return typeof value === 'string' && value.length === 36 && uuid.test(value);
}

function isQuantity(value: unknown): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= 1 && value <= 99;
}

function isReason(value: unknown): value is Reason {
  return value === 'missing' || value === 'damaged' || value === 'recalled';
}

function isMoney(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 100;
}

function isProviderId(value: unknown, pattern: RegExp): value is string {
  return typeof value === 'string' && value === value.trim() && pattern.test(value);
}

function refundPending() {
  return new PaymentFault(503, 'refund_pending');
}

function fields(data: unknown): Record<string, unknown> {
  return data && typeof data === 'object' && !Array.isArray(data) ? data as Record<string, unknown> : {};
}

function parseInquiry(data: Record<string, unknown>): Inquiry {
  const { action, orderId, requestId, ...selection } = data;
  if (!isUuid(orderId) || !isUuid(requestId)) throw new PaymentFault(400, 'invalid_request');
  const scope = { orderId: orderId.toLowerCase(), requestId: requestId.toLowerCase() };
  if (action === 'status' && Object.keys(selection).length === 0) return { ...scope, selection: null };
  const { productId, quantity, reason, ...extra } = selection;
  if (action !== 'refund' || !isUuid(productId) || !isQuantity(quantity) || !isReason(reason) ||
      Object.keys(extra).length > 0) throw new PaymentFault(400, 'invalid_request');
  return { ...scope, selection: { productId: productId.toLowerCase(), quantity, reason } };
}

function parsePriorRefunds(data: unknown, refundId: string | null, receipt: string) {
  if (!Array.isArray(data)) throw refundPending();
  const ids = new Set([refundId]);
  const receipts = new Set([receipt]);
  const refunds: PilotPriorRefund[] = data.map((entry: unknown) => {
    const { provider_refund_id, refund_receipt, amount_paise, refund_status } = fields(entry);
    if (!isProviderId(provider_refund_id, providerRefundId) || ids.has(provider_refund_id) ||
        typeof refund_receipt !== 'string' || refund_receipt.length !== 37 || !/^ZG-I-[0-9a-f]{32}$/.test(refund_receipt) ||
        receipts.has(refund_receipt) || !isMoney(amount_paise) || (refund_status !== 'processed' && refund_status !== 'failed')) {
      throw refundPending();
    }
    ids.add(provider_refund_id);
    receipts.add(refund_receipt);
    return { id: provider_refund_id, receipt: refund_receipt, amountPaise: amount_paise, status: refund_status };
  });
  return refunds.sort((a, b) => a.id.localeCompare(b.id));
}

function parseItemRefund(data: unknown, inquiry: Inquiry): ItemRefund {
  if (Array.isArray(data) && data.length === 0) throw new PaymentFault(404, 'refund_not_found');
  const row = Array.isArray(data) && data.length === 1 ? fields(data[0]) : {};
  const {
    order_id, request_id, attempt_id, product_id, quantity, reason, refund_status, amount_paise, captured_amount_paise,
    currency, provider_payment_id, provider_order_id, provider_refund_id, refund_receipt, should_submit, prior_refunds
  } = row;
  if (order_id !== inquiry.orderId || request_id !== inquiry.requestId || !isUuid(attempt_id) ||
      !isUuid(product_id) || !isQuantity(quantity) || !isReason(reason) ||
      (refund_status !== 'needs_review' && !isProviderRefundStatus(refund_status)) ||
      !isMoney(amount_paise) || !isMoney(captured_amount_paise) || amount_paise > captured_amount_paise || currency !== 'INR' ||
      !isProviderId(provider_payment_id, providerPaymentId) || !isProviderId(provider_order_id, providerOrderId) ||
      (provider_refund_id !== null && !isProviderId(provider_refund_id, providerRefundId)) ||
      (provider_refund_id === null && (refund_status === 'processed' || refund_status === 'failed')) ||
      typeof should_submit !== 'boolean' || (should_submit && (refund_status !== 'pending' || provider_refund_id !== null)) ||
      refund_receipt !== `ZG-I-${attempt_id.toLowerCase().replaceAll('-', '')}`) throw refundPending();
  const selection = inquiry.selection;
  if (selection && (product_id !== selection.productId || quantity !== selection.quantity || reason !== selection.reason)) {
    throw refundPending();
  }
  return {
    orderId: order_id, requestId: request_id, attemptId: attempt_id, productId: product_id, quantity, reason,
    status: refund_status, amountPaise: amount_paise, capturedAmountPaise: captured_amount_paise,
    paymentId: provider_payment_id, providerOrderId: provider_order_id, refundId: provider_refund_id,
    receipt: refund_receipt, shouldSubmit: should_submit, priorRefunds: parsePriorRefunds(prior_refunds, provider_refund_id, refund_receipt)
  };
}

function sameAttempt(actual: ItemRefund, expected: ItemRefund, refundId = expected.refundId) {
  if (actual.orderId !== expected.orderId || actual.requestId !== expected.requestId || actual.attemptId !== expected.attemptId ||
      actual.productId !== expected.productId || actual.quantity !== expected.quantity || actual.reason !== expected.reason ||
      actual.amountPaise !== expected.amountPaise || actual.capturedAmountPaise !== expected.capturedAmountPaise ||
      actual.paymentId !== expected.paymentId || actual.providerOrderId !== expected.providerOrderId ||
      actual.receipt !== expected.receipt || (refundId !== null && actual.refundId !== refundId) ||
      JSON.stringify(actual.priorRefunds) !== JSON.stringify(expected.priorRefunds)) throw refundPending();
  return actual;
}

function view(refund: ItemRefund) {
  const { attemptId, orderId, requestId, productId, quantity, reason, status, amountPaise } = refund;
  return json({ refundId: attemptId, orderId, requestId, productId, quantity, reason, status, amountPaise }, 200, cors);
}

const claimErrors: ReadonlyMap<string, number> = new Map([
  ['invalid_request', 400], ['forbidden', 403], ['refund_not_found', 404], ['order_not_found', 404],
  ['not_refundable', 409], ['request_conflict', 409], ['refund_conflict', 409], ['refund_in_progress', 409],
  ['refund_quantity_exceeded', 409], ['refund_amount_exceeded', 409], ['refund_amount_too_small', 409],
  ['item_refund_disabled', 503]
]);

function databaseFault(data: unknown) {
  const error = fields(data);
  if (error.code === '42501') return new PaymentFault(403, 'forbidden');
  if (error.code === 'P0001' && typeof error.message === 'string') {
    const status = claimErrors.get(error.message);
    if (status !== undefined) return new PaymentFault(status, error.message);
  }
  return refundPending();
}

export function pilotItemRefundHandler(config: PilotPaymentConfig | null, fetcher: typeof fetch = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    if (!config || config.databaseUrl === zooGetStagingOrigin ||
        !/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(config.databaseUrl) || !liveKeyId.test(config.razorpay.keyId)) {
      return json({ code: 'item_refund_disabled' }, 503, cors);
    }
    const credentials = config;
    try {
      const inquiry = parseInquiry(parseJson(await readBody(request, 1024)));
      const { orderId, requestId, selection } = inquiry;
      const actorId = await signedInPilotStaffUser(fetcher, config.databaseUrl, config.anonKey, request);
      const scope = { p_user_id: actorId, p_order_id: orderId, p_request_id: requestId };

      async function rpc(name: 'pilot_item_refund_v1' | 'record_pilot_item_refund_v1', args: Record<string, unknown>) {
        const { response, data } = await pilotPaymentRpc(credentials, fetcher, name, { ...scope, ...args });
        if (!response.ok) throw databaseFault(data);
        return parseItemRefund(data, inquiry);
      }

      const selected = {
        p_product_id: selection?.productId ?? null, p_quantity: selection?.quantity ?? null, p_reason: selection?.reason ?? null
      };
      const readSelection = { p_product_id: null, p_quantity: null, p_reason: null };
      const original = await rpc('pilot_item_refund_v1', { p_action: selection ? 'prepare' : 'status', ...selected });
      if (original.status === 'processed' || original.status === 'failed') return view(original);

      let current = original;
      const authorize = selection && original.shouldSubmit ? async () => {
        current = sameAttempt(await rpc('pilot_item_refund_v1', { p_action: 'authorize', ...readSelection }), original);
        return current.shouldSubmit;
      } : undefined;

      async function recordOutcome(status: RefundStatus, refundId: string | null) {
        const saved = await rpc('record_pilot_item_refund_v1', {
          p_attempt_id: current.attemptId, p_provider_payment_id: current.paymentId,
          p_provider_order_id: current.providerOrderId, p_provider_refund_id: refundId,
          p_refund_receipt: current.receipt, p_amount_paise: current.amountPaise, p_currency: 'INR', p_status: status
        });
        return sameAttempt(saved, current, refundId ?? current.refundId);
      }

      try {
        let outcome: { status: RefundStatus; id: string | null } | null;
        try {
          outcome = await reconcilePilotCaptureRefund(config.razorpay, fetcher, {
            paymentId: original.paymentId, orderId: original.providerOrderId, amountPaise: original.amountPaise,
            refundId: original.refundId, receipt: original.receipt, idempotencyKey: original.receipt,
            partial: { capturedAmountPaise: original.capturedAmountPaise, priorRefunds: original.priorRefunds }
          }, authorize);
        } catch (error) {
          if (!(error instanceof PaymentFault) || error.code !== 'refund_needs_review') throw error;
          outcome = current.status === 'needs_review' ? null : { status: 'needs_review', id: null };
        }
        if (outcome) current = await recordOutcome(outcome.status, outcome.id);
      } catch (error) {
        if (!(error instanceof PaymentFault) || (error.code !== 'refund_pending' && error.code !== 'payment_pending')) throw error;
        // The approved attempt remains durable after a lost provider response or ledger update.
      }
      return view(current);
    } catch (error) {
      return failure(error instanceof PaymentFault && error.code !== 'payment_pending' ? error : refundPending(), cors);
    }
  };
}
