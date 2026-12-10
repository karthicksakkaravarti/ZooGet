import { paymentConfig, razorpayWebhookHandler } from '../_shared/checkout-payment.ts';

Deno.serve(razorpayWebhookHandler(paymentConfig((key) => Deno.env.get(key))));
