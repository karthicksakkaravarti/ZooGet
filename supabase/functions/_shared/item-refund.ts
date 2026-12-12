import { cancellationConfig } from './order-cancellation.ts';
import {
  failure, fetchJson, json, parseJson, PaymentFault, readBody, signedInPaymentUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import {
  isProviderRefundStatus, providerRefundId, reconcileTestRefund, type ProviderRefundStatus
} from './razorpay-refund.ts';
import { providerPaymentId, testKeyId } from './razorpay.ts';

type ItemRefundConfig = NonNullable<ReturnType<typeof cancellationConfig>>;
type Reason = 'missing' | 'damaged';
type Selection = { productId: string; quantity: number; reason: Reason };
type Inquiry = { orderId: string; requestId: string; selection: Selection | null };
type ItemRefund = Selection & {
  refundId: string;
  orderId: string;
  requestId: string;
  status: ProviderRefundStatus;
  amountPaise: number;
  paymentId: string;
  providerRefundId: string | null;
  receipt: string;
};

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

export function itemRefundConfig(env: (key: string) => string | undefined): ItemRefundConfig | null {
  return env('ZOOGET_ENABLE_RAZORPAY_TEST_ITEM_REFUNDS') === '1' ? cancellationConfig(env) : null;
}

function isReason(value: unknown): value is Reason {
  return value === 'missing' || value === 'damaged';
}

function isQuantity(value: unknown): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= 1 && value <= 99;
}

function fields(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

function parseInquiry(data: Record<string, unknown>): Inquiry {
  const { action, orderId, requestId, ...selection } = data;
  if (typeof orderId !== 'string' || !uuid.test(orderId) || typeof requestId !== 'string' || !uuid.test(requestId)) {
    throw new PaymentFault(400, 'invalid_request');
  }
  const target = { orderId: orderId.toLowerCase(), requestId: requestId.toLowerCase() };
  if (action === 'status' && Object.keys(selection).length === 0) return { ...target, selection: null };
  const { productId, quantity, reason, ...extra } = selection;
  if (action !== 'refund' || typeof productId !== 'string' || !uuid.test(productId) ||
      !isQuantity(quantity) || !isReason(reason) || Object.keys(extra).length > 0) {
    throw new PaymentFault(400, 'invalid_request');
  }
  return { ...target, selection: { productId: productId.toLowerCase(), quantity, reason } };
}

function parseRefund(data: unknown, inquiry: Inquiry): ItemRefund {
  if (Array.isArray(data) && data.length === 0) throw new PaymentFault(404, 'refund_not_found');
  const row = Array.isArray(data) && data.length === 1 ? fields(data[0]) : {};
  const { refund_id, order_id, request_id, product_id, quantity, reason, status, amount_paise,
    provider_payment_id, provider_refund_id, refund_receipt } = row;
  if (typeof refund_id !== 'string' || !uuid.test(refund_id) ||
      order_id !== inquiry.orderId || request_id !== inquiry.requestId ||
      typeof product_id !== 'string' || !uuid.test(product_id) || !isQuantity(quantity) || !isReason(reason) ||
      !isProviderRefundStatus(status) || typeof amount_paise !== 'number' ||
      !Number.isSafeInteger(amount_paise) || amount_paise < 100 ||
      typeof provider_payment_id !== 'string' || !providerPaymentId.test(provider_payment_id) ||
      refund_receipt !== `ZG-I-${refund_id.toLowerCase().replaceAll('-', '')}` ||
      (provider_refund_id === null && status !== 'pending') ||
      (provider_refund_id !== null && (typeof provider_refund_id !== 'string' || !providerRefundId.test(provider_refund_id)))) {
    throw new PaymentFault(503, 'refund_pending');
  }
  const selection = inquiry.selection;
  if (selection && (product_id !== selection.productId || quantity !== selection.quantity || reason !== selection.reason)) {
    throw new PaymentFault(503, 'refund_pending');
  }
  return {
    refundId: refund_id, orderId: order_id, requestId: request_id, productId: product_id,
    quantity, reason, status, amountPaise: amount_paise, paymentId: provider_payment_id,
    providerRefundId: provider_refund_id, receipt: refund_receipt
  };
}

function view(refund: ItemRefund) {
  const { refundId, orderId, requestId, productId, quantity, reason, status, amountPaise } = refund;
  return json({ refundId, orderId, requestId, productId, quantity, reason, status, amountPaise }, 200, cors);
}

const claimErrors: ReadonlyMap<string, number> = new Map([
  ['invalid_request', 400], ['forbidden', 403], ['refund_not_found', 404], ['not_refundable', 409],
  ['request_conflict', 409], ['refund_in_progress', 409], ['refund_quantity_exceeded', 409],
  ['refund_amount_exceeded', 409], ['refund_amount_too_small', 409]
]);

export function itemRefundHandler(config: ItemRefundConfig | null, fetcher: typeof fetch = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    if (!config || config.databaseUrl !== zooGetStagingOrigin || !testKeyId.test(config.razorpay.keyId)) {
      return json({ code: 'item_refund_disabled' }, 503, cors);
    }
    const { databaseUrl, serviceRoleKey } = config;

    async function rpc(name: string, args: Record<string, unknown>, inquiry: Inquiry) {
      const { response, data } = await fetchJson(fetcher, `${databaseUrl}/rest/v1/rpc/${name}`, {
        method: 'POST',
        headers: {
          apikey: serviceRoleKey, Authorization: `Bearer ${serviceRoleKey}`, 'Content-Type': 'application/json'
        },
        body: JSON.stringify(args), redirect: 'error'
      });
      if (response.ok) return parseRefund(data, inquiry);
      const error = fields(data);
      if (error.code === 'P0001' && typeof error.message === 'string') {
        const status = claimErrors.get(error.message);
        if (status !== undefined) throw new PaymentFault(status, error.message);
      }
      throw new PaymentFault(503, 'refund_pending');
    }

    try {
      const inquiry = parseInquiry(parseJson(await readBody(request, 1024)));
      const actorId = await signedInPaymentUser(fetcher, databaseUrl, config.anonKey, request);
      const { orderId, requestId, selection } = inquiry;
      const refund = await rpc('staging_hub_item_refund_v1', {
        p_actor_id: actorId, p_order_id: orderId, p_request_id: requestId,
        p_product_id: selection?.productId ?? null, p_quantity: selection?.quantity ?? null,
        p_reason: selection?.reason ?? null
      }, inquiry);
      if (refund.status !== 'pending') return view(refund);

      try {
        const verified = await reconcileTestRefund(config.razorpay, fetcher, {
          amountPaise: refund.amountPaise, paymentId: refund.paymentId,
          refundId: refund.providerRefundId, receipt: refund.receipt
        }, 'partial');
        const saved = await rpc('record_staging_item_refund_v1', {
          p_refund_id: refund.refundId, p_provider_payment_id: refund.paymentId, p_provider_refund_id: verified.id,
          p_amount_paise: refund.amountPaise, p_status: verified.status
        }, { ...inquiry, selection: refund });
        if (saved.refundId === refund.refundId && saved.providerRefundId === verified.id &&
            saved.paymentId === refund.paymentId && saved.amountPaise === refund.amountPaise) {
          return view(saved);
        }
      } catch {
        // Retain the durable claim after an interrupted provider call or write-back.
      }
      return view(refund);
    } catch (error) {
      return failure(error, cors);
    }
  };
}
