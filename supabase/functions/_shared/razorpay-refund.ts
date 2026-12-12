import { fetchJson, PaymentFault, record } from './payment-http.ts';
import { providerPaymentId, testKeyId, type RazorpayConfig } from './razorpay.ts';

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
  if (typeof id !== 'string' || !providerRefundId.test(id) ||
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
