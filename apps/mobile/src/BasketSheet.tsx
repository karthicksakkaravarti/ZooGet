import { formatPrice, type CatalogProduct, type Language } from '@zooget/core';
import { Modal, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { copy } from './copy';
import { services } from './services';
import { colors, common } from './theme';
import type { useBasketReservation } from './useBasketReservation';

type Props = {
  language: Language;
  visible: boolean;
  lines: { product: CatalogProduct; quantity: number }[];
  subtotal: number;
  signedIn: boolean;
  checkout: ReturnType<typeof useBasketReservation>;
  onClose: () => void;
  onRemove: (id: string) => void;
};

const timeFormats = {
  en: new Intl.DateTimeFormat('en-IN', { hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' }),
  ta: new Intl.DateTimeFormat('ta-IN', { hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' }),
};

export function BasketSheet({ language, visible, lines, subtotal, signedIn, checkout, onClose, onRemove }: Props) {
  const t = copy[language];
  const { state, reservation, locked, canReserve, reserve, release } = checkout;
  const reserving = state.kind === 'reserving';
  const releasing = state.kind === 'releasing';
  const displayLines = reservation ? reservation.items.map((item) => ({
    id: item.productId,
    name: language === 'ta' ? item.nameTa : item.nameEn,
    detail: `× ${item.quantity}`,
    total: item.quantity * item.unitPricePaise,
  })) : lines.map(({ product, quantity }) => ({
    id: product.id,
    name: language === 'ta' ? product.nameTa : product.nameEn,
    detail: `${product.packSize} × ${quantity}`,
    total: quantity * product.pricePaise,
  }));

  return (
    <Modal animationType="slide" presentationStyle="pageSheet" visible={visible} onRequestClose={onClose}>
      <SafeAreaView style={common.sheetBackground}>
        <ScrollView contentContainerStyle={common.sheetContent}>
          <View style={common.sheetHeader}>
            <Text accessibilityRole="header" style={common.title}>{t.basket}</Text>
            <Pressable accessibilityRole="button" onPress={onClose} style={common.quietButton}>
              <Text style={common.quietButtonText}>{t.close}</Text>
            </Pressable>
          </View>

          {displayLines.length === 0 && <Text style={common.body}>{t.emptyBasket}</Text>}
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
          {displayLines.length > 0 && (
            <View style={styles.subtotal}>
              <Text style={common.body}>{t.subtotal}</Text>
              <Text style={styles.price}>{formatPrice(reservation?.subtotalPaise ?? subtotal, language)}</Text>
            </View>
          )}

          {reservation && (
            <>
              <Text style={common.body} accessibilityLiveRegion="polite">
                {t.holdUntil} {timeFormats[language].format(new Date(reservation.expiresAt))} IST
              </Text>
              <Pressable
                accessibilityRole="button"
                accessibilityState={{ busy: releasing }}
                disabled={releasing}
                onPress={release}
                style={[common.button, releasing && common.disabled]}
              >
                <Text style={common.buttonText}>{releasing ? t.pending : t.release}</Text>
              </Pressable>
            </>
          )}
          {(canReserve || reserving) && !reservation && (
            <Pressable
              accessibilityRole="button"
              accessibilityState={{ busy: reserving }}
              disabled={reserving}
              onPress={reserve}
              style={[common.button, reserving && common.disabled]}
            >
              <Text style={common.buttonText}>{reserving ? t.pending : state.kind === 'retry' ? t.tryAgain : t.reserve}</Text>
            </Pressable>
          )}
          {services.kind === 'connected' && lines.length > 0 && !locked && !canReserve && (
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
          <Text style={common.muted}>{t.orderingPaused}</Text>
        </ScrollView>
      </SafeAreaView>
    </Modal>
  );
}

const styles = StyleSheet.create({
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
