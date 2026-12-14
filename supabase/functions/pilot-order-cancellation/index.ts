import { pilotOrderCancellationConfig, pilotOrderCancellationHandler } from '../_shared/pilot-order-cancellation.ts';

const config = pilotOrderCancellationConfig((key) => Deno.env.get(key));
Deno.serve(pilotOrderCancellationHandler(config));
