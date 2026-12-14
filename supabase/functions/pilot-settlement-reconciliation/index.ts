import {
  pilotSettlementConfig, pilotSettlementHandler
} from '../_shared/pilot-settlement-reconciliation.ts';

Deno.serve(pilotSettlementHandler(pilotSettlementConfig((key) => Deno.env.get(key))));
