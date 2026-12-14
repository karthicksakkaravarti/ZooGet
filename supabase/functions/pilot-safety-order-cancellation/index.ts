import { pilotSafetyOrderCancellationConfig, pilotSafetyOrderCancellationHandler } from '../_shared/pilot-safety-order-cancellation.ts';

const config = pilotSafetyOrderCancellationConfig((key) => Deno.env.get(key));
Deno.serve(pilotSafetyOrderCancellationHandler(config));
