import { formatPrice, pilotCheckoutQuoteCopy, type CatalogProduct, type DeliveryAddress, type Language } from '@zooget/core';
import { Modal, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { copy } from './copy';
import { checkoutCopy } from './checkoutCopy';
import { DeliveryAddressPanel } from './DeliveryAddressPanel';
import { PilotCheckoutQuotePanel } from './PilotCheckoutQuotePanel';
import { PilotPaymentActions } from './PilotPaymentActions';
import { services } from './services';
import { colors, common } from './theme';
import type { useBasketReservation } from './useBasketReservation';
import type { usePilotCheckoutQuote } from './usePilotCheckoutQuote';
import type { usePilotPayment } from './usePilotPayment';
import type { useStagingPayment } from './useStagingPayment';

type Props = {
  language: Language;
  visible: boolean;
  lines: { product: CatalogProduct; quantity: number }[];
  subtotal: number;
  signedIn: boolean;
  checkout: ReturnType<typeof useBasketReservation>;
  checkoutQuote: ReturnType<typeof usePilotCheckoutQuote>;
  payment: ReturnType<typeof useStagingPayment>;
  pilotPayment: ReturnType<typeof usePilotPayment>;
  addressEnabled: boolean;
  address: DeliveryAddress | null;
  locationReady: boolean;
  checkingLocation: boolean;
  locationMessage?: string;
  onCheckLocation: () => void;
  onEditAddress: () => void;
  onConfirmAddress: (address: DeliveryAddress) => void;
  onClose: () => void;
  onRemove: (id: string) => void;
  onOpenOrders: () => void;
};

const timeFormats = {
  en: new Intl.DateTimeFormat('en-IN', { hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' }),
  ta: new Intl.DateTimeFormat('ta-IN', { hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' }),
};

export function BasketSheet({ language, visible, lines, subtotal, signedIn, checkout, checkoutQuote, payment, pilotPayment, addressEnabled, address,
  locationReady, checkingLocation, locationMessage, onCheckLocation, onEditAddress, onConfirmAddress, onClose, onRemove, onOpenOrders,
}: Props) {
  const t = copy[language];
  const checkoutText = checkoutCopy[language];
  const { state, reservation, canReserve, reserve, release } = checkout;
  const activePayment = pilotPayment.configured ? pilotPayment : payment;
  const locked = checkout.locked || activePayment.locked;
  const reserving = state.kind === 'reserving';
  const releasing = state.kind === 'releasing';
  const showingQuoteAmounts = checkoutQuote !== null && 'quote' in checkoutQuote.state;
  const quoteState = checkoutQuote?.state;
  const acceptedPayablePaise = quoteState?.kind === 'ready' && quoteState.quote.acceptedAt !== null
    ? quoteState.quote.payablePaise : undefined;
  const pilotQuoteEnabled = services.kind === 'connected' && services.pilotCheckoutQuoteEnabled;
  const recovering = activePayment.pending !== null && !reservation;
  const displayLines = reservation ? reservation.items.map((item) => ({
    id: item.productId,
    name: language === 'ta' ? item.nameTa : item.nameEn,
    detail: `× ${item.quantity}`,
    total: item.quantity * item.unitPricePaise,
  })) : recovering ? [] : lines.map(({ product, quantity }) => ({
    id: product.id,
    name: language === 'ta' ? product.nameTa : product.nameEn,
    detail: `${product.packSize} × ${quantity}`,
    total: quantity * product.pricePaise,
  }));

  return (
    <Modal animationType="slide" presentationStyle="pageSheet" visible={visible} onRequestClose={onClose}>
      <SafeAreaView style={common.sheetBackground}>
        <ScrollView contentContainerStyle={common.sheetContent} keyboardShouldPersistTaps="handled">
          <View style={common.sheetHeader}>
            <Text accessibilityRole="header" style={common.title}>{t.basket}</Text>
            <Pressable accessibilityRole="button" onPress={onClose} style={common.quietButton}>
              <Text style={common.quietButtonText}>{t.close}</Text>
            </Pressable>
          </View>

          {recovering ? <Text style={common.body}>
            {checkoutText.heldItems(Object.values(activePayment.pending?.quantities ?? {}).reduce((total, quantity) => total + quantity, 0))}
          </Text> : displayLines.length === 0 && !activePayment.working && <Text style={common.body}>{t.emptyBasket}</Text>}
          {displayLines.map((line) => (
            <View key={line.id} style={styles.line}>
              <View style={styles.product}>
                <Text style={styles.price}>{line.name}</Text>
                <Text style={common.muted}>{line.detail}</Text>
                <Text style={styles.price}>{formatPrice(line.total, language)}</Text>
              </View>
              {!locked && (
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel={`${t.remove} ${line.name}`}
                  onPress={() => onRemove(line.id)}
                  style={common.quietButton}
                >
                  <Text style={common.quietButtonText}>{t.remove}</Text>
                </Pressable>
              )}
            </View>
          ))}
          {!showingQuoteAmounts && (displayLines.length > 0 || recovering) && (
            <View style={styles.subtotal}>
              <Text style={common.body}>{t.subtotal}</Text>
              <Text style={styles.price}>{formatPrice(reservation?.subtotalPaise ?? activePayment.pending?.subtotalPaise ?? subtotal, language)}</Text>
            </View>
          )}

          {addressEnabled && (Boolean(reservation?.deliveryAddress) || (!recovering && lines.length > 0)) && (
            <DeliveryAddressPanel language={language} address={reservation?.deliveryAddress ?? address}
              locked={locked} locationReady={locationReady} checking={checkingLocation} locationMessage={locationMessage}
              onCheckLocation={onCheckLocation} onEditAddress={onEditAddress} onConfirm={onConfirmAddress} />
          )}
          {reservation && (
            <>
              <Text style={common.body} accessibilityLiveRegion="polite">
                {t.holdUntil} {timeFormats[language].format(new Date(reservation.expiresAt))} IST
              </Text>
              <Pressable
                accessibilityRole="button"
                accessibilityState={{ busy: releasing }}
                disabled={releasing || activePayment.locked}
                onPress={() => {
                  if (!activePayment.mayRelease()) return;
                  if (pilotPayment.configured) pilotPayment.blockReleasedOffer();
                  if (checkoutQuote) void checkoutQuote.releaseHold(release);
                  else void release();
                }}
                style={[common.quietButton, (releasing || activePayment.locked) && common.disabled]}
              >
                <Text style={common.quietButtonText}>{releasing ? t.pending : t.release}</Text>
              </Pressable>
            </>
          )}
          {(canReserve || reserving) && !reservation && !activePayment.locked && (
            <Pressable
              accessibilityRole="button"
              accessibilityState={{ busy: reserving }}
              disabled={reserving}
              onPress={() => { activePayment.resetResult(); void reserve(); }}
              style={[common.button, reserving && common.disabled]}
            >
              <Text style={common.buttonText}>{reserving ? t.pending : state.kind === 'retry' ? t.tryAgain : t.reserve}</Text>
            </Pressable>
          )}
          {services.kind === 'connected' && !addressEnabled && lines.length > 0 && !locked && !canReserve && (
            <Text style={common.muted}>{signedIn ? t.holdLocation : t.holdSignIn}</Text>
          )}
          {state.kind === 'retry' && <Text accessibilityRole="alert" style={common.error}>{t.holdRetry}</Text>}
          {state.kind === 'held' && state.releaseFailed && (
            <Text accessibilityRole="alert" style={common.error}>{t.holdReleaseError}</Text>
          )}
          {state.kind === 'idle' && state.notice && (
            <Text accessibilityLiveRegion="polite" style={state.notice === 'released' ? common.body : common.error}>
              {t.holdNotice[state.notice]}
            </Text>
          )}
          {pilotQuoteEnabled ? (
            <>
              {checkoutQuote && <PilotCheckoutQuotePanel checkoutQuote={checkoutQuote} language={language}
                paymentConfigured={pilotPayment.configured} />}
              {pilotPayment.configured
                ? <PilotPaymentActions payment={pilotPayment} language={language}
                    acceptedPayablePaise={acceptedPayablePaise} onOpenOrders={onOpenOrders} />
                : !checkoutQuote && <Text style={common.muted}>{pilotCheckoutQuoteCopy[language].unavailable}</Text>}
            </>
          ) : payment.configured ? (
            <TestPaymentActions payment={payment} language={language} holdAmount={reservation?.subtotalPaise} onOpenOrders={onOpenOrders} />
          ) : <Text style={common.muted}>{t.orderingPaused}</Text>}
        </ScrollView>
      </SafeAreaView>
    </Modal>
  );
}

function TestPaymentActions({ payment, language, holdAmount, onOpenOrders }: {
  payment: ReturnType<typeof useStagingPayment>;
  language: Language;
  holdAmount?: number;
  onOpenOrders: () => void;
}) {
  const t = checkoutCopy[language];
  const { state } = payment;
  const message = state.kind === 'confirmed' ? `${t.confirmed} #${state.orderId.slice(0, 8).toUpperCase()}.`
    : state.kind === 'working' || state.kind === 'loading' ? t.working
    : state.kind === 'pending' ? t.recovery
    : state.kind === 'expired' ? t.expired
    : state.kind === 'storageError' ? t.storage
    : state.kind === 'refund_required' ? t.refund
    : state.kind === 'unavailable' ? t.unavailable
    : holdAmount && holdAmount < 100 ? t.minimum
    : holdAmount && !payment.nativeAvailable ? t.buildRequired : null;

  return <View style={styles.payment}>
    <Text style={common.muted}>{t.testMode}</Text>
    {message && <Text accessibilityLiveRegion="polite" style={common.body}>{message}</Text>}
    {payment.canStart && <Pressable accessibilityRole="button" onPress={payment.start} style={common.button}>
      <Text style={common.buttonText}>{payment.pending ? t.resume : t.pay}</Text>
    </Pressable>}
    {payment.canCheck && <Pressable accessibilityRole="button" onPress={payment.check} style={common.quietButton}>
      <Text style={common.quietButtonText}>{t.status}</Text>
    </Pressable>}
    {state.kind === 'expired' && <Pressable accessibilityRole="button" onPress={payment.discard} style={common.button}>
      <Text style={common.buttonText}>{t.return}</Text>
    </Pressable>}
    {payment.needsRead && <Pressable accessibilityRole="button" onPress={payment.retryRead} style={common.quietButton}>
      <Text style={common.quietButtonText}>{copy[language].tryAgain}</Text>
    </Pressable>}
    {(payment.pending || state.kind === 'confirmed' || state.kind === 'refund_required') && (
      <Pressable accessibilityRole="button" onPress={onOpenOrders} style={common.quietButton}>
        <Text style={common.quietButtonText}>{t.orders}</Text>
      </Pressable>
    )}
  </View>;
}

const styles = StyleSheet.create({
  payment: { gap: 10 },
  product: { flex: 1, gap: 2 },
  price: { color: colors.ink, fontSize: 16, fontWeight: '700' },
  line: {
    flexDirection: 'row',
    borderBottomWidth: 1,
    borderBottomColor: colors.border,
    alignItems: 'center',
    paddingVertical: 10,
    gap: 12,
  },
  subtotal: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', gap: 8 },
});
