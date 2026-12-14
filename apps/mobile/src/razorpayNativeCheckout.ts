import { DeviceEventEmitter, NativeEventEmitter, Platform, TurboModuleRegistry, type TurboModule } from 'react-native';
import type { CheckoutPaymentConfirmation, Language } from '@zooget/core';

interface CheckoutModule extends TurboModule {
  open(options: object): void;
}

interface CheckoutEventModule extends TurboModule {
  addListener(eventName: string): void;
  removeListeners(count: number): void;
}

export const razorpayOrderId = /^order_[A-Za-z0-9]{1,64}$/;
const providerPayment = /^pay_[A-Za-z0-9]{1,64}$/;
const providerSignature = /^[0-9a-f]{64}$/i;
let openingCheckout = false;

function checkoutModule() {
  if (Platform.OS !== 'android' && Platform.OS !== 'ios') return null;
  const checkout = TurboModuleRegistry.get<CheckoutModule>('RNRazorpayCheckout');
  const events = Platform.OS === 'ios' ? TurboModuleRegistry.get<CheckoutEventModule>('RazorpayEventEmitter') : null;
  return checkout && (Platform.OS === 'android' || events) ? { checkout, events } : null;
}

export function nativeRazorpayCheckoutAvailable() {
  return checkoutModule() !== null;
}

export async function openNativeRazorpayCheckout({
  reservationId, expiresAt, amountPaise, gateway, language, description,
}: {
  reservationId: string;
  expiresAt: string;
  amountPaise: number;
  gateway: { keyId: string; orderId: string };
  language: Language;
  description: string;
}): Promise<CheckoutPaymentConfirmation> {
  const native = checkoutModule();
  const remainingMs = Date.parse(expiresAt) - Date.now();
  if (!native || openingCheckout || !razorpayOrderId.test(gateway.orderId) ||
      !Number.isSafeInteger(amountPaise) || amountPaise < 100 || !Number.isFinite(remainingMs) || remainingMs <= 0) {
    throw new Error('Razorpay checkout is unavailable');
  }

  // Android publishes device events. iOS needs its SDK event emitter to start observing.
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
        reject(new Error('Razorpay checkout was interrupted'));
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
          amount: amountPaise,
          currency: 'INR',
          name: 'ZooGet',
          description,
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
      reservationId,
      providerOrderId: gateway.orderId,
      providerPaymentId: razorpay_payment_id,
      providerSignature: razorpay_signature,
    };
  } finally {
    openingCheckout = false;
  }
}
