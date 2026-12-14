import { fetchJson, PaymentFault, record } from './payment-http.ts';
import { liveKeyId, providerOrderId, providerPaymentId, testKeyId, type RazorpayConfig } from './razorpay.ts';

export const providerRefundId = /^rfnd_[A-Za-z0-9]{1,64}$/;
export const refundReceipt = /^[A-Za-z0-9_-]{10,40}$/;
export type ProviderRefundStatus = 'pending' | 'processed' | 'failed';

export function isProviderRefundStatus(value: unknown): value is ProviderRefundStatus {
  return value === 'pending' || value === 'processed' || value === 'failed';
}

type RefundAttempt = {
  paymentId: string;
  refundId: string | null;
  receipt: string;
  amountPaise: number;
};

function pending() {
  return new PaymentFault(503, 'refund_pending');
}

function verifyRefund(value: unknown, attempt: RefundAttempt) {
  const { id, entity, amount, currency, payment_id, receipt, status } = record(value);
  if (typeof id !== 'string' || id !== id.trim() || !providerRefundId.test(id) ||
      (attempt.refundId !== null && id !== attempt.refundId) || entity !== 'refund' ||
      amount !== attempt.amountPaise || currency !== 'INR' || payment_id !== attempt.paymentId ||
      receipt !== attempt.receipt || !isProviderRefundStatus(status)) {
    throw pending();
  }
  return { id, status };
}

export async function reconcileTestRefund(
  config: RazorpayConfig, fetcher: typeof fetch, attempt: RefundAttempt, kind: 'full' | 'partial' = 'full'
) {
  if (!testKeyId.test(config.keyId) || !providerPaymentId.test(attempt.paymentId) ||
      (attempt.refundId !== null && !providerRefundId.test(attempt.refundId)) ||
      !refundReceipt.test(attempt.receipt) ||
      !Number.isSafeInteger(attempt.amountPaise) || attempt.amountPaise < 100) {
    throw pending();
  }

  const paymentUrl = `https://api.razorpay.com/v1/payments/${attempt.paymentId}`;
  const Authorization = `Basic ${btoa(`${config.keyId}:${config.keySecret}`)}`;

  async function refundPage(skip = 0) {
    const query = new URLSearchParams({ count: '100' });
    if (skip > 0) query.set('skip', String(skip));
    const { response, data } = await fetchJson(fetcher, `${paymentUrl}/refunds?${query}`, {
      headers: { Authorization }, redirect: 'error'
    });
    if (!response.ok) throw pending();
    const { items } = record(data);
    if (!Array.isArray(items) || items.length > 100) throw pending();
    return items;
  }

  async function fullRefundHistory() {
    const items = await refundPage();
    const matches = items.filter((item) => record(item).receipt === attempt.receipt);
    if (matches.length === 1) return { existing: verifyRefund(matches[0], attempt), previousAmount: 0 };
    // An unrelated refund can already have consumed this payment's refundable amount.
    if (items.length > 0) throw pending();
    return { existing: null, previousAmount: 0 };
  }

  async function partialRefundHistory() {
    const seen = new Set<string>();
    let existing: ReturnType<typeof verifyRefund> | null = null;
    let previousAmount = 0;
    for (let skip = 0; ; skip += 100) {
      const items = await refundPage(skip);
      for (const item of items) {
        const { id, entity, payment_id, amount, currency, status, receipt } = record(item);
        if (typeof id !== 'string' || !providerRefundId.test(id) || seen.has(id) ||
            entity !== 'refund' || payment_id !== attempt.paymentId || currency !== 'INR' ||
            typeof amount !== 'number' || !Number.isSafeInteger(amount) || amount < 100 ||
            !isProviderRefundStatus(status)) {
          throw pending();
        }
        seen.add(id);
        if (receipt === attempt.receipt) {
          if (existing) throw pending();
          existing = verifyRefund(item, attempt);
        } else if (status !== 'failed') {
          previousAmount += amount;
          if (!Number.isSafeInteger(previousAmount)) throw pending();
        }
      }
      if (items.length < 100) return { existing, previousAmount };
    }
  }

  async function assertPartialBalance(previousAmount: number) {
    const { response, data } = await fetchJson(fetcher, paymentUrl, {
      headers: { Authorization }, redirect: 'error'
    });
    if (!response.ok) throw pending();
    const { id, entity, amount, amount_refunded, status, currency, captured } = record(data);
    if (id !== attempt.paymentId || entity !== 'payment' || status !== 'captured' ||
        currency !== 'INR' || captured !== true ||
        typeof amount !== 'number' || !Number.isSafeInteger(amount) || amount <= attempt.amountPaise ||
        typeof amount_refunded !== 'number' || !Number.isSafeInteger(amount_refunded) || amount_refunded < 0 ||
        Math.max(amount_refunded, previousAmount) > amount - attempt.amountPaise) {
      throw pending();
    }
  }

  if (attempt.refundId !== null) {
    const { response, data } = await fetchJson(fetcher, `${paymentUrl}/refunds/${attempt.refundId}`, {
      headers: { Authorization }, redirect: 'error'
    });
    if (!response.ok) throw pending();
    return verifyRefund(data, attempt);
  }

  const findExisting = kind === 'partial' ? partialRefundHistory : fullRefundHistory;
  const history = await findExisting();
  if (history.existing) return history.existing;
  if (kind === 'partial') await assertPartialBalance(history.previousAmount);

  let created: unknown;
  try {
    const { response, data } = await fetchJson(fetcher, `${paymentUrl}/refund`, {
      method: 'POST',
      headers: { Authorization, 'Content-Type': 'application/json', 'X-Refund-Idempotency': attempt.receipt },
      body: JSON.stringify({ amount: attempt.amountPaise, speed: 'normal', receipt: attempt.receipt }),
      redirect: 'error'
    });
    if (!response.ok) throw pending();
    created = data;
  } catch {
    // The provider can create the refund even if the response is lost or a retry conflicts.
    const recovered = await findExisting();
    if (recovered.existing) return recovered.existing;
    throw pending();
  }
  return verifyRefund(created, attempt);
}

export type PilotPriorRefund = {
  id: string;
  receipt: string;
  amountPaise: number;
  status: Exclude<ProviderRefundStatus, 'pending'>;
};

type PilotRefundAttempt = RefundAttempt & {
  orderId: string;
  idempotencyKey: string;
  partial?: { capturedAmountPaise: number; priorRefunds: readonly PilotPriorRefund[] };
};

function needsReview() {
  return new PaymentFault(409, 'refund_needs_review');
}

export async function reconcilePilotCaptureRefund(
  config: Pick<RazorpayConfig, 'keyId' | 'keySecret'>,
  fetcher: typeof fetch,
  attempt: PilotRefundAttempt,
  authorizeSubmission?: () => Promise<boolean>
) {
  const capturedAmount = attempt.partial?.capturedAmountPaise ?? attempt.amountPaise;
  if (!liveKeyId.test(config.keyId) || !providerPaymentId.test(attempt.paymentId) ||
      !providerOrderId.test(attempt.orderId) || !refundReceipt.test(attempt.receipt) ||
      attempt.idempotencyKey !== attempt.receipt || (attempt.refundId !== null && !providerRefundId.test(attempt.refundId)) ||
      !Number.isSafeInteger(attempt.amountPaise) || attempt.amountPaise < 100 ||
      !Number.isSafeInteger(capturedAmount) || capturedAmount < attempt.amountPaise) {
    throw pending();
  }

  const prior = new Map(attempt.partial?.priorRefunds.map(refund => [refund.id, refund]));
  const priorAmount = [...prior.values()].reduce((sum, refund) => sum + (refund.status === 'processed' ? refund.amountPaise : 0), 0);
  if (attempt.partial && (prior.size !== attempt.partial.priorRefunds.length || !Number.isSafeInteger(priorAmount) ||
      priorAmount > capturedAmount - attempt.amountPaise)) throw needsReview();

  const paymentUrl = `https://api.razorpay.com/v1/payments/${attempt.paymentId}`;
  const Authorization = `Basic ${btoa(`${config.keyId}:${config.keySecret}`)}`;

  async function get(path = '') {
    const { response, data } = await fetchJson(fetcher, `${paymentUrl}${path}`, {
      headers: { Authorization }, redirect: 'error'
    });
    if (!response.ok || !data || typeof data !== 'object' || Array.isArray(data)) throw pending();
    return data as Record<string, unknown>;
  }

  function verifiedRefund(data: unknown, expected: RefundAttempt = attempt) {
    try {
      const refund = verifyRefund(data, expected);
      if (expected === attempt && prior.has(refund.id)) throw needsReview();
      return refund;
    } catch {
      throw needsReview();
    }
  }

  async function findPartialRefund() {
    const seen = new Set<string>();
    let existing: ReturnType<typeof verifyRefund> | null = null;
    for (let skip = 0; ; skip += 100) {
      const { items } = await get(skip === 0 ? '/refunds?count=100' : `/refunds?count=100&skip=${skip}`);
      if (!Array.isArray(items) || items.length > 100) throw pending();
      for (const item of items) {
        if (!item || typeof item !== 'object' || Array.isArray(item)) throw needsReview();
        const { id, receipt } = item as Record<string, unknown>;
        if (receipt === attempt.receipt) {
          if (existing) throw needsReview();
          existing = verifiedRefund(item);
        } else {
          const previous = typeof id === 'string' ? prior.get(id) : undefined;
          if (!previous || seen.has(previous.id)) throw needsReview();
          const confirmed = verifiedRefund(item, {
            refundId: previous.id, receipt: previous.receipt, amountPaise: previous.amountPaise, paymentId: attempt.paymentId
          });
          if (confirmed.status !== previous.status) throw needsReview();
          seen.add(previous.id);
        }
      }
      if (items.length < 100) {
        // A recent refund can be missing from the provider list while its balance is updating.
        if (seen.size !== prior.size) throw pending();
        return existing;
      }
    }
  }

  async function findExisting() {
    if (attempt.partial) return findPartialRefund();
    const { items } = await get('/refunds?count=100');
    if (!Array.isArray(items) || items.length > 100) throw pending();
    if (items.length === 0) return null;
    // Any other refund could account for some or all of the captured money.
    if (items.length !== 1) throw needsReview();
    return verifiedRefund(items[0]);
  }

  const payment = await get();
  const { id, entity, order_id, amount, amount_refunded, currency, captured, status } = payment;
  if (id !== attempt.paymentId || entity !== 'payment' || order_id !== attempt.orderId || amount !== capturedAmount ||
      currency !== 'INR' || captured !== true || (status !== 'captured' && status !== 'refunded') ||
      typeof amount_refunded !== 'number' || !Number.isSafeInteger(amount_refunded) ||
      amount_refunded < 0 || amount_refunded > capturedAmount) {
    throw needsReview();
  }

  if (attempt.refundId) return verifiedRefund(await get(`/refunds/${attempt.refundId}`));
  const existing = await findExisting();
  if (existing || !authorizeSubmission) return existing;
  // A balance change can precede visibility of the corresponding refund in the provider list.
  if (status !== 'captured' || amount_refunded !== priorAmount) throw pending();
  if (!await authorizeSubmission()) return null;

  let created: unknown;
  try {
    const { response, data } = await fetchJson(fetcher, `${paymentUrl}/refund`, {
      method: 'POST',
      headers: { Authorization, 'Content-Type': 'application/json', 'X-Refund-Idempotency': attempt.idempotencyKey },
      body: JSON.stringify({ amount: attempt.amountPaise, speed: 'normal', receipt: attempt.receipt }),
      redirect: 'error'
    });
    if (!response.ok || !data) throw pending();
    created = data;
  } catch {
    const recovered = await findExisting();
    if (recovered) return recovered;
    throw pending();
  }
  return verifiedRefund(created);
}
