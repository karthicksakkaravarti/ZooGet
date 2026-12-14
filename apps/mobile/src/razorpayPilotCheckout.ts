import { isPilotCheckoutQuoteEnabled, type Language, type PilotCheckoutPayment } from '@zooget/core';

import { verifyPilotPayment, type PendingPilotPayment } from './pilotPaymentJournal';
import { nativeRazorpayCheckoutAvailable, openNativeRazorpayCheckout } from './razorpayNativeCheckout';

function pilotCheckoutEnabled() {
  return process.env.EXPO_PUBLIC_ENABLE_RAZORPAY_PILOT_CHECKOUT === '1' &&
    isPilotCheckoutQuoteEnabled(process.env.EXPO_PUBLIC_SUPABASE_URL, process.env.EXPO_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL);
}

export function razorpayPilotCheckoutAvailable() {
  return pilotCheckoutEnabled() && nativeRazorpayCheckoutAvailable();
}

export async function openRazorpayPilotCheckout(attempt: PendingPilotPayment, payment: PilotCheckoutPayment, language: Language) {
  const { gateway } = verifyPilotPayment(attempt, payment);
  if (!pilotCheckoutEnabled() || !gateway || gateway.orderId !== attempt.providerOrderId ||
      payment.status !== 'pending' || payment.orderId !== null) {
    throw new Error('Razorpay pilot checkout is unavailable');
  }
  return openNativeRazorpayCheckout({
    reservationId: attempt.id, expiresAt: attempt.expiresAt, amountPaise: attempt.payablePaise,
    gateway, language, description: 'ZooGet order',
  });
}
