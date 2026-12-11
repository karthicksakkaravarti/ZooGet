import { stagingCheckoutConfig, stagingCheckoutHandler } from '../_shared/staging-test-checkout.ts';

Deno.serve(stagingCheckoutHandler(stagingCheckoutConfig((key) => Deno.env.get(key))));
