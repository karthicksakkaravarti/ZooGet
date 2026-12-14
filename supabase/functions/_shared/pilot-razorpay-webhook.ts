import { failure, json, parseJson, PaymentFault, readBody, record } from './payment-http.ts';
import { measurePaymentOperation, paymentFailureOutcome, type PaymentAction, type PaymentMeasurementSink } from './payment-measurement.ts';
import { pilotPaymentProject, pilotPaymentRpc, type PilotPaymentConfig } from './pilot-payment-config.ts';
import { providerOrderId, providerPaymentId, verifySignature } from './razorpay.ts';

type PilotWebhookConfig = Pick<PilotPaymentConfig, 'databaseUrl' | 'serviceRoleKey'> & {
  accountId: string;
  webhookSecret: string;
};

export function pilotRazorpayWebhookConfig(env: (key: string) => string | undefined): PilotWebhookConfig | null {
  if (env('ZOOGET_ENABLE_RAZORPAY_PILOT_WEBHOOK') !== '1') return null;
  const project = pilotPaymentProject(env);
  const accountId = env('RAZORPAY_LIVE_ACCOUNT_ID');
  const webhookSecret = env('RAZORPAY_LIVE_WEBHOOK_SECRET');
  if (!project || !accountId || !/^acc_[A-Za-z0-9]{1,64}$/.test(accountId) ||
      !webhookSecret || !/^[\x21-\x7e]+$/.test(webhookSecret) || webhookSecret === env('RAZORPAY_LIVE_KEY_SECRET')) {
    return null;
  }
  return { ...project, accountId, webhookSecret };
}

function captureArguments(event: Record<string, unknown>) {
  const entity = record(record(record(event.payload).payment).entity);
  const { id, order_id: orderId, amount, currency, status, captured } = entity;
  if (entity.entity !== 'payment' || typeof id !== 'string' || !providerPaymentId.test(id) ||
      status !== 'captured' || captured !== true || typeof amount !== 'number' || !Number.isSafeInteger(amount) || amount <= 0 ||
      typeof currency !== 'string' || !/^[A-Z]{3}$/.test(currency) ||
      (orderId !== null && (typeof orderId !== 'string' || !providerOrderId.test(orderId)))) {
    throw new PaymentFault(409, 'payment_mismatch');
  }
  // Account webhooks can include direct payments with no Razorpay order to reconcile.
  return orderId === null ? null : {
    p_provider_order_id: orderId, p_provider_payment_id: id, p_amount_paise: amount, p_currency: currency
  };
}

export function pilotRazorpayWebhookHandler(
  config: PilotWebhookConfig | null,
  fetcher: typeof fetch = fetch,
  sink?: PaymentMeasurementSink
) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405);
    const measure = measurePaymentOperation('pilot-razorpay-webhook', sink);
    if (!config) return measure(json({ code: 'payment_disabled' }, 503), 'unknown', 'configuration_disabled');

    let operation: PaymentAction = 'unknown';
    let phase: 'input' | 'dependency' = 'input';
    try {
      const bytes = await readBody(request, 65_536);
      if (!await verifySignature(config.webhookSecret, bytes, request.headers.get('x-razorpay-signature'))) {
        return measure(json({ code: 'unauthorized' }, 401), operation, 'signature_rejected');
      }
      const event = parseJson(bytes);
      if (event.account_id !== config.accountId) throw new PaymentFault(403, 'forbidden');
      if (event.entity !== 'event' || typeof event.event !== 'string' || !event.event) {
        throw new PaymentFault(400, 'invalid_request');
      }
      if (event.event !== 'payment.captured') return measure(json({ received: true }), 'other', 'ignored');

      operation = 'capture';
      const payment = captureArguments(event);
      if (!payment) return measure(json({ received: true }), operation, 'ignored');
      phase = 'dependency';
      const { response, data } = await pilotPaymentRpc(config, fetcher, 'pilot_receive_razorpay_capture_v1', payment);
      if (!response.ok) {
        const error = data && typeof data === 'object' ? data as Record<string, unknown> : {};
        if (error.code === 'P0001' && error.message === 'checkout_closed') throw new PaymentFault(503, 'payment_disabled');
        throw new PaymentFault(503, 'payment_pending');
      }
      if (data !== 'acknowledged' && data !== 'refund_required' && data !== 'unmatched' && data !== 'needs_review') {
        throw new PaymentFault(503, 'payment_pending');
      }
      // Every recognised outcome here has durable evidence, including unmatched captures.
      return measure(json({ received: true }), operation, data, event.created_at);
    } catch (error) {
      return measure(failure(error), operation, paymentFailureOutcome(error, phase));
    }
  };
}
