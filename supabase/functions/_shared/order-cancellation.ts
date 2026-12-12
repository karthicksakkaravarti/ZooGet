import { paymentConfig } from './checkout-payment.ts';
import {
  failure, fetchJson, json, parseJson, PaymentFault, readBody, signedInPaymentUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import {
  isProviderRefundStatus, providerRefundId, reconcileTestRefund, refundReceipt, type ProviderRefundStatus
} from './razorpay-refund.ts';
import { providerPaymentId, testKeyId } from './razorpay.ts';

type CancellationConfig = NonNullable<ReturnType<typeof paymentConfig>>;

type Refund = {
  orderId: string;
  status: ProviderRefundStatus;
  amountPaise: number;
  paymentId: string;
  refundId: string | null;
  receipt: string;
};

type Cancellation = Refund | { orderId: string; status: 'not_required'; amountPaise: 0 };

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

export function cancellationConfig(env: (key: string) => string | undefined): CancellationConfig | null {
  return env('ZOOGET_ENABLE_RAZORPAY_TEST_REFUNDS') === '1' ? paymentConfig(env) : null;
}

function object(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

function parseCancellation(data: unknown, orderId: string): Cancellation {
  if (Array.isArray(data) && data.length === 0) throw new PaymentFault(404, 'order_not_found');
  const row = Array.isArray(data) && data.length === 1 ? object(data[0]) : {};
  const { order_id, refund_status, refund_amount_paise, provider_payment_id, provider_refund_id, refund_receipt } = row;
  if (order_id === orderId && refund_status === 'not_required' && refund_amount_paise === 0 &&
      provider_payment_id === null && provider_refund_id === null && refund_receipt === null) {
    return { orderId, status: refund_status, amountPaise: 0 };
  }
  if (order_id !== orderId || !isProviderRefundStatus(refund_status) ||
      typeof refund_amount_paise !== 'number' || !Number.isSafeInteger(refund_amount_paise) || refund_amount_paise < 100 ||
      typeof provider_payment_id !== 'string' || !providerPaymentId.test(provider_payment_id) ||
      typeof refund_receipt !== 'string' || !refundReceipt.test(refund_receipt) ||
      (provider_refund_id === null && refund_status !== 'pending') ||
      (provider_refund_id !== null && (typeof provider_refund_id !== 'string' || !providerRefundId.test(provider_refund_id)))) {
    throw new PaymentFault(503, 'refund_pending');
  }
  return {
    orderId, status: refund_status, amountPaise: refund_amount_paise,
    paymentId: provider_payment_id, refundId: provider_refund_id, receipt: refund_receipt
  };
}

function view(cancellation: Cancellation) {
  return json({
    orderId: cancellation.orderId, status: 'cancelled', refundStatus: cancellation.status,
    refundAmountPaise: cancellation.amountPaise
  }, 200, cors);
}

export function orderCancellationHandler(config: CancellationConfig | null, fetcher: typeof fetch = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    if (!config || config.databaseUrl !== zooGetStagingOrigin || !testKeyId.test(config.razorpay.keyId)) {
      return json({ code: 'cancellation_disabled' }, 503, cors);
    }
    const { databaseUrl, serviceRoleKey } = config;

    async function rpc(name: string, args: Record<string, unknown>, orderId: string) {
      const { response, data } = await fetchJson(fetcher, `${databaseUrl}/rest/v1/rpc/${name}`, {
        method: 'POST',
        headers: {
          apikey: serviceRoleKey, Authorization: `Bearer ${serviceRoleKey}`,
          'Content-Type': 'application/json'
        },
        body: JSON.stringify(args), redirect: 'error'
      });
      if (!response.ok) {
        const { code, message } = object(data);
        if (code === 'P0001') {
          if (message === 'forbidden') throw new PaymentFault(403, message);
          if (message === 'order_not_found') throw new PaymentFault(404, message);
          if (message === 'not_cancelled' || message === 'not_cancellable') throw new PaymentFault(409, message);
        }
        throw new PaymentFault(503, 'refund_pending');
      }
      return parseCancellation(data, orderId);
    }

    try {
      const { action, orderId: rawId, ...extra } = parseJson(await readBody(request, 1024));
      if ((action !== 'cancel' && action !== 'status') ||
          typeof rawId !== 'string' || !uuid.test(rawId) || Object.keys(extra).length > 0) {
        throw new PaymentFault(400, 'invalid_request');
      }
      const orderId = rawId.toLowerCase();
      const userId = await signedInPaymentUser(fetcher, config.databaseUrl, config.anonKey, request);
      const cancellation = await rpc('staging_order_cancellation_v1', {
        p_user_id: userId, p_order_id: orderId, p_cancel: action === 'cancel'
      }, orderId);
      if (cancellation.status !== 'pending') return view(cancellation);

      try {
        const verified = await reconcileTestRefund(config.razorpay, fetcher, cancellation);
        const recorded = await rpc('record_staging_order_refund_v1', {
          p_order_id: orderId, p_provider_payment_id: cancellation.paymentId, p_provider_refund_id: verified.id,
          p_refund_amount_paise: cancellation.amountPaise, p_refund_status: verified.status
        }, orderId);
        if (recorded.status !== 'not_required' && recorded.refundId === verified.id &&
            recorded.paymentId === cancellation.paymentId && recorded.receipt === cancellation.receipt &&
            recorded.amountPaise === cancellation.amountPaise) return view(recorded);
      } catch {
        // Keep recovery available after cancellation commits even if Razorpay or the write-back is unavailable.
      }
      return view(cancellation);
    } catch (error) {
      return failure(error, cors);
    }
  };
}
