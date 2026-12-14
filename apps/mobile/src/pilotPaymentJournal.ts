import {
  isPilotCheckoutQuoteEnabled, quoteMatchesActiveReservation,
  type CheckoutPaymentConfirmation, type CheckoutQuote, type CheckoutReservation, type PilotCheckoutPayment,
  type PilotCheckoutPaymentScope, type createStorefrontClient,
} from '@zooget/core';

export type PendingPilotPayment = Pick<CheckoutReservation, 'id' | 'expiresAt' | 'subtotalPaise'> & {
  owner: string;
  projectUrl: string;
  quoteId: string;
  payablePaise: number;
  quantities: Record<string, number>;
  providerOrderId: string | null;
};

export type PilotPaymentJournal = {
  current: PendingPilotPayment | null;
  earlier: PendingPilotPayment[];
};

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const razorpayOrder = /^order_[A-Za-z0-9]{1,64}$/;
const liveKey = /^rzp_live_[A-Za-z0-9]+$/;

function isUuid(value: unknown): value is string {
  return typeof value === 'string' && value.length === 36 && uuid.test(value);
}

function isProviderOrder(value: unknown): value is string {
  return typeof value === 'string' && value === value.trim() && razorpayOrder.test(value);
}

export function pilotPaymentJournalKey(projectUrl: string, owner: string) {
  if (!isUuid(owner) || !isPilotCheckoutQuoteEnabled(projectUrl, projectUrl)) throw new Error('Invalid pilot payment scope');
  return `zooget.pilot.razorpay.v1.${new URL(projectUrl).hostname}.${owner}`;
}

export function createPendingPilotPayment(
  projectUrl: string, owner: string, hold: CheckoutReservation, quote: CheckoutQuote,
): PendingPilotPayment {
  if (!isUuid(owner) || !isPilotCheckoutQuoteEnabled(projectUrl, projectUrl) || !isUuid(quote.quoteId) ||
      quote.currency !== 'INR' || quote.acceptedAt === null || !quoteMatchesActiveReservation(quote, hold) ||
      !Number.isSafeInteger(quote.payablePaise) || quote.payablePaise < 100) {
    throw new Error('Payment requires an active accepted quote');
  }
  return {
    projectUrl, owner, id: hold.id, quoteId: quote.quoteId, expiresAt: hold.expiresAt, subtotalPaise: hold.subtotalPaise,
    payablePaise: quote.payablePaise,
    quantities: Object.fromEntries(hold.items.map(({ productId, quantity }) => [productId, quantity])),
    providerOrderId: null,
  };
}

function readPendingPilotPayment(value: unknown, projectUrl: string, owner: string): PendingPilotPayment {
  if (!value || typeof value !== 'object' || Array.isArray(value) || Object.keys(value).length !== 9) {
    throw new Error('Invalid pilot payment record');
  }
  const record = value as Record<string, unknown>;
  const { id, quoteId, expiresAt, subtotalPaise, payablePaise, quantities, providerOrderId } = record;
  if (record.projectUrl !== projectUrl || record.owner !== owner || !isUuid(owner) || !isUuid(id) || !isUuid(quoteId) ||
      typeof expiresAt !== 'string' || !Number.isFinite(Date.parse(expiresAt)) ||
      typeof subtotalPaise !== 'number' || !Number.isSafeInteger(subtotalPaise) || subtotalPaise < 1 ||
      typeof payablePaise !== 'number' || !Number.isSafeInteger(payablePaise) || payablePaise < Math.max(100, subtotalPaise) ||
      !quantities || typeof quantities !== 'object' || Array.isArray(quantities) ||
      (providerOrderId !== null && !isProviderOrder(providerOrderId))) {
    throw new Error('Invalid pilot payment record');
  }
  const lines = Object.entries(quantities);
  if (lines.length === 0 || lines.length > 50 || lines.some(([productId, quantity]) =>
    !isUuid(productId) || !Number.isInteger(quantity) || quantity < 1 || quantity > 99,
  )) throw new Error('Invalid pilot payment items');
  return { projectUrl, owner, id, quoteId, expiresAt, subtotalPaise, payablePaise, quantities: Object.fromEntries(lines), providerOrderId };
}

export function readPilotPaymentJournal(raw: string | null, projectUrl: string, owner: string): PilotPaymentJournal {
  if (raw === null) return { current: null, earlier: [] };
  const value: unknown = JSON.parse(raw);
  if (!value || typeof value !== 'object' || !('current' in value)) {
    return { current: readPendingPilotPayment(value, projectUrl, owner), earlier: [] };
  }
  if (Object.keys(value).length !== 2 || !('earlier' in value) || !Array.isArray(value.earlier)) {
    throw new Error('Invalid pilot payment journal');
  }
  const current = value.current === null ? null : readPendingPilotPayment(value.current, projectUrl, owner);
  const earlier = value.earlier.map((entry) => readPendingPilotPayment(entry, projectUrl, owner));
  const reservationIds = [...(current ? [current.id] : []), ...earlier.map(({ id }) => id)];
  if (new Set(reservationIds).size !== reservationIds.length) throw new Error('Duplicate pilot payment journal entry');
  return { current, earlier };
}

export function archiveExpiredPilotPayment(journal: PilotPaymentJournal, now = Date.now()): PilotPaymentJournal | null {
  if (!journal.current || Date.parse(journal.current.expiresAt) > now) return null;
  return { current: null, earlier: [journal.current, ...journal.earlier] };
}

export function removePilotPayment(journal: PilotPaymentJournal, reservationId: string): PilotPaymentJournal {
  if (journal.current?.id === reservationId) return { ...journal, current: null };
  return { ...journal, earlier: journal.earlier.filter(({ id }) => id !== reservationId) };
}

export function pilotPaymentScope({ id, quoteId, payablePaise }: PendingPilotPayment): PilotCheckoutPaymentScope {
  return { reservationId: id, quoteId, payablePaise };
}

export function verifyPilotPayment(attempt: PendingPilotPayment, payment: PilotCheckoutPayment) {
  const { status, gateway, orderId } = payment;
  if (payment.mode !== 'live' || payment.reservationId !== attempt.id || payment.quoteId !== attempt.quoteId ||
      payment.amountPaise !== attempt.payablePaise || payment.currency !== 'INR' ||
      (status !== 'pending' && status !== 'confirmed' && status !== 'refund_required') ||
      (status === 'confirmed' ? !isUuid(orderId) : orderId !== null) ||
      (gateway && (status !== 'pending' || !isProviderOrder(gateway.orderId) ||
        (attempt.providerOrderId !== null && gateway.orderId !== attempt.providerOrderId) ||
        gateway.keyId !== gateway.keyId.trim() || !liveKey.test(gateway.keyId)))) {
    throw new Error('Payment differs from the saved pilot checkout');
  }
  return payment;
}

export function mayClearUnboundPilotPayment(attempt: PendingPilotPayment, reportedNoAttempt: boolean, now = Date.now()) {
  return attempt.providerOrderId === null && reportedNoAttempt && Date.parse(attempt.expiresAt) <= now;
}

type PilotPaymentAdapter = {
  storefront: Pick<ReturnType<typeof createStorefrontClient>,
    'startPilotCheckoutPayment' | 'getPilotCheckoutPayment' | 'confirmPilotCheckoutPayment'>;
  accessToken: () => string | null;
  saveBinding: (attempt: PendingPilotPayment) => Promise<boolean>;
  present: (attempt: PendingPilotPayment, payment: PilotCheckoutPayment) => Promise<CheckoutPaymentConfirmation>;
};

export async function runSavedPilotPayment(
  action: 'start' | 'status', attempt: PendingPilotPayment, adapter: PilotPaymentAdapter,
) {
  const token = adapter.accessToken();
  if (!token || (action === 'start' && Date.parse(attempt.expiresAt) <= Date.now())) return null;
  const scope = pilotPaymentScope(attempt);
  if (action === 'status') return verifyPilotPayment(attempt, await adapter.storefront.getPilotCheckoutPayment(scope, token));

  const started = verifyPilotPayment(attempt, await adapter.storefront.startPilotCheckoutPayment(scope, token));
  if (!adapter.accessToken()) return null;
  if (started.status !== 'pending' || !started.gateway || Date.parse(attempt.expiresAt) <= Date.now()) return started;

  const bound = { ...attempt, providerOrderId: started.gateway.orderId };
  if (!await adapter.saveBinding(bound) || !adapter.accessToken() || Date.parse(attempt.expiresAt) <= Date.now()) return null;
  const confirmation = await adapter.present(bound, started);
  const confirmationToken = adapter.accessToken();
  if (!confirmationToken) return null;
  if (confirmation.reservationId !== bound.id || confirmation.providerOrderId !== bound.providerOrderId) {
    throw new Error('Razorpay callback differs from the saved pilot checkout');
  }
  return verifyPilotPayment(bound, await adapter.storefront.confirmPilotCheckoutPayment(scope, confirmation, confirmationToken));
}
