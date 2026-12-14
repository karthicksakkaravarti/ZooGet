import { Webhook } from 'npm:standardwebhooks@1.0.0';
import { authSmsConfig, sendSmsHandler } from '../_shared/auth-sms.ts';

Deno.serve(sendSmsHandler(
  authSmsConfig((key) => Deno.env.get(key)),
  (secret, payload, headers) => new Webhook(secret).verify(payload, headers),
  fetch,
  (outcome) => console.info(JSON.stringify({ event: 'auth_sms_delivery', outcome })),
));
