import { pilotCaptureRefundConfig, pilotCaptureRefundHandler } from '../_shared/pilot-capture-refund.ts';

const config = pilotCaptureRefundConfig((key) => Deno.env.get(key));
Deno.serve(pilotCaptureRefundHandler(config));
