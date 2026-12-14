import { formatPrice, type AftercareOrder, type DeliveryAddress, type Language, type PilotCancellationOrderWithAddress } from '@zooget/core';
import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react';
import { ActivityIndicator, AppState, FlatList, Modal, Pressable, StyleSheet, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { copy } from './copy';
import { checkoutCopy } from './checkoutCopy';
import { OrderAftercareDetails } from './OrderAftercareDetails';
import { PilotOrderCancellationControls } from './PilotOrderCancellationControls';
import { services } from './services';
import { colors, common } from './theme';

type Props = { language: Language; accessToken: string; onClose: () => void };
type Order = (AftercareOrder & { deliveryAddress?: DeliveryAddress | null }) | PilotCancellationOrderWithAddress;
type Result = { kind: 'loading' | 'error' } | { kind: 'ready'; orders: Order[] };
type PinDisplay = { kind: 'loading' | 'unavailable' | 'error' } | { kind: 'revealed'; code: string };
type PinRecord = { orderId: string; accessToken: string; display: PinDisplay };

const dateOptions: Intl.DateTimeFormatOptions = {
  day: 'numeric', month: 'short', year: 'numeric', hour: 'numeric', minute: '2-digit',
  timeZone: 'Asia/Kolkata', timeZoneName: 'short',
};
const dateFormats = {
  en: new Intl.DateTimeFormat('en-IN', dateOptions),
  ta: new Intl.DateTimeFormat('ta-IN', dateOptions),
};

export function OrdersSheet({ language, accessToken, onClose }: Props) {
  const t = copy[language];
  const [result, setResult] = useState<Result>({ kind: 'loading' });
  const [loadAttempt, setLoadAttempt] = useState(0);
  const [pin, setPin] = useState<PinRecord | null>(null);
  const [selectedOrderId, setSelectedOrderId] = useState<string>();
  const pinRequest = useRef(0);
  const loading = result.kind === 'loading';
  const pilotAftercare = services.kind === 'connected' && services.pilotOrderAftercareEnabled;
  const pilotCancellation = services.kind === 'connected' && services.pilotOrderCancellationEnabled;
  const aftercareEnabled = services.kind === 'connected' && (services.isStaging || pilotAftercare);

  const clearPin = useCallback(() => {
    pinRequest.current += 1;
    setPin(null);
  }, []);

  useEffect(() => {
    clearPin();
    const listener = AppState.addEventListener('change', (state) => {
      if (state !== 'active') clearPin();
    });
    return () => {
      pinRequest.current += 1;
      listener.remove();
    };
  }, [accessToken, clearPin]);

  useEffect(() => {
    if (services.kind !== 'connected') return;

    let active = true;
    const request = pilotCancellation
      ? services.storefront.getPilotCancellationOrdersWithAddress(accessToken)
      : aftercareEnabled
      ? services.deliveryAddressEnabled
        ? services.storefront.getAftercareOrdersWithAddress(accessToken)
        : services.storefront.getAftercareOrders(accessToken)
      : services.deliveryAddressEnabled
        ? services.storefront.getOrdersWithAddress(accessToken)
        : services.storefront.getOrders(accessToken);
    request.then(
      (orders) => active && setResult({ kind: 'ready', orders }),
      () => active && setResult({ kind: 'error' }),
    );
    return () => { active = false; };
  }, [accessToken, aftercareEnabled, pilotCancellation, loadAttempt]);

  function refresh() {
    if (loading) return;
    clearPin();
    setResult({ kind: 'loading' });
    setLoadAttempt((attempt) => attempt + 1);
  }

  function close() {
    clearPin();
    if (selectedOrderId) setSelectedOrderId(undefined);
    else onClose();
  }

  async function showPin(orderId: string) {
    if (services.kind !== 'connected' || AppState.currentState !== 'active') return;

    const request = ++pinRequest.current;
    const scoped = { orderId, accessToken };
    setPin({ ...scoped, display: { kind: 'loading' } });

    let display: PinDisplay;
    try {
      const code = await services.storefront.getDeliveryPin(orderId, accessToken);
      display = code === null ? { kind: 'unavailable' } : { kind: 'revealed', code };
    } catch {
      display = { kind: 'error' };
    }

    if (pinRequest.current === request && AppState.currentState === 'active') {
      setPin({ ...scoped, display });
    }
  }

  return (
    <Modal animationType="slide" presentationStyle="pageSheet" onRequestClose={close}>
      <SafeAreaView style={common.sheetBackground}>
        <View style={[common.sheetContent, styles.header]}>
          <View style={common.sheetHeader}>
            <Text accessibilityRole="header" style={common.title}>
              {selectedOrderId ? (pilotAftercare ? t.aftercare.paidTitle : t.aftercare.title) : t.orders}
            </Text>
            <Pressable accessibilityRole="button" onPress={close} style={common.quietButton}>
              <Text style={common.quietButtonText}>{selectedOrderId ? t.orders : t.close}</Text>
            </Pressable>
          </View>
          {!selectedOrderId && <Pressable
            accessibilityRole="button"
            accessibilityState={{ busy: loading, disabled: loading }}
            disabled={loading}
            onPress={refresh}
            style={[common.quietButton, styles.refresh, loading && common.disabled]}
          >
            <Text style={common.quietButtonText}>{t.ordersRefresh}</Text>
          </Pressable>}
        </View>

        {selectedOrderId && services.kind === 'connected' && aftercareEnabled ? (
          <OrderAftercareDetails
            key={selectedOrderId}
            orderId={selectedOrderId}
            storefront={services.storefront}
            accessToken={accessToken}
            language={language}
            pilot={pilotAftercare}
          />
        ) : <FlatList
          contentContainerStyle={[common.sheetContent, styles.list]}
          data={result.kind === 'ready' ? result.orders : []}
          keyExtractor={(order) => order.id}
          renderItem={({ item }) => (
            <OrderCard
              order={item}
              language={language}
              pin={pin?.orderId === item.id && pin.accessToken === accessToken ? pin.display : undefined}
              onShowPin={() => showPin(item.id)}
              onHidePin={clearPin}
              onOpenAftercare={aftercareEnabled ? () => {
                clearPin();
                setSelectedOrderId(item.id);
              } : undefined}
              cancellation={pilotCancellation && services.kind === 'connected' && 'fullRefundAmountPaise' in item
                ? <PilotOrderCancellationControls order={item} storefront={services.storefront} accessToken={accessToken}
                  language={language} refresh={refresh} />
                : undefined}
            />
          )}
          ListEmptyComponent={loading ? (
            <View style={styles.loading}>
              <ActivityIndicator color={colors.ink} />
              <Text accessibilityLiveRegion="polite" style={common.muted}>{t.ordersLoading}</Text>
            </View>
          ) : result.kind === 'error' ? (
            <Text accessibilityRole="alert" style={common.error}>{t.ordersError}</Text>
          ) : (
            <Text accessibilityLiveRegion="polite" style={common.muted}>{t.ordersEmpty}</Text>
          )}
        />}
      </SafeAreaView>
    </Modal>
  );
}

type OrderCardProps = {
  order: Order;
  language: Language;
  pin?: PinDisplay;
  onShowPin: () => void;
  onHidePin: () => void;
  onOpenAftercare?: () => void;
  cancellation?: ReactNode;
};

function OrderCard({ order, language, pin, onShowPin, onHidePin, onOpenAftercare, cancellation }: OrderCardProps) {
  const t = copy[language];
  const checkout = checkoutCopy[language];
  const pinLoading = pin?.kind === 'loading';
  return (
    <View style={styles.card}>
      <View style={styles.row}>
        <Text accessibilityRole="header" style={common.body}>
          {t.aftercare.order} #{order.id.slice(0, 8).toUpperCase()}
        </Text>
        <Text style={styles.status}>{t.orderStatus[order.status]}</Text>
      </View>
      <Text style={common.muted}>{dateFormats[language].format(new Date(order.createdAt))}</Text>
      {order.deliveryAddress && <View style={styles.address}>
        <Text style={common.muted}>{checkout.address}</Text>
        <Text style={common.body}>{order.deliveryAddress.addressLine}</Text>
        <Text style={common.muted}>{checkout.landmarkValue} · {order.deliveryAddress.landmark}</Text>
      </View>}
      {order.items.map((item) => (
        <View key={item.productId} style={styles.row}>
          <Text style={styles.productName}>{language === 'ta' ? item.nameTa : item.nameEn}</Text>
          <Text style={common.muted}>{item.quantity} × {formatPrice(item.unitPricePaise, language)}</Text>
        </View>
      ))}
      <View style={[styles.row, styles.subtotal]}>
        <Text style={common.muted}>{t.subtotal}</Text>
        <Text style={styles.total}>{formatPrice(order.subtotalPaise, language)}</Text>
      </View>
      {order.status === 'out_for_delivery' && (
        <View style={styles.pinSection}>
          {pin?.kind === 'revealed' && (
            <>
              <Text
                selectable={false}
                style={styles.pinCode}
                accessibilityLabel={`${t.deliveryPin} ${pin.code.split('').join(' ')}`}
              >
                {pin.code}
              </Text>
              <Text style={common.muted}>{t.deliveryPinHandoff}</Text>
            </>
          )}
          {pin?.kind === 'unavailable' && <Text style={common.muted}>{t.deliveryPinUnavailable}</Text>}
          {pin?.kind === 'error' && <Text accessibilityRole="alert" style={common.error}>{t.deliveryPinError}</Text>}
          <Pressable
            accessibilityRole="button"
            accessibilityState={{ busy: pinLoading, disabled: pinLoading }}
            disabled={pinLoading}
            onPress={pin?.kind === 'revealed' ? onHidePin : onShowPin}
            style={[common.quietButton, styles.refresh, pinLoading && common.disabled]}
          >
            <Text style={common.quietButtonText}>
              {pin?.kind === 'revealed' ? t.hideDeliveryPin : pinLoading ? t.deliveryPinLoading : t.showDeliveryPin}
            </Text>
          </Pressable>
        </View>
      )}
      {onOpenAftercare && (
        <Pressable accessibilityRole="button" onPress={onOpenAftercare} style={[common.quietButton, styles.refresh]}>
          <Text style={common.quietButtonText}>{t.aftercare.view}</Text>
        </Pressable>
      )}
      {cancellation}
    </View>
  );
}

const styles = StyleSheet.create({
  address: { gap: 4, paddingVertical: 6 },
  header: { gap: 0, paddingBottom: 0 },
  refresh: { alignSelf: 'flex-start' },
  list: { paddingTop: 8 },
  loading: { flexDirection: 'row', alignItems: 'center', gap: 10 },
  card: {
    backgroundColor: colors.surface,
    borderColor: colors.border,
    borderRadius: 16,
    borderWidth: 1,
    padding: 14,
    gap: 12,
  },
  row: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', alignItems: 'center', gap: 8 },
  status: { color: colors.ink, backgroundColor: colors.pale, borderRadius: 10, padding: 8, fontSize: 14, fontWeight: '700' },
  productName: { color: colors.ink, fontSize: 15, flexShrink: 1 },
  subtotal: { paddingTop: 8, borderTopWidth: 1, borderTopColor: colors.border },
  pinSection: { gap: 4, paddingTop: 8, borderTopWidth: 1, borderTopColor: colors.border },
  pinCode: { color: colors.ink, fontSize: 27, fontWeight: '800', letterSpacing: 3 },
  total: { color: colors.ink, fontSize: 16, fontWeight: '800' },
});
