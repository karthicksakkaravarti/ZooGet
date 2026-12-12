import { captureRefundConfig, captureRefundHandler } from '../_shared/capture-refund.ts';

Deno.serve(captureRefundHandler(captureRefundConfig((key) => Deno.env.get(key))));
