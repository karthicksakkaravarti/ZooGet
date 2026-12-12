import { itemRefundConfig, itemRefundHandler } from '../_shared/item-refund.ts';

Deno.serve(itemRefundHandler(itemRefundConfig((key) => Deno.env.get(key))));
