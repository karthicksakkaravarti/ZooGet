import { cancellationConfig, orderCancellationHandler } from '../_shared/order-cancellation.ts';

Deno.serve(orderCancellationHandler(cancellationConfig((key) => Deno.env.get(key))));
