import {
  failure, json, parseJson, PaymentFault, readBody, signedInPaymentUser, uuid
} from './payment-http.ts';
import {
  measurePaymentOperation, paymentFailureOutcome, type PaymentAction, type PaymentMeasurementSink
} from './payment-measurement.ts';
import { pilotPaymentRpc, type PilotPaymentConfig } from './pilot-payment-config.ts';
import {
  providerOrderId, providerPaymentId, razorpay, verifyCheckoutSignature, type VerifiedPayment
} from './razorpay.ts';

export { pilotPaymentConfig } from './pilot-payment-config.ts';

type CheckoutScope = { reservationId: string; quoteId: string };
type CheckoutRequest = CheckoutScope & (
  { action: 'start' | 'status' } |
  { action: 'confirm'; providerOrderId: string; providerPaymentId: string; providerSignature: string }
);

type Attempt = CheckoutScope & {
  receipt: string;
  amountPaise: number;
  currency: 'INR';
  providerOrderId: string | null;
  status: 'pending' | 'confirmed' | 'refund_required';
  orderId: string | null;
};

const signaturePattern = /^[0-9a-f]{64}$/i;
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

function parseCheckoutRequest(input: Record<string, unknown>): CheckoutRequest {
  const { action, reservationId, quoteId, providerOrderId: order, providerPaymentId: payment, providerSignature } = input;
  if (typeof reservationId !== 'string' || !uuid.test(reservationId) ||
      typeof quoteId !== 'string' || !uuid.test(quoteId)) {
    throw new PaymentFault(400, 'invalid_request');
  }
  const scope = { reservationId: reservationId.toLowerCase(), quoteId: quoteId.toLowerCase() };
  const fields = Object.keys(input).length;
  if ((action === 'start' || action === 'status') && fields === 3) return { ...scope, action };
  if (action === 'confirm' && fields === 6 && typeof order === 'string' && providerOrderId.test(order) &&
      typeof payment === 'string' && providerPaymentId.test(payment) &&
      typeof providerSignature === 'string' && signaturePattern.test(providerSignature)) {
    return { ...scope, action, providerOrderId: order, providerPaymentId: payment, providerSignature };
  }
  throw new PaymentFault(400, 'invalid_request');
}

function parseAttempt(data: unknown, scope: CheckoutScope): Attempt | null {
  if (Array.isArray(data) && data.length === 0) return null;
  if (!Array.isArray(data) || data.length !== 1 || !data[0] || typeof data[0] !== 'object' || Array.isArray(data[0])) {
    throw new PaymentFault(503, 'payment_pending');
  }
  const { reservation_id, quote_id, receipt, amount_paise, currency, provider_order_id, status, order_id } = data[0];
  if (reservation_id !== scope.reservationId || quote_id !== scope.quoteId ||
      typeof receipt !== 'string' || !/^[A-Za-z0-9_-]{1,40}$/.test(receipt) ||
      typeof amount_paise !== 'number' || !Number.isSafeInteger(amount_paise) || amount_paise < 100 || currency !== 'INR' ||
      (provider_order_id !== null && (typeof provider_order_id !== 'string' || !providerOrderId.test(provider_order_id))) ||
      (status !== 'pending' && status !== 'confirmed' && status !== 'refund_required') ||
      (status !== 'pending' && provider_order_id === null) ||
      (status === 'confirmed' ? typeof order_id !== 'string' || !uuid.test(order_id) : order_id !== null)) {
    throw new PaymentFault(503, 'payment_pending');
  }
  return {
    reservationId: scope.reservationId, quoteId: scope.quoteId, receipt, amountPaise: amount_paise, currency,
    providerOrderId: provider_order_id, status, orderId: order_id
  };
}

function databaseFault(data: unknown): PaymentFault {
  const error = data && typeof data === 'object' ? data as Record<string, unknown> : {};
  if (error.code === 'P0001') {
    if (error.message === 'forbidden') return new PaymentFault(403, 'forbidden');
    if (error.message === 'payment_conflict') return new PaymentFault(409, 'payment_mismatch');
    if (error.message === 'checkout_closed' || error.message === 'reservation_expired' ||
        error.message === 'quote_required' || error.message === 'quote_mismatch' || error.message === 'payment_mismatch') {
      return new PaymentFault(409, error.message);
    }
  }
  return new PaymentFault(503, 'payment_pending');
}

function paymentDatabase(config: PilotPaymentConfig, fetcher: typeof fetch, userId: string, scope: CheckoutScope) {
  const params = { p_user_id: userId, p_reservation_id: scope.reservationId, p_quote_id: scope.quoteId };
  async function rpc(name: Parameters<typeof pilotPaymentRpc>[2], body: Record<string, unknown>) {
    const { response, data } = await pilotPaymentRpc(config, fetcher, name, body);
    if (!response.ok) throw databaseFault(data);
    return parseAttempt(data, scope);
  }
  return {
    attempt: (prepare = false) => rpc('pilot_checkout_payment_attempt_v1', { ...params, p_prepare: prepare }),
    bind: (orderId: string) => rpc('pilot_bind_checkout_payment_v1', { ...params, p_provider_order_id: orderId }),
    capture: (payment: VerifiedPayment) => rpc('pilot_record_checkout_capture_v1', {
      p_provider_order_id: payment.orderId, p_provider_payment_id: payment.id,
      p_amount_paise: payment.amountPaise, p_currency: payment.currency
    })
  };
}

function sameBinding(next: Attempt | null, previous: Attempt, orderId: string): Attempt {
  if (!next || next.providerOrderId !== orderId || next.amountPaise !== previous.amountPaise ||
      next.currency !== previous.currency || next.receipt !== previous.receipt) {
    throw new PaymentFault(503, 'payment_pending');
  }
  return next;
}

function matchPayment(payment: VerifiedPayment, attempt: Attempt) {
  if (payment.orderId !== attempt.providerOrderId || payment.amountPaise !== attempt.amountPaise ||
      payment.currency !== attempt.currency) throw new PaymentFault(409, 'payment_mismatch');
}

function paymentView(attempt: Attempt, gatewayKey?: string) {
  return json({
    mode: 'live',
    reservationId: attempt.reservationId,
    quoteId: attempt.quoteId,
    amountPaise: attempt.amountPaise,
    currency: attempt.currency,
    status: attempt.status,
    orderId: attempt.orderId,
    gateway: gatewayKey && attempt.status === 'pending' && attempt.providerOrderId
      ? { keyId: gatewayKey, orderId: attempt.providerOrderId } : null
  }, 200, cors);
}

function pilotFailureOutcome(error: unknown, phase: 'input' | 'dependency') {
  if (error instanceof PaymentFault) {
    if (error.code === 'checkout_closed') return 'checkout_paused';
    if (error.code === 'quote_required') return 'expected_denial';
    if (error.code === 'quote_mismatch') return 'integrity_failure';
  }
  return paymentFailureOutcome(error, phase);
}

export function pilotCheckoutPaymentHandler(
  config: PilotPaymentConfig | null,
  fetcher: typeof fetch = fetch,
  sink?: PaymentMeasurementSink
) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    const measure = measurePaymentOperation('pilot-checkout-payment', sink);
    if (!config) return measure(json({ code: 'payment_disabled' }, 503, cors), 'unknown', 'configuration_disabled');

    let operation: PaymentAction = 'unknown';
    let phase: 'input' | 'dependency' = 'input';
    const respond = (attempt: Attempt, gatewayKey?: string) =>
      measure(paymentView(attempt, gatewayKey), operation, attempt.status);
    try {
      const action = parseCheckoutRequest(parseJson(await readBody(request, 4096)));
      operation = action.action;
      phase = 'dependency';
      const userId = await signedInPaymentUser(fetcher, config.databaseUrl, config.anonKey, request);
      const database = paymentDatabase(config, fetcher, userId, action);
      const gateway = razorpay(config.razorpay, fetcher);
      let attempt = await database.attempt(action.action === 'start');
      if (!attempt) throw new PaymentFault(404, 'reservation_expired');

      if (action.action === 'confirm') {
        phase = 'input';
        if (!attempt.providerOrderId || action.providerOrderId !== attempt.providerOrderId ||
            !await verifyCheckoutSignature(config.razorpay.keySecret, attempt.providerOrderId,
              action.providerPaymentId, action.providerSignature)) {
          throw new PaymentFault(400, 'invalid_request');
        }
        phase = 'dependency';
        const payment = await gateway.getPayment(action.providerPaymentId);
        matchPayment(payment, attempt);
        if (payment.id !== action.providerPaymentId) throw new PaymentFault(409, 'payment_mismatch');
        if (payment.captured) {
          attempt = sameBinding(await database.capture(payment), attempt, attempt.providerOrderId);
          if (attempt.status === 'pending') throw new PaymentFault(503, 'payment_pending');
        }
        return respond(attempt);
      }

      if (attempt.status !== 'pending') return respond(attempt);
      if (action.action === 'start' && !attempt.providerOrderId) {
        const providerId = await gateway.ensureOrder(attempt.receipt, attempt.amountPaise);
        attempt = sameBinding(await database.bind(providerId), attempt, providerId);
      }

      const orderId = attempt.providerOrderId;
      if (!orderId || attempt.status !== 'pending') return respond(attempt);
      const captures = await gateway.listCapturedPayments(orderId);
      for (const payment of captures) {
        matchPayment(payment, attempt);
        if (!payment.captured) throw new PaymentFault(409, 'payment_mismatch');
      }
      for (const payment of captures) {
        const captured = sameBinding(await database.capture(payment), attempt, orderId);
        if (captured.status === 'pending') throw new PaymentFault(503, 'payment_pending');
      }
      if (captures.length) {
        const settled = sameBinding(await database.attempt(), attempt, orderId);
        if (settled.status === 'pending') throw new PaymentFault(503, 'payment_pending');
        return respond(settled);
      }
      if (action.action === 'status') return respond(attempt);

      const providerStatus = await gateway.getOrder(orderId, attempt.receipt, attempt.amountPaise);
      if (providerStatus === 'paid') throw new PaymentFault(503, 'payment_pending');

      // A provider call can span a pause, quote expiry, or window close.
      // Recheck admission against the persisted binding before enabling Checkout.
      const ready = sameBinding(await database.attempt(true), attempt, orderId);
      return respond(ready, config.razorpay.keyId);
    } catch (error) {
      const clientError = phase === 'dependency' && error instanceof PaymentFault && error.code === 'invalid_request'
        ? new PaymentFault(503, 'payment_pending') : error;
      return measure(failure(clientError, cors), operation, pilotFailureOutcome(error, phase));
    }
  };
}
