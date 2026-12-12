import { cancellationConfig } from './order-cancellation.ts';
import {
  failure, fetchJson, json, parseJson, PaymentFault, readBody, signedInPaymentUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import {
  isProviderRefundStatus, providerRefundId, reconcileTestRefund, type ProviderRefundStatus
} from './razorpay-refund.ts';
import { providerPaymentId, testKeyId } from './razorpay.ts';

type CaptureRefundConfig = NonNullable<ReturnType<typeof cancellationConfig>>;
type CaptureRefund = {
  caseId: string;
  status: ProviderRefundStatus;
  amountPaise: number;
  paymentId: string;
  refundId: string | null;
  receipt: string;
};

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

const claimErrors: ReadonlyMap<string, number> = new Map([
  ['invalid_request', 400], ['forbidden', 403], ['refund_not_started', 409]
]);

export function captureRefundConfig(env: (key: string) => string | undefined): CaptureRefundConfig | null {
  return env('ZOOGET_ENABLE_RAZORPAY_TEST_CAPTURE_REFUNDS') === '1' ? cancellationConfig(env) : null;
}

function fields(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

function parseRefund(data: unknown, caseId: string): CaptureRefund {
  if (Array.isArray(data) && data.length === 0) throw new PaymentFault(404, 'refund_not_found');
  const row = Array.isArray(data) && data.length === 1 ? fields(data[0]) : {};
  const { case_id, amount_paise, status, provider_payment_id, provider_refund_id, refund_receipt } = row;
  if (case_id !== caseId ||
      typeof amount_paise !== 'number' || !Number.isSafeInteger(amount_paise) || amount_paise < 100 ||
      !isProviderRefundStatus(status) ||
      typeof provider_payment_id !== 'string' || !providerPaymentId.test(provider_payment_id) ||
      (provider_refund_id === null && status !== 'pending') ||
      (provider_refund_id !== null && (typeof provider_refund_id !== 'string' || !providerRefundId.test(provider_refund_id))) ||
      refund_receipt !== `ZG-L-${caseId.replaceAll('-', '')}`) {
    throw new PaymentFault(503, 'refund_pending');
  }
  return {
    caseId, amountPaise: amount_paise, status, paymentId: provider_payment_id,
    refundId: provider_refund_id, receipt: refund_receipt
  };
}

function view({ caseId, status, amountPaise }: CaptureRefund) {
  return json({ caseId, status, amountPaise }, 200, cors);
}

export function captureRefundHandler(config: CaptureRefundConfig | null, fetcher: typeof fetch = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    if (!config || config.databaseUrl !== zooGetStagingOrigin || !testKeyId.test(config.razorpay.keyId)) {
      return json({ code: 'capture_refund_disabled' }, 503, cors);
    }
    const { databaseUrl, serviceRoleKey } = config;

    async function rpc(name: string, args: Record<string, unknown>, caseId: string) {
      const { response, data } = await fetchJson(fetcher, `${databaseUrl}/rest/v1/rpc/${name}`, {
        method: 'POST',
        headers: {
          apikey: serviceRoleKey, Authorization: `Bearer ${serviceRoleKey}`, 'Content-Type': 'application/json'
        },
        body: JSON.stringify(args), redirect: 'error'
      });
      if (response.ok) return parseRefund(data, caseId);
      const error = fields(data);
      if (error.code === '42501') throw new PaymentFault(403, 'forbidden');
      if (error.code === 'P0001' && typeof error.message === 'string') {
        const status = claimErrors.get(error.message);
        if (status !== undefined) throw new PaymentFault(status, error.message);
      }
      throw new PaymentFault(503, 'refund_pending');
    }

    try {
      const { action, caseId: providedId, ...extra } = parseJson(await readBody(request, 1024));
      if ((action !== 'refund' && action !== 'status') ||
          typeof providedId !== 'string' || !uuid.test(providedId) || Object.keys(extra).length > 0) {
        throw new PaymentFault(400, 'invalid_request');
      }
      const caseId = providedId.toLowerCase();
      const actorId = await signedInPaymentUser(fetcher, databaseUrl, config.anonKey, request);
      const refund = await rpc('staging_capture_refund_v1', {
        p_actor_id: actorId, p_case_id: caseId, p_start: action === 'refund'
      }, caseId);
      if (refund.status !== 'pending') return view(refund);

      try {
        const verified = await reconcileTestRefund(config.razorpay, fetcher, refund);
        const saved = await rpc('record_staging_capture_refund_v1', {
          p_case_id: caseId, p_provider_payment_id: refund.paymentId, p_provider_refund_id: verified.id,
          p_amount_paise: refund.amountPaise, p_status: verified.status
        }, caseId);
        if (saved.refundId === verified.id && saved.paymentId === refund.paymentId &&
            saved.amountPaise === refund.amountPaise) {
          return view(saved);
        }
      } catch {
        // The durable claim allows a later request to recover after an uncertain provider response or write-back.
      }
      return view(refund);
    } catch (error) {
      if (!(error instanceof PaymentFault) || error.code === 'payment_pending') {
        return json({ code: 'refund_pending' }, 503, cors);
      }
      return failure(error, cors);
    }
  };
}
