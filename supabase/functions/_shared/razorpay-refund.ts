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
  config: RazorpayConfig, fetcher: typeof fetch, attempt: RefundAttempt
) {
  if (!testKeyId.test(config.keyId) || !providerPaymentId.test(attempt.paymentId) ||
      (attempt.refundId !== null && !providerRefundId.test(attempt.refundId)) ||
      !refundReceipt.test(attempt.receipt) ||
      !Number.isSafeInteger(attempt.amountPaise) || attempt.amountPaise < 100) {
    throw pending();
  }

  const paymentUrl = `https://api.razorpay.com/v1/payments/${attempt.paymentId}`;
  const Authorization = `Basic ${btoa(`${config.keyId}:${config.keySecret}`)}`;

  async function findExisting() {
    const { response, data } = await fetchJson(fetcher, `${paymentUrl}/refunds?count=100`, {
      headers: { Authorization }, redirect: 'error'
    });
    if (!response.ok) throw pending();
    const { items } = record(data);
    if (!Array.isArray(items)) throw pending();
    const matches = items.filter((item) => record(item).receipt === attempt.receipt);
    if (matches.length === 1) return verifyRefund(matches[0], attempt);
    // An unrelated refund can already have consumed this payment's refundable amount.
    if (items.length > 0) throw pending();
    return null;
  }

  if (attempt.refundId !== null) {
    const { response, data } = await fetchJson(fetcher, `${paymentUrl}/refunds/${attempt.refundId}`, {
      headers: { Authorization }, redirect: 'error'
    });
    if (!response.ok) throw pending();
    return verifyRefund(data, attempt);
  }

  const existing = await findExisting();
  if (existing) return existing;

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
    if (recovered) return recovered;
    throw pending();
  }
  return verifyRefund(created, attempt);
}
