import { reconciliationConfig, reconciliationHandler } from '../_shared/payment-reconciliation.ts';

Deno.serve(reconciliationHandler(reconciliationConfig((key) => Deno.env.get(key))));
