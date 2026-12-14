import { failure, json, parseJson, PaymentFault, readBody, signedInPilotStaffUser, uuid, zooGetStagingOrigin } from './payment-http.ts';
import { pilotPaymentRpc, pilotRazorpayConfig, type PilotPaymentConfig } from './pilot-payment-config.ts';
import {
  cancellationDatabaseFault, isCancellationTimestamp, parseCancellation, pilotCancellationCors, reconcileOrderCancellation, refundPending
} from './pilot-order-cancellation.ts';
import { liveKeyId } from './razorpay.ts';

type SafetyCancellationRequest = { orderId: string } & (
  { action: 'cancel'; requestId: string; incidentReference: string; holdKind?: 'lot_date' | 'lot_recall' } |
  { action: 'cancel'; requestId: string; incidentReference: string; holdKind: 'stock_shortage'; stockCaseId: string; expectedUpdatedAt: string } |
  { action: 'retry' | 'status' }
);

function canonicalUuid(value: unknown): value is string {
  return typeof value === 'string' && value.length === 36 && value === value.toLowerCase() && uuid.test(value);
}

function parseRequest(body: Record<string, unknown>): SafetyCancellationRequest {
  const { action, orderId, requestId, incidentReference: rawReference, holdKind, stockCaseId, expectedUpdatedAt } = body;
  if (canonicalUuid(orderId)) {
    const fields = Object.keys(body).length;
    if ((action === 'retry' || action === 'status') && fields === 2) return { action, orderId };
    if (action === 'cancel' && canonicalUuid(requestId) && typeof rawReference === 'string') {
      const incidentReference = rawReference.trim();
      if (/^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$/.test(incidentReference)) {
        const intent = { action, orderId, requestId, incidentReference } as const;
        if (fields === 4 && holdKind === undefined) return intent;
        if (fields === 5 && (holdKind === 'lot_date' || holdKind === 'lot_recall')) return { ...intent, holdKind };
        if (fields === 7 && holdKind === 'stock_shortage' && canonicalUuid(stockCaseId) && isCancellationTimestamp(expectedUpdatedAt)) {
          return { ...intent, holdKind, stockCaseId, expectedUpdatedAt };
        }
      }
    }
  }
  throw new PaymentFault(400, 'invalid_request');
}

export function pilotSafetyOrderCancellationConfig(env: (key: string) => string | undefined) {
  return env('ZOOGET_ENABLE_RAZORPAY_PILOT_SAFETY_ORDER_CANCELLATIONS') === '1' ? pilotRazorpayConfig(env) : null;
}

function safetyCancellationDatabaseFault(data: unknown) {
  const error = data && typeof data === 'object' ? data as Record<string, unknown> : {};
  if (error.code === 'P0001' && error.message === 'request_conflict') return new PaymentFault(409, 'request_conflict');
  return cancellationDatabaseFault(data);
}

export function pilotSafetyOrderCancellationHandler(config: PilotPaymentConfig | null, fetcher: typeof fetch = fetch) {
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
      const input = parseRequest(parseJson(await readBody(request, 1024)));
      const actorId = await signedInPilotStaffUser(fetcher, config.databaseUrl, config.anonKey, request);
      const scope = { p_actor_id: actorId, p_order_id: input.orderId };
      const holdKind = input.action === 'cancel' ? input.holdKind : undefined;
      const cancellationRpc = holdKind === 'stock_shortage' ? 'pilot_safety_order_cancellation_v3' :
        holdKind === undefined ? 'pilot_safety_order_cancellation_v1' : 'pilot_safety_order_cancellation_v2';
      const evidence = input.action === 'cancel'
        ? {
          p_request_id: input.requestId, p_incident_reference: input.incidentReference,
          ...(input.holdKind === undefined ? {} : { p_hold_kind: input.holdKind }),
          ...(input.holdKind === 'stock_shortage' ? {
            p_stock_case_id: input.stockCaseId, p_expected_updated_at: input.expectedUpdatedAt
          } : {})
        }
        : {};

      async function rpc(name: typeof cancellationRpc | 'record_pilot_safety_order_refund_v1', args: Record<string, unknown>) {
        const { response, data } = await pilotPaymentRpc(credentials, fetcher, name, { ...args, ...scope });
        if (!response.ok) throw safetyCancellationDatabaseFault(data);
        return parseCancellation(data, input.orderId);
      }

      const action = input.action === 'cancel' ? 'prepare' : input.action === 'retry' ? 'resume' : 'status';
      const original = await rpc(cancellationRpc, { p_action: action, ...evidence });
      const authorize = input.action === 'status' ? undefined : () => rpc(cancellationRpc, {
        p_action: input.action === 'retry' ? 'authorize_resume' : 'authorize', ...evidence
      });
      return await reconcileOrderCancellation(config.razorpay, fetcher, original, authorize,
        args => rpc('record_pilot_safety_order_refund_v1', args));
    } catch (error) {
      return failure(error instanceof PaymentFault && error.code !== 'payment_pending' ? error : refundPending(), cors);
    }
  };
}
