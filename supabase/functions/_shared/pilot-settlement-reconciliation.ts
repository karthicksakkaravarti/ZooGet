import {
  failure, fetchJson, json, parseJson, PaymentFault, readBody, signedInPilotStaffUser, uuid, zooGetStagingOrigin
} from './payment-http.ts';
import { pilotPaymentRpc, pilotRazorpayConfig, type PilotPaymentConfig } from './pilot-payment-config.ts';
import { providerRefundId } from './razorpay-refund.ts';
import { liveKeyId, providerOrderId, providerPaymentId } from './razorpay.ts';

const razorpayOrigin = 'https://api.razorpay.com/v1';
const pageSize = 100;
const maxRows = 500;
const maxBatches = 20;
const settlementId = /^setl_[A-Za-z0-9]{1,64}$/;
const bankReference = /^[A-Za-z0-9_-]{1,64}$/;
const currencyCode = /^[A-Z]{3}$/;
const entityId = /^[a-z]+_[A-Za-z0-9]{1,64}$/;
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};

type EntryKind = 'payment' | 'refund' | 'other';
type Entry = {
  id: string;
  kind: EntryKind;
  paymentId: string | null;
  orderId: string | null;
  currency: string;
  grossPaise: number;
  feePaise: number;
  taxPaise: number;
  netPaise: number;
  onHold: boolean;
  settled: boolean;
  settlementId: string | null;
  utr: string | null;
};
type Evidence = {
  kind: Exclude<EntryKind, 'other'>;
  providerId: string;
  paymentId: string;
  orderId: string;
  caseId: string;
  amountPaise: number;
  currency: string;
  verified: boolean;
};
type Batch = {
  id: string;
  utr: string | null;
  status: 'created' | 'processed' | 'failed';
  merchantAmountPaise: number;
  pilotNetPaise: number;
  unattributedNetPaise: number;
  mismatch: boolean;
};
type Outcome =
  | { status: 'matched'; reason: null }
  | { status: 'pending'; reason: 'on_hold' | 'awaiting_settlement' }
  | { status: 'needs_review'; reason: 'ledger_conflict' | 'missing_refund' | 'value_mismatch' | 'adjustment' | 'batch_mismatch' };

export function pilotSettlementConfig(env: (key: string) => string | undefined) {
  return env('ZOOGET_ENABLE_RAZORPAY_PILOT_SETTLEMENTS') === '1' ? pilotRazorpayConfig(env) : null;
}

function fields(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

function unavailable() {
  return new PaymentFault(503, 'settlement_unavailable');
}

function limit() {
  return new PaymentFault(422, 'settlement_limit');
}

function matches(value: unknown, pattern: RegExp): value is string {
  return typeof value === 'string' && value === value.trim() && pattern.test(value);
}

function isPaise(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0;
}

function addPaise(sum: number, amount: number) {
  const value = sum + amount;
  if (!Number.isSafeInteger(value)) throw unavailable();
  return value;
}

function readDay(input: Record<string, unknown>): string {
  const { day } = input;
  if (!matches(day, /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/) || day.startsWith('0000-') || Object.keys(input).length !== 1) {
    throw new PaymentFault(400, 'invalid_request');
  }
  const parsed = new Date(`${day}T00:00:00.000Z`);
  if (!Number.isFinite(parsed.valueOf()) || parsed.toISOString().slice(0, 10) !== day) {
    throw new PaymentFault(400, 'invalid_request');
  }
  return day;
}

function readEntry(value: unknown): Entry {
  const { entity_id: id, type, payment_id = null, order_id = null, currency, amount, fee, tax, credit, debit,
    on_hold, settled, settlement_id = null, settlement_utr = null } = fields(value);
  const kind = type === 'payment' || type === 'refund' ? type : 'other';
  const idFormat = kind === 'payment' ? providerPaymentId : kind === 'refund' ? providerRefundId : entityId;
  if (!matches(type, /^[a-z_]{1,40}$/) || !matches(id, idFormat) ||
      (payment_id !== null && !matches(payment_id, providerPaymentId)) ||
      (order_id !== null && !matches(order_id, providerOrderId)) || !matches(currency, currencyCode) ||
      !isPaise(amount) || !isPaise(fee) || !isPaise(tax) || !isPaise(credit) || !isPaise(debit) ||
      typeof on_hold !== 'boolean' || typeof settled !== 'boolean' ||
      (settlement_id !== null && !matches(settlement_id, settlementId)) ||
      (settlement_utr !== null && !matches(settlement_utr, bankReference))) {
    throw unavailable();
  }
  return {
    id, kind, paymentId: kind === 'payment' ? id : payment_id, orderId: order_id, currency,
    grossPaise: amount, feePaise: fee, taxPaise: tax, netPaise: credit - debit, onHold: on_hold,
    settled, settlementId: settlement_id, utr: settlement_utr
  };
}

function readEvidence(value: unknown, paymentIds: Set<string>, refundIds: Set<string>): Evidence {
  const { kind, provider_id, provider_payment_id, provider_order_id, case_id, amount_paise, currency, verified } = fields(value);
  if ((kind !== 'payment' && kind !== 'refund') || typeof provider_id !== 'string' ||
      (kind === 'payment' ? !paymentIds.has(provider_id) || provider_id !== provider_payment_id
        : !refundIds.has(provider_id)) ||
      !matches(provider_payment_id, providerPaymentId) || !matches(provider_order_id, providerOrderId) ||
      !matches(case_id, uuid) || !isPaise(amount_paise) || amount_paise < 1 ||
      !matches(currency, currencyCode) || typeof verified !== 'boolean' ||
      (verified && (currency !== 'INR' || amount_paise < 100))) throw unavailable();
  return {
    kind, providerId: provider_id, paymentId: provider_payment_id, orderId: provider_order_id, caseId: case_id,
    amountPaise: amount_paise, currency, verified
  };
}

function assertDatabaseReply(response: Response, data: unknown) {
  if (response.ok) return;
  const { code, message } = fields(data);
  if (code === '42501' || (code === 'P0001' && message === 'forbidden')) throw new PaymentFault(403, 'forbidden');
  throw unavailable();
}

async function readProviderEntries(day: string, fetcher: typeof fetch, options: RequestInit) {
  const [year, month, date] = day.split('-');
  const entries = new Map<string, Entry>();
  for (let skip = 0; ; skip += pageSize) {
    const params = new URLSearchParams({ year, month, day: date, count: String(pageSize), skip: String(skip) });
    const { response, data } = await fetchJson(fetcher, `${razorpayOrigin}/settlements/recon/combined?${params}`, options);
    const { entity, count, items } = fields(data);
    if (!response.ok || entity !== 'collection' || !Array.isArray(items) ||
        count !== items.length || items.length > pageSize) throw unavailable();
    if (skip + items.length > maxRows) throw limit();
    for (const input of items) {
      const entry = readEntry(input);
      if (entries.has(entry.id)) throw unavailable();
      entries.set(entry.id, entry);
    }
    if (items.length < pageSize) return [...entries.values()];
  }
}

async function readLocalEvidence(config: PilotPaymentConfig, fetcher: typeof fetch, actorId: string, entries: Entry[]) {
  const paymentIds = [...new Set(entries.flatMap(({ paymentId }) => paymentId ? [paymentId] : []))];
  const refundIds = entries.filter(({ kind }) => kind === 'refund').map(({ id }) => id);
  const result = new Map<string, Evidence>();
  const chunks = Math.max(Math.ceil(paymentIds.length / pageSize), Math.ceil(refundIds.length / pageSize));
  for (let index = 0; index < chunks; index += 1) {
    const start = index * pageSize;
    const payments = paymentIds.slice(start, start + pageSize);
    const refunds = refundIds.slice(start, start + pageSize);
    const { response, data } = await pilotPaymentRpc(config, fetcher, 'pilot_settlement_evidence_v1', {
      p_user_id: actorId, p_payment_ids: payments, p_refund_ids: refunds
    });
    assertDatabaseReply(response, data);
    if (!Array.isArray(data) || data.length > payments.length + refunds.length) throw unavailable();
    const expectedPayments = new Set(payments);
    const expectedRefunds = new Set(refunds);
    for (const row of data) {
      const evidence = readEvidence(row, expectedPayments, expectedRefunds);
      if (result.has(evidence.providerId)) throw unavailable();
      result.set(evidence.providerId, evidence);
    }
  }
  return result;
}

type Group = { id: string; pilotNetPaise: number; unattributedNetPaise: number; references: Set<string> };

async function readBatch(group: Group, fetcher: typeof fetch, options: RequestInit): Promise<Batch> {
  const { response, data } = await fetchJson(fetcher, `${razorpayOrigin}/settlements/${group.id}`, options);
  const { id, entity, currency, amount, status, utr = null } = fields(data);
  if (!response.ok || id !== group.id || entity !== 'settlement' || currency !== 'INR' || !isPaise(amount) ||
      (status !== 'created' && status !== 'processed' && status !== 'failed') ||
      (utr !== null && !matches(utr, bankReference))) throw unavailable();
  const reportNet = addPaise(group.pilotNetPaise, group.unattributedNetPaise);
  const mismatch = status === 'failed' || (status === 'processed' && (utr === null || amount !== reportNet)) ||
    [...group.references].some((reference) => reference !== utr);
  return {
    id, utr, status, merchantAmountPaise: amount, pilotNetPaise: group.pilotNetPaise,
    unattributedNetPaise: group.unattributedNetPaise, mismatch
  };
}

function matchOutcome(entry: Entry, evidence: Evidence, batch?: Batch): Outcome {
  if (entry.kind === 'other') return { status: 'needs_review', reason: 'adjustment' };
  if (entry.kind === 'refund' && evidence.kind === 'payment') return { status: 'needs_review', reason: 'missing_refund' };
  if (!evidence.verified) return { status: 'needs_review', reason: 'ledger_conflict' };
  if (entry.paymentId !== evidence.paymentId || entry.orderId !== evidence.orderId ||
      entry.grossPaise !== evidence.amountPaise || entry.currency !== evidence.currency ||
      (entry.kind === 'payment' ? entry.netPaise < 0 || entry.netPaise > entry.grossPaise : entry.netPaise > 0)) {
    return { status: 'needs_review', reason: 'value_mismatch' };
  }
  if (batch?.mismatch) return { status: 'needs_review', reason: 'batch_mismatch' };
  if (entry.onHold) return { status: 'pending', reason: 'on_hold' };
  if (!entry.settled) return { status: 'pending', reason: 'awaiting_settlement' };
  if (!batch) return { status: 'needs_review', reason: 'batch_mismatch' };
  return batch.status === 'processed' ? { status: 'matched', reason: null }
    : { status: 'pending', reason: 'awaiting_settlement' };
}

async function buildReport(day: string, entries: Entry[], evidence: Map<string, Evidence>,
  fetcher: typeof fetch, options: RequestInit) {
  const attributed = new Map<string, Evidence>();
  const groups = new Map<string, Group>();
  for (const entry of entries) {
    const match = (entry.kind === 'refund' ? evidence.get(entry.id) : undefined) ??
      (entry.paymentId ? evidence.get(entry.paymentId) : undefined);
    if (!match) continue;
    if (entry.currency !== 'INR') throw unavailable();
    attributed.set(entry.id, match);
    const id = entry.settlementId;
    if (id && !groups.has(id)) groups.set(id, { id, pilotNetPaise: 0, unattributedNetPaise: 0, references: new Set() });
  }
  if (groups.size > maxBatches) throw limit();

  let unattributedRowCount = 0;
  let unattributedNetPaise = 0;
  for (const entry of entries) {
    const group = entry.settlementId ? groups.get(entry.settlementId) : undefined;
    if (!group) continue;
    if (entry.currency !== 'INR') throw unavailable();
    if (entry.utr) group.references.add(entry.utr);
    if (attributed.has(entry.id)) {
      group.pilotNetPaise = addPaise(group.pilotNetPaise, entry.netPaise);
    } else {
      group.unattributedNetPaise = addPaise(group.unattributedNetPaise, entry.netPaise);
      unattributedRowCount += 1;
    }
  }

  const batches = new Map<string, Batch>();
  const selectedGroups = [...groups.values()];
  for (let start = 0; start < selectedGroups.length; start += 5) {
    const completed = await Promise.all(selectedGroups.slice(start, start + 5).map((group) => readBatch(group, fetcher, options)));
    for (const batch of completed) {
      batches.set(batch.id, batch);
      unattributedNetPaise = addPaise(unattributedNetPaise, batch.unattributedNetPaise);
    }
  }

  const rows = entries.flatMap((entry) => {
    const match = attributed.get(entry.id);
    if (!match) return [];
    const { kind, grossPaise, feePaise, taxPaise, netPaise, settlementId } = entry;
    const batch = settlementId ? batches.get(settlementId) : undefined;
    return [{
      kind, caseId: match.caseId, ...matchOutcome(entry, match, batch),
      grossPaise, feePaise, taxPaise, netPaise, settlementId
    }];
  });
  return { day, currency: 'INR', rowCount: rows.length + unattributedRowCount,
    unattributedRowCount, unattributedNetPaise, rows, batches: [...batches.values()] };
}

export function pilotSettlementHandler(config: PilotPaymentConfig | null, fetcher: typeof fetch = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, cors);
    if (!config || config.databaseUrl === zooGetStagingOrigin || !liveKeyId.test(config.razorpay.keyId)) {
      return json({ code: 'settlement_disabled' }, 503, cors);
    }
    const credentials = config;

    try {
      const day = readDay(parseJson(await readBody(request, 1_024)));
      const actorId = await signedInPilotStaffUser(fetcher, config.databaseUrl, config.anonKey, request);
      async function requireAccess() {
        const { response, data } = await pilotPaymentRpc(credentials, fetcher, 'pilot_settlement_access_v1', { p_user_id: actorId });
        assertDatabaseReply(response, data);
        if (data === false) throw new PaymentFault(403, 'forbidden');
        if (data !== true) throw unavailable();
      }

      await requireAccess();
      const { keyId, keySecret } = config.razorpay;
      const options: RequestInit = {
        method: 'GET', headers: { Authorization: `Basic ${btoa(`${keyId}:${keySecret}`)}` }, redirect: 'error'
      };
      const entries = await readProviderEntries(day, fetcher, options);
      const evidence = await readLocalEvidence(config, fetcher, actorId, entries);
      const report = await buildReport(day, entries, evidence, fetcher, options);
      await requireAccess();
      return json(report, 200, cors);
    } catch (error) {
      return failure(error instanceof PaymentFault && error.code !== 'payment_pending' ? error : unavailable(), cors);
    }
  };
}
