import { pilotCheckoutPaymentHandler, pilotPaymentConfig } from '../_shared/pilot-checkout-payment.ts';

const config = pilotPaymentConfig(key => Deno.env.get(key));
Deno.serve(pilotCheckoutPaymentHandler(config, fetch, measurement => console.log(JSON.stringify(measurement))));
