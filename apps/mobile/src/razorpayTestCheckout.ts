import type { CheckoutPayment, CheckoutReservation, Language } from '@zooget/core';

import { isStagingSupabaseProject } from './customerAuth';
import { nativeRazorpayCheckoutAvailable, openNativeRazorpayCheckout } from './razorpayNativeCheckout';

type PaymentHold = Pick<CheckoutReservation, 'id' | 'expiresAt' | 'subtotalPaise'>;

function testCheckoutEnabled() {
  return process.env.EXPO_PUBLIC_ENABLE_STAGING_RAZORPAY_CHECKOUT === '1' &&
    isStagingSupabaseProject(process.env.EXPO_PUBLIC_SUPABASE_URL?.trim() ?? '') &&
    /^sb_publishable_[A-Za-z0-9_-]+$/.test(process.env.EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim() ?? '');
}

export function razorpayTestCheckoutAvailable() {
  return testCheckoutEnabled() && nativeRazorpayCheckoutAvailable();
}

export async function openRazorpayTestCheckout(reservation: PaymentHold, payment: CheckoutPayment, language: Language = 'en') {
  const { gateway } = payment;
  if (!testCheckoutEnabled() || !gateway || !/^rzp_test_[A-Za-z0-9]+$/.test(gateway.keyId) ||
      payment.status !== 'pending' || payment.orderId !== null || payment.reservationId !== reservation.id ||
      payment.amountPaise !== reservation.subtotalPaise || payment.currency !== 'INR') {
    throw new Error('Razorpay Test Mode checkout is unavailable');
  }
  return openNativeRazorpayCheckout({
    reservationId: reservation.id, expiresAt: reservation.expiresAt, amountPaise: payment.amountPaise,
    gateway, language, description: 'ZooGet Test Mode',
  });
}
