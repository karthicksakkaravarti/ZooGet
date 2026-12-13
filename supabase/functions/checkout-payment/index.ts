import { checkoutPaymentHandler, paymentConfig } from '../_shared/checkout-payment.ts';
import { stagingPaymentMeasurementSink } from '../_shared/payment-measurement.ts';

const env = (key: string) => Deno.env.get(key);
Deno.serve(checkoutPaymentHandler(paymentConfig(env), fetch, stagingPaymentMeasurementSink(env('SUPABASE_URL'))));
