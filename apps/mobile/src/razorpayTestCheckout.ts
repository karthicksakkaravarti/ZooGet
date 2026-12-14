import { DeviceEventEmitter, NativeEventEmitter, Platform, TurboModuleRegistry, type TurboModule } from 'react-native';
import type { CheckoutPayment, CheckoutPaymentConfirmation, CheckoutReservation } from '@zooget/core';

import { isStagingSupabaseProject } from './customerAuth';

interface CheckoutModule extends TurboModule {
  open(options: object): void;
}

interface CheckoutEventModule extends TurboModule {
  addListener(eventName: string): void;
  removeListeners(count: number): void;
}

type PaymentHold = Pick<CheckoutReservation, 'id' | 'expiresAt' | 'subtotalPaise'>;

const testKey = /^rzp_test_[A-Za-z0-9]+$/;
const providerOrder = /^order_[A-Za-z0-9]{1,64}$/;
const providerPayment = /^pay_[A-Za-z0-9]{1,64}$/;
const providerSignature = /^[0-9a-f]{64}$/i;
let openingCheckout = false;

function checkoutModule() {
  if (process.env.EXPO_PUBLIC_ENABLE_STAGING_RAZORPAY_CHECKOUT !== '1' ||
      !isStagingSupabaseProject(process.env.EXPO_PUBLIC_SUPABASE_URL?.trim() ?? '') ||
      !/^sb_publishable_[A-Za-z0-9_-]+$/.test(process.env.EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim() ?? '') ||
      (Platform.OS !== 'android' && Platform.OS !== 'ios')) return null;

  const checkout = TurboModuleRegistry.get<CheckoutModule>('RNRazorpayCheckout');
  const events = Platform.OS === 'ios' ? TurboModuleRegistry.get<CheckoutEventModule>('RazorpayEventEmitter') : null;
  return checkout && (Platform.OS === 'android' || events) ? { checkout, events } : null;
}

export function razorpayTestCheckoutAvailable(): boolean {
  return checkoutModule() !== null;
}

export async function openRazorpayTestCheckout(
  reservation: PaymentHold,
  payment: CheckoutPayment,
  language: 'en' | 'ta' = 'en',
): Promise<CheckoutPaymentConfirmation> {
  const native = checkoutModule();
  const gateway = payment.gateway;
  const remainingMs = Date.parse(reservation.expiresAt) - Date.now();
  if (!native || openingCheckout || !gateway || !testKey.test(gateway.keyId) || !providerOrder.test(gateway.orderId) ||
      payment.status !== 'pending' || payment.orderId !== null || payment.reservationId !== reservation.id ||
      payment.amountPaise !== reservation.subtotalPaise || payment.currency !== 'INR' ||
      !Number.isSafeInteger(payment.amountPaise) || payment.amountPaise < 100 ||
      !Number.isFinite(remainingMs) || remainingMs <= 0) {
    throw new Error('Razorpay Test Mode checkout is unavailable');
  }

  // The Android wrapper publishes device events. iOS needs its SDK event emitter to start observing.
  const emitter = native.events ? new NativeEventEmitter(native.events) : null;
  const subscribe = (event: string, listener: (data: unknown) => void) => emitter
    ? emitter.addListener(event, listener)
    : DeviceEventEmitter.addListener(event, listener);
  const checkoutTimeout = Math.min(600, Math.max(1, Math.ceil(remainingMs / 1000)));
  openingCheckout = true;
  try {
    const response = await new Promise<unknown>((resolve, reject) => {
      const interrupted = () => {
        cleanup();
        reject(new Error('Razorpay Test Mode checkout was interrupted'));
      };
      const success = subscribe('Razorpay::PAYMENT_SUCCESS', (data) => {
        cleanup();
        resolve(data);
      });
      const failure = subscribe('Razorpay::PAYMENT_ERROR', interrupted);
      const wallet = subscribe('Razorpay::EXTERNAL_WALLET_SELECTED', interrupted);
      const timeout = setTimeout(interrupted, checkoutTimeout * 1000 + 15_000);
      function cleanup() {
        success.remove();
        failure.remove();
        wallet.remove();
        clearTimeout(timeout);
      }
      try {
        native.checkout.open({
          key: gateway.keyId,
          order_id: gateway.orderId,
          amount: payment.amountPaise,
          currency: payment.currency,
          name: 'ZooGet',
          description: 'ZooGet Test Mode',
          timeout: checkoutTimeout,
          theme: { color: '#0B2245' },
          config: { display: { language: language === 'ta' ? 'tam' : 'en' } },
        });
      } catch {
        interrupted();
      }
    });

    if (typeof response !== 'object' || response === null) throw new Error('Invalid Razorpay callback');
    const { razorpay_order_id, razorpay_payment_id, razorpay_signature } = response as Record<string, unknown>;
    if (razorpay_order_id !== gateway.orderId || typeof razorpay_payment_id !== 'string' ||
        typeof razorpay_signature !== 'string' || !providerPayment.test(razorpay_payment_id) ||
        !providerSignature.test(razorpay_signature)) throw new Error('Invalid Razorpay callback');

    return {
      reservationId: reservation.id,
      providerOrderId: gateway.orderId,
      providerPaymentId: razorpay_payment_id,
      providerSignature: razorpay_signature,
    };
  } finally {
    openingCheckout = false;
  }
}
