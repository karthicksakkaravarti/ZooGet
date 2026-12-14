import { pilotItemRefundConfig, pilotItemRefundHandler } from '../_shared/pilot-item-refund.ts';

const config = pilotItemRefundConfig((key) => Deno.env.get(key));
Deno.serve(pilotItemRefundHandler(config));
