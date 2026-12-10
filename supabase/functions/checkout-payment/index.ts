import { checkoutPaymentHandler, paymentConfig } from '../_shared/checkout-payment.ts';

Deno.serve(checkoutPaymentHandler(paymentConfig((key) => Deno.env.get(key))));
