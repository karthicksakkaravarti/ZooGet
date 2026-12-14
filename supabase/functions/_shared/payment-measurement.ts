import { PaymentFault, zooGetStagingOrigin } from './payment-http.ts';

type PaymentEndpoint = 'checkout-payment' | 'razorpay-webhook' | 'pilot-checkout-payment' | 'pilot-razorpay-webhook';
export type PaymentAction = 'start' | 'confirm' | 'status' | 'capture' | 'other' | 'unknown';
type PaymentOutcome = 'pending' | 'confirmed' | 'refund_required' | 'expected_denial' | 'checkout_paused' |
  'configuration_disabled' | 'dependency_failure' | 'unexpected_failure' | 'integrity_failure' |
  'signature_rejected' | 'ignored' | 'unmatched' | 'acknowledged' | 'queued' | 'needs_review';

export type PaymentMeasurement = {
  event: 'zooget_payment_operation';
  endpoint: PaymentEndpoint;
  action: PaymentAction;
  outcome: PaymentOutcome;
  http_status: number;
  duration_ms: number;
  event_age_seconds?: number;
};

export type PaymentMeasurementSink = (measurement: PaymentMeasurement) => void;

// Razorpay can replay recent deliveries. Omit implausible durations from measurements.
const maximumEventAgeSeconds = 7 * 24 * 60 * 60;

export function measurePaymentOperation(endpoint: PaymentEndpoint, sink?: PaymentMeasurementSink) {
  const startedAt = performance.now();
  const arrivalSeconds = Math.floor(Date.now() / 1_000);

  return (response: Response, action: PaymentAction, outcome: PaymentOutcome, eventCreatedAt?: unknown) => {
    if (!sink) return response;

    const measurement: PaymentMeasurement = {
      event: 'zooget_payment_operation', endpoint, action, outcome, http_status: response.status,
      duration_ms: Math.max(0, Math.round(performance.now() - startedAt))
    };
    if ((endpoint === 'razorpay-webhook' || endpoint === 'pilot-razorpay-webhook') && action === 'capture' &&
        (outcome === 'acknowledged' || outcome === 'refund_required' || outcome === 'queued' || outcome === 'needs_review') &&
        typeof eventCreatedAt === 'number' && Number.isSafeInteger(eventCreatedAt) && eventCreatedAt > 0) {
      const age = arrivalSeconds - eventCreatedAt;
      if (age >= 0 && age <= maximumEventAgeSeconds) measurement.event_age_seconds = age;
    }

    try {
      void Promise.resolve(sink(measurement)).catch(() => undefined);
    } catch {
      // Observability must not interrupt checkout or change a webhook acknowledgement.
    }
    return response;
  };
}

export function paymentFailureOutcome(error: unknown, phase: 'input' | 'dependency'): PaymentOutcome {
  if (!(error instanceof PaymentFault)) return 'unexpected_failure';
  switch (error.code) {
    case 'payment_pending': return 'dependency_failure';
    case 'payment_mismatch': return 'integrity_failure';
    case 'payment_disabled': return 'checkout_paused';
    case 'unauthorized':
    case 'forbidden':
    case 'reservation_expired': return 'expected_denial';
    case 'invalid_request': return phase === 'dependency' ? 'dependency_failure' : 'expected_denial';
    default: return 'unexpected_failure';
  }
}

export function stagingPaymentMeasurementSink(databaseUrl: string | undefined): PaymentMeasurementSink | undefined {
  if (databaseUrl?.trim().replace(/\/+$/, '') !== zooGetStagingOrigin) return undefined;
  return (measurement) => console.log(JSON.stringify(measurement));
}
