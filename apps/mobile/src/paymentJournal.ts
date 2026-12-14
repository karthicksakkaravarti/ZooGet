import type { CheckoutPayment, CheckoutReservation } from '@zooget/core';

export type PendingTestPayment = Pick<CheckoutReservation, 'id' | 'expiresAt' | 'subtotalPaise'> & {
  quantities: Record<string, number>;
  providerOrderId: string | null;
};

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const razorpayOrder = /^order_[A-Za-z0-9]{1,64}$/;

export function paymentJournalKey(owner: string) {
  if (!uuid.test(owner)) throw new Error('Invalid payment owner');
  return `zooget.staging.razorpay.${owner}`;
}

export function createPendingPayment(hold: CheckoutReservation): PendingTestPayment {
  return {
    id: hold.id,
    expiresAt: hold.expiresAt,
    subtotalPaise: hold.subtotalPaise,
    quantities: Object.fromEntries(hold.items.map(({ productId, quantity }) => [productId, quantity])),
    providerOrderId: null,
  };
}

export function readPendingPayment(raw: string | null): PendingTestPayment | null {
  if (raw === null) return null;
  const value: unknown = JSON.parse(raw);
  if (typeof value !== 'object' || value === null || Array.isArray(value)) throw new Error('Invalid payment record');
  const { id, expiresAt, subtotalPaise, quantities, providerOrderId } = value as Record<string, unknown>;
  if (typeof id !== 'string' || !uuid.test(id) ||
      typeof expiresAt !== 'string' || !Number.isFinite(Date.parse(expiresAt)) ||
      typeof subtotalPaise !== 'number' || !Number.isSafeInteger(subtotalPaise) || subtotalPaise < 100 ||
      typeof quantities !== 'object' || quantities === null || Array.isArray(quantities) ||
      (providerOrderId !== null && (typeof providerOrderId !== 'string' || !razorpayOrder.test(providerOrderId)))) {
    throw new Error('Invalid payment record');
  }
  const lines = Object.entries(quantities);
  if (lines.length === 0 || lines.length > 50 || lines.some(([id, quantity]) =>
    !uuid.test(id) || !Number.isInteger(quantity) || quantity < 1 || quantity > 99,
  )) throw new Error('Invalid payment items');
  return { id, expiresAt, subtotalPaise, quantities: Object.fromEntries(lines), providerOrderId };
}

export function verifyTestPayment(attempt: PendingTestPayment, payment: CheckoutPayment) {
  if (payment.reservationId !== attempt.id || payment.amountPaise !== attempt.subtotalPaise || payment.currency !== 'INR' ||
      (payment.status === 'confirmed' && (!payment.orderId || !uuid.test(payment.orderId))) ||
      (payment.gateway && attempt.providerOrderId && payment.gateway.orderId !== attempt.providerOrderId)) {
    throw new Error('Payment differs from the saved stock hold');
  }
  return payment;
}

export function removePurchasedItems(basket: Record<string, number>, purchased: PendingTestPayment['quantities']) {
  const remaining = { ...basket };
  for (const [id, quantity] of Object.entries(purchased)) {
    const count = (remaining[id] ?? 0) - quantity;
    if (count > 0) remaining[id] = count;
    else delete remaining[id];
  }
  return remaining;
}
