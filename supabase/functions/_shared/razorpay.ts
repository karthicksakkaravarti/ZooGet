import { fetchJson, PaymentFault, record } from './payment-http.ts';

const baseUrl = 'https://api.razorpay.com/v1';
export const providerOrderId = /^order_[A-Za-z0-9]{1,64}$/;
export const providerPaymentId = /^pay_[A-Za-z0-9]{1,64}$/;
export const testKeyId = /^rzp_test_[A-Za-z0-9]+$/;
export const liveKeyId = /^rzp_live_[A-Za-z0-9]+$/;
const encoder = new TextEncoder();

export type RazorpayConfig = { keyId: string; keySecret: string; webhookSecret: string };
export type VerifiedPayment = { id: string; orderId: string; amountPaise: number; currency: 'INR'; captured: boolean };

export async function verifySignature(secret: string, bytes: Uint8Array<ArrayBuffer>, signature: string | null) {
  if (!signature || !/^[a-f\d]{64}$/i.test(signature)) return false;
  const supplied = Uint8Array.from(signature.match(/../g) ?? [], (pair) => parseInt(pair, 16));
  const key = await crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['verify']);
  return crypto.subtle.verify('HMAC', key, supplied, bytes);
}

export function verifyCheckoutSignature(secret: string, orderId: string, paymentId: string, signature: string) {
  return verifySignature(secret, encoder.encode(`${orderId}|${paymentId}`), signature);
}

export function parsePayment(value: unknown): VerifiedPayment {
  const payment = record(value);
  const { id, order_id, amount, status, currency, captured } = payment;
  if (typeof id !== 'string' || !providerPaymentId.test(id) || typeof order_id !== 'string' ||
      !providerOrderId.test(order_id) || typeof amount !== 'number' || !Number.isSafeInteger(amount) ||
      amount < 100 || currency !== 'INR' || typeof status !== 'string') {
    throw new PaymentFault(409, 'payment_mismatch');
  }
  return { id, orderId: order_id, amountPaise: amount, currency, captured: status === 'captured' && captured === true };
}

export function razorpay(config: Pick<RazorpayConfig, 'keyId' | 'keySecret'>, fetcher: typeof fetch) {
  const auth = `Basic ${btoa(`${config.keyId}:${config.keySecret}`)}`;

  async function api(path: string, body?: Record<string, unknown>) {
    const { response, data } = await fetchJson(fetcher, `${baseUrl}${path}`, {
      method: body ? 'POST' : 'GET',
      headers: { Authorization: auth, ...(body ? { 'Content-Type': 'application/json' } : {}) },
      body: body ? JSON.stringify(body) : undefined,
      redirect: 'error'
    });
    if (!response.ok) throw new PaymentFault(503, 'payment_pending');
    return data;
  }

  function assertOrder(order: unknown, receipt: string, amountPaise: number) {
    const { id, amount, currency, receipt: found } = record(order);
    if (typeof id !== 'string' || !providerOrderId.test(id) || found !== receipt || amount !== amountPaise || currency !== 'INR') {
      throw new PaymentFault(409, 'payment_mismatch');
    }
    return id;
  }

  async function findOrder(receipt: string, amountPaise: number) {
    const data = record(await api(`/orders?${new URLSearchParams({ receipt, count: '10' })}`));
    if (!Array.isArray(data.items)) throw new PaymentFault(503, 'payment_pending');
    const matches = data.items.filter((order) => record(order).receipt === receipt);
    if (matches.length > 1) throw new PaymentFault(409, 'payment_mismatch');
    return matches.length ? assertOrder(matches[0], receipt, amountPaise) : null;
  }

  return {
    async ensureOrder(receipt: string, amountPaise: number) {
      const existing = await findOrder(receipt, amountPaise);
      if (existing) return existing;
      let created: unknown;
      try {
        created = await api('/orders', { amount: amountPaise, currency: 'INR', receipt, partial_payment: false });
      } catch (error) {
        // A timeout or concurrent request can leave an order with this receipt at Razorpay.
        const recovered = await findOrder(receipt, amountPaise);
        if (recovered) return recovered;
        throw error;
      }
      return assertOrder(created, receipt, amountPaise);
    },

    async getPayment(id: string) {
      return parsePayment(await api(`/payments/${encodeURIComponent(id)}`));
    },

    async getOrder(id: string, receipt: string, amountPaise: number) {
      const order = record(await api(`/orders/${encodeURIComponent(id)}`));
      if (assertOrder(order, receipt, amountPaise) !== id) throw new PaymentFault(409, 'payment_mismatch');
      const { status, amount_paid: paid, amount_due: due } = order;
      if (status === 'paid' && paid === amountPaise && due === 0) return status;
      if ((status === 'created' || status === 'attempted') && paid === 0 && due === amountPaise) return status;
      throw new PaymentFault(409, 'payment_mismatch');
    },

    async listCapturedPayments(orderId: string) {
      const data = record(await api(`/orders/${encodeURIComponent(orderId)}/payments`));
      if (!Array.isArray(data.items)) throw new PaymentFault(503, 'payment_pending');
      return data.items.filter((item) => record(item).status === 'captured').map(parsePayment);
    }
  };
}
