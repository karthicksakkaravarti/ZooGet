import { paymentConfig, razorpayWebhookHandler } from '../_shared/checkout-payment.ts';
import { stagingPaymentMeasurementSink } from '../_shared/payment-measurement.ts';

const env = (key: string) => Deno.env.get(key);
Deno.serve(razorpayWebhookHandler(paymentConfig(env), fetch, stagingPaymentMeasurementSink(env('SUPABASE_URL'))));
