import { formatPrice, pilotCheckoutQuoteCopy, type Language } from '@zooget/core';
import { Pressable, StyleSheet, Text, View } from 'react-native';

import { common } from './theme';
import type { usePilotPayment } from './usePilotPayment';

const copy = {
  en: {
    pay: 'Pay', resume: 'Resume payment', check: 'Check payment status', working: 'Checking your payment…',
    pending: 'Check the payment status before placing another order.',
    expired: 'The hold expired. Check the payment status to see what happened.',
    unavailable: 'Payment is currently unavailable in this build.',
    noAttempt: 'No payment was found for this hold. Hold your items again to get a new total.',
    storage: 'ZooGet couldn’t save or read your payment. Try again.',
    confirmed: 'Payment confirmed for order', refund: 'A payment needs a refund. Contact ZooGet support.',
    orders: 'View orders', retry: 'Try again',
    continueShopping: 'Continue shopping', earlier: 'Earlier payments', hold: 'Hold',
    earlierPending: 'Payment status is still pending. You can check it again later.',
  },
  ta: {
    pay: 'செலுத்தவும்', resume: 'கட்டணத்தைத் தொடரவும்', check: 'கட்டண நிலையைச் சரிபார்க்கவும்', working: 'உங்கள் கட்டணத்தைச் சரிபார்க்கிறோம்…',
    pending: 'மற்றொரு ஆர்டரைச் செய்வதற்கு முன் கட்டண நிலையைச் சரிபாருங்கள்.',
    expired: 'முன்பதிவு காலாவதியானது. என்ன நடந்தது என்பதை அறிய கட்டண நிலையைச் சரிபாருங்கள்.',
    unavailable: 'இந்தப் பதிப்பில் தற்போது பணம் செலுத்த முடியாது.',
    noAttempt: 'இந்த முன்பதிவுக்கான கட்டணம் எதுவும் கிடைக்கவில்லை. புதிய தொகையைப் பெற பொருட்களை மீண்டும் ஒதுக்குங்கள்.',
    storage: 'ZooGet ஆல் உங்கள் கட்டணத்தைச் சேமிக்கவோ படிக்கவோ முடியவில்லை. மீண்டும் முயலுங்கள்.',
    confirmed: 'ஆர்டருக்கான கட்டணம் உறுதிசெய்யப்பட்டது', refund: 'ஒரு கட்டணத்தைத் திருப்பித் தர வேண்டும். ZooGet உதவியைத் தொடர்புகொள்ளுங்கள்.',
    orders: 'ஆர்டர்களைப் பார்க்கவும்', retry: 'மீண்டும் முயலுங்கள்',
    continueShopping: 'ஷாப்பிங்கைத் தொடரவும்', earlier: 'முந்தைய கட்டணங்கள்', hold: 'ஒதுக்கீடு',
    earlierPending: 'கட்டண நிலை இன்னும் நிலுவையில் உள்ளது. பின்னர் மீண்டும் சரிபார்க்கலாம்.',
  },
} as const;

export function PilotPaymentActions({ payment, language, acceptedPayablePaise, onOpenOrders }: {
  payment: ReturnType<typeof usePilotPayment>;
  language: Language;
  acceptedPayablePaise?: number;
  onOpenOrders: () => void;
}) {
  const t = copy[language];
  const { state, pending, earlier, earlierResult } = payment;
  const payablePaise = pending?.payablePaise ?? acceptedPayablePaise;
  const messages = {
    idle: !payment.nativeAvailable && payablePaise ? t.unavailable : null,
    loading: t.working,
    working: t.working,
    pending: payment.expired ? t.expired : t.pending,
    unavailable: t.unavailable,
    noAttempt: t.noAttempt,
    refund_required: t.refund,
    storageError: t.storage,
  };
  function statusMessage(status: typeof state) {
    return status.kind === 'confirmed' ? `${t.confirmed} #${status.orderId.slice(0, 8).toUpperCase()}.` : messages[status.kind];
  }
  const message = statusMessage(state);
  const earlierMessage = earlierResult?.state.kind === 'pending' ? t.earlierPending
    : earlierResult ? statusMessage(earlierResult.state) : null;
  const canViewOrders = state.kind === 'confirmed' || state.kind === 'refund_required' ||
    earlierResult?.state.kind === 'confirmed' || earlierResult?.state.kind === 'refund_required';
  if (!message && !payment.canStart && !payment.canCheck && !payment.needsRead && !canViewOrders &&
      !earlier.length && !earlierMessage) return null;

  return (
    <View style={styles.actions}>
      {pending && acceptedPayablePaise === undefined && (
        <Text style={common.muted}>{pilotCheckoutQuoteCopy[language].total} {formatPrice(pending.payablePaise, language)}</Text>
      )}
      {message && <Text testID="pilot-payment-status" accessibilityLiveRegion="polite" style={common.body}>{message}</Text>}
      {payment.canStart && payablePaise !== undefined && (
        <Pressable testID="pilot-payment-start" accessibilityRole="button" onPress={payment.start} style={common.button}>
          <Text style={common.buttonText}>{pending ? t.resume : t.pay} {formatPrice(payablePaise, language)}</Text>
        </Pressable>
      )}
      {payment.canCheck && (
        <Pressable testID="pilot-payment-check" accessibilityRole="button" onPress={payment.check} style={common.quietButton}>
          <Text style={common.quietButtonText}>{t.check}</Text>
        </Pressable>
      )}
      {payment.canCheck && payment.expired && (
        <Pressable testID="pilot-payment-archive" accessibilityRole="button" onPress={payment.archive} style={common.quietButton}>
          <Text style={common.quietButtonText}>{t.continueShopping}</Text>
        </Pressable>
      )}
      {payment.needsRead && (
        <Pressable accessibilityRole="button" onPress={payment.retryRead} style={common.quietButton}>
          <Text style={common.quietButtonText}>{t.retry}</Text>
        </Pressable>
      )}
      {earlier.length > 0 && (
        <View style={styles.actions}>
          <Text style={common.body}>{t.earlier}</Text>
          {earlier.map((attempt) => {
            const label = `${t.hold} #${attempt.id.slice(0, 8).toUpperCase()}`;
            return (
              <View key={attempt.id} style={styles.actions}>
                <Text style={common.muted}>{label} · {formatPrice(attempt.payablePaise, language)}</Text>
                <Pressable accessibilityRole="button" accessibilityLabel={`${t.check} · ${label}`}
                  disabled={payment.working || payment.needsRead} onPress={() => payment.checkEarlier(attempt.id)}
                  style={[common.quietButton, (payment.working || payment.needsRead) && common.disabled]}>
                  <Text style={common.quietButtonText}>{t.check}</Text>
                </Pressable>
              </View>
            );
          })}
        </View>
      )}
      {earlierResult && earlierMessage && (
        <Text testID="earlier-pilot-payment-status" accessibilityLiveRegion="polite" style={common.body}>
          {`${t.hold} #${earlierResult.reservationId.slice(0, 8).toUpperCase()} · ${earlierMessage}`}
        </Text>
      )}
      {canViewOrders && (
        <Pressable accessibilityRole="button" onPress={onOpenOrders} style={common.quietButton}>
          <Text style={common.quietButtonText}>{t.orders}</Text>
        </Pressable>
      )}
    </View>
  );
}

const styles = StyleSheet.create({ actions: { gap: 10 } });
