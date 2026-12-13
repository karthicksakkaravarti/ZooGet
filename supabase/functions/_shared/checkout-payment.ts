import {
  failure, fetchJson, json, parseJson, PaymentFault, readBody, record, signedInPaymentUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import { measurePaymentOperation, paymentFailureOutcome, type PaymentAction, type PaymentMeasurementSink } from './payment-measurement.ts';
import {
  parsePayment, providerOrderId, providerPaymentId, razorpay, testKeyId, verifyCheckoutSignature, verifySignature,
  type RazorpayConfig, type VerifiedPayment
} from './razorpay.ts';

type PaymentConfig = {
  databaseUrl: string;
  anonKey: string;
  serviceRoleKey: string;
  razorpay: RazorpayConfig;
  enqueueWebhookCaptures: boolean;
};

type PaymentStatus = 'pending' | 'confirmed' | 'refund_required';

type Attempt = {
  reservationId: string;
  receipt: string;
  amountPaise: number;
  providerOrderId: string | null;
  status: PaymentStatus;
  orderId: string | null;
};

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

export function paymentConfig(env: (key: string) => string | undefined): PaymentConfig | null {
  const databaseUrl = env('SUPABASE_URL')?.trim().replace(/\/+$/, '');
  const anonKey = env('SUPABASE_ANON_KEY')?.trim();
  const serviceRoleKey = env('SUPABASE_SERVICE_ROLE_KEY')?.trim();
  const keyId = env('RAZORPAY_TEST_KEY_ID')?.trim();
  const keySecret = env('RAZORPAY_TEST_KEY_SECRET')?.trim();
  const webhookSecret = env('RAZORPAY_TEST_WEBHOOK_SECRET')?.trim();
  if (databaseUrl !== zooGetStagingOrigin || env('ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS') !== '1' ||
      !anonKey || !serviceRoleKey || !keyId || !testKeyId.test(keyId) || !keySecret || !webhookSecret) return null;
  return {
    databaseUrl, anonKey, serviceRoleKey, razorpay: { keyId, keySecret, webhookSecret },
    enqueueWebhookCaptures: env('ZOOGET_ENABLE_RAZORPAY_WEBHOOK_QUEUE') === '1'
  };
}

function parseAttempt(data: unknown): Attempt | null {
  if (Array.isArray(data) && data.length === 0) return null;
  const row = Array.isArray(data) && data.length === 1 ? record(data[0]) : {};
  const { reservation_id, receipt, amount_paise, provider_order_id, status, order_id } = row;
  if (typeof reservation_id !== 'string' || !uuid.test(reservation_id) || typeof receipt !== 'string' ||
      !/^[A-Za-z0-9_-]{1,40}$/.test(receipt) || typeof amount_paise !== 'number' || !Number.isSafeInteger(amount_paise) ||
      amount_paise < 100 || (provider_order_id !== null && (typeof provider_order_id !== 'string' || !providerOrderId.test(provider_order_id))) ||
      (status !== 'pending' && status !== 'confirmed' && status !== 'refund_required') ||
      (status === 'confirmed' ? typeof order_id !== 'string' || !uuid.test(order_id) : order_id !== null)) {
    throw new PaymentFault(503, 'payment_pending');
  }
  return {
    reservationId: reservation_id, receipt, amountPaise: amount_paise, providerOrderId: provider_order_id,
    status, orderId: typeof order_id === 'string' ? order_id : null
  };
}

function checkoutDatabase(config: PaymentConfig, fetcher: typeof fetch) {
  function postRpc(name: string, body: Record<string, unknown>) {
    return fetchJson(fetcher, `${config.databaseUrl}/rest/v1/rpc/${name}`, {
      method: 'POST',
      headers: {
        apikey: config.serviceRoleKey,
        Authorization: `Bearer ${config.serviceRoleKey}`,
        'Content-Type': 'application/json'
      },
      body: JSON.stringify(body)
    });
  }

  async function rpc(name: string, body: Record<string, unknown>) {
    const { response, data } = await postRpc(name, body);
    if (!response.ok) {
      const error = data && typeof data === 'object' ? data as Record<string, unknown> : {};
      if (error.code === 'P0001' && error.message === 'forbidden') throw new PaymentFault(403, 'forbidden');
      if (error.code === 'P0001' && ['reservation_expired', 'outside_zone'].includes(String(error.message))) {
        throw new PaymentFault(409, 'reservation_expired');
      }
      if (error.code === 'P0001' && error.message === 'checkout_closed') throw new PaymentFault(409, 'payment_disabled');
      if (error.code === 'P0001' && ['payment_mismatch', 'payment_conflict'].includes(String(error.message))) {
        throw new PaymentFault(409, 'payment_mismatch');
      }
      throw new PaymentFault(503, 'payment_pending');
    }
    return parseAttempt(data);
  }

  function captureParams(payment: VerifiedPayment) {
    return {
      p_provider_order_id: payment.orderId, p_provider_payment_id: payment.id,
      p_amount_paise: payment.amountPaise, p_currency: payment.currency
    };
  }

  return {
    attempt: (userId: string, reservationId: string, prepare = false) => rpc('staging_razorpay_checkout_attempt_v1', {
      p_user_id: userId, p_reservation_id: reservationId, p_prepare: prepare
    }),
    bind: (userId: string, attempt: Attempt, id: string) => rpc('bind_checkout_payment_v1', {
      p_user_id: userId, p_reservation_id: attempt.reservationId, p_provider_order_id: id,
      p_amount_paise: attempt.amountPaise, p_currency: 'INR'
    }),
    recordCapture: (payment: VerifiedPayment) => rpc('record_staging_razorpay_capture_v1', captureParams(payment)),
    async enqueueCapture(payment: VerifiedPayment) {
      const { response, data } = await postRpc('enqueue_staging_razorpay_capture_v1', captureParams(payment));
      if (!response.ok) {
        const error = data && typeof data === 'object' ? data as Record<string, unknown> : {};
        if (error.code === 'P0001' && error.message === 'payment_mismatch') {
          throw new PaymentFault(409, 'payment_mismatch');
        }
        throw new PaymentFault(503, 'payment_pending');
      }
      if (data !== 'queued' && data !== 'acknowledged' && data !== 'refund_required' &&
          data !== 'needs_review' && data !== 'unmatched') throw new PaymentFault(503, 'payment_pending');
      return data;
    }
  };
}

function view(attempt: Attempt, gatewayKey?: string) {
  return {
    reservationId: attempt.reservationId, status: attempt.status, orderId: attempt.orderId,
    amountPaise: attempt.amountPaise, currency: 'INR',
    gateway: gatewayKey && attempt.status === 'pending' && attempt.providerOrderId
      ? { keyId: gatewayKey, orderId: attempt.providerOrderId } : null
  };
}

function matchPayment(attempt: Attempt, payment: VerifiedPayment) {
  if (payment.orderId !== attempt.providerOrderId || payment.amountPaise !== attempt.amountPaise) {
    throw new PaymentFault(409, 'payment_mismatch');
  }
}

export function checkoutPaymentHandler(
  config: PaymentConfig | null,
  fetcher: typeof fetch = fetch,
  sink?: PaymentMeasurementSink
) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    const measure = measurePaymentOperation('checkout-payment', sink);
    if (!config) return measure(json({ code: 'payment_disabled' }, 503, cors), 'unknown', 'configuration_disabled');

    let operation: PaymentAction = 'unknown';
    let phase: 'input' | 'dependency' = 'input';
    try {
      const input = parseJson(await readBody(request, 4096));
      const { action, reservationId: rawReservationId } = input;
      if (typeof rawReservationId !== 'string' || !uuid.test(rawReservationId) ||
          (action !== 'start' && action !== 'confirm' && action !== 'status')) {
        throw new PaymentFault(400, 'invalid_request');
      }
      const reservationId = rawReservationId.toLowerCase();
      operation = action;
      phase = 'dependency';

      const database = checkoutDatabase(config, fetcher);
      const gateway = razorpay(config.razorpay, fetcher);
      const userId = await signedInPaymentUser(fetcher, config.databaseUrl, config.anonKey, request);
      let attempt = await database.attempt(userId, reservationId, action === 'start');
      if (!attempt) throw new PaymentFault(404, 'reservation_expired');
      if (attempt.status !== 'pending') return measure(json(view(attempt), 200, cors), operation, attempt.status);

      if (action === 'start' && !attempt.providerOrderId) {
        const id = await gateway.ensureOrder(attempt.receipt, attempt.amountPaise);
        attempt = await database.bind(userId, attempt, id);
        if (!attempt || attempt.providerOrderId !== id) throw new PaymentFault(503, 'payment_pending');
      }

      if (action === 'confirm') {
        phase = 'input';
        const { providerOrderId: inputOrder, providerPaymentId: inputPayment, providerSignature } = input;
        if (!attempt.providerOrderId || inputOrder !== attempt.providerOrderId || typeof inputPayment !== 'string' ||
            !providerPaymentId.test(inputPayment) || typeof providerSignature !== 'string' ||
            !await verifyCheckoutSignature(config.razorpay.keySecret, attempt.providerOrderId, inputPayment, providerSignature)) {
          throw new PaymentFault(400, 'invalid_request');
        }
        phase = 'dependency';
        const payment = await gateway.getPayment(inputPayment);
        matchPayment(attempt, payment);
        if (payment.id !== inputPayment) throw new PaymentFault(409, 'payment_mismatch');
        if (payment.captured) {
          attempt = await database.recordCapture(payment);
          if (!attempt) throw new PaymentFault(503, 'payment_pending');
        }
      } else if (attempt.status === 'pending' && attempt.providerOrderId) {
        const captures = await gateway.listCapturedPayments(attempt.providerOrderId);
        for (const payment of captures) {
          matchPayment(attempt, payment);
          if (!payment.captured || !await database.recordCapture(payment)) throw new PaymentFault(503, 'payment_pending');
        }
        if (captures.length) {
          attempt = await database.attempt(userId, reservationId);
          if (!attempt) throw new PaymentFault(503, 'payment_pending');
        }
      }

      return measure(json(view(attempt, action === 'start' ? config.razorpay.keyId : undefined), 200, cors), operation, attempt.status);
    } catch (error) {
      return measure(failure(error, cors), operation, paymentFailureOutcome(error, phase));
    }
  };
}

export function razorpayWebhookHandler(
  config: PaymentConfig | null,
  fetcher: typeof fetch = fetch,
  sink?: PaymentMeasurementSink
) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405);
    const measure = measurePaymentOperation('razorpay-webhook', sink);
    if (!config) return measure(json({ code: 'payment_disabled' }, 503), 'unknown', 'configuration_disabled');

    let operation: PaymentAction = 'unknown';
    let phase: 'input' | 'dependency' = 'input';
    try {
      const bytes = await readBody(request, 65_536);
      if (!await verifySignature(config.razorpay.webhookSecret, bytes, request.headers.get('x-razorpay-signature'))) {
        return measure(json({ code: 'unauthorized' }, 401), operation, 'signature_rejected');
      }
      const event = parseJson(bytes);
      if (event.event !== 'payment.captured') {
        return measure(json({ received: true }), 'other', 'ignored');
      }
      operation = 'capture';
      const payment = parsePayment(record(record(event.payload).payment).entity);
      if (!payment.captured) throw new PaymentFault(409, 'payment_mismatch');
      // An account-level webhook also sees captures from other Test Mode integrations.
      // ZooGet hands the browser an order only after binding it. A capture replay for
      // a bound order is deduplicated by the payment ID in the database.
      phase = 'dependency';
      const database = checkoutDatabase(config, fetcher);
      if (config.enqueueWebhookCaptures) {
        const outcome = await database.enqueueCapture(payment);
        return measure(json({ received: true }), operation, outcome, event.created_at);
      }
      const attempt = await database.recordCapture(payment);
      if (!attempt) return measure(json({ received: true }), operation, 'unmatched');

      const outcome = attempt.status === 'refund_required' ? 'refund_required' : 'acknowledged';
      return measure(json({ received: true }), operation, outcome, event.created_at);
    } catch (error) {
      return measure(failure(error), operation, paymentFailureOutcome(error, phase));
    }
  };
}
