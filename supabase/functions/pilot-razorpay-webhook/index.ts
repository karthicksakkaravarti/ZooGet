import { pilotRazorpayWebhookConfig, pilotRazorpayWebhookHandler } from '../_shared/pilot-razorpay-webhook.ts';

const config = pilotRazorpayWebhookConfig((key) => Deno.env.get(key));
Deno.serve(pilotRazorpayWebhookHandler(config, fetch, (measurement) => console.log(JSON.stringify(measurement))));
