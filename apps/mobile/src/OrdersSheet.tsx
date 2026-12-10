import { formatPrice, type CustomerOrder, type Language } from '@zooget/core';
import { useEffect, useState } from 'react';
import { ActivityIndicator, FlatList, Modal, Pressable, StyleSheet, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { copy } from './copy';
import { services } from './services';
import { colors, common } from './theme';

type Props = { language: Language; accessToken: string; onClose: () => void };
type Result = { kind: 'loading' | 'error' } | { kind: 'ready'; orders: CustomerOrder[] };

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
  const loading = result.kind === 'loading';

  useEffect(() => {
    if (services.kind !== 'connected') return;

    let active = true;
    services.storefront.getOrders(accessToken).then(
      (orders) => active && setResult({ kind: 'ready', orders }),
      () => active && setResult({ kind: 'error' }),
    );
    return () => { active = false; };
  }, [accessToken, loadAttempt]);

  function refresh() {
    if (loading) return;
    setResult({ kind: 'loading' });
    setLoadAttempt((attempt) => attempt + 1);
  }

  return (
    <Modal animationType="slide" presentationStyle="pageSheet" onRequestClose={onClose}>
      <SafeAreaView style={common.sheetBackground}>
        <View style={[common.sheetContent, styles.header]}>
          <View style={common.sheetHeader}>
            <Text accessibilityRole="header" style={common.title}>{t.orders}</Text>
            <Pressable accessibilityRole="button" onPress={onClose} style={common.quietButton}>
              <Text style={common.quietButtonText}>{t.close}</Text>
            </Pressable>
          </View>
          <Pressable
            accessibilityRole="button"
            accessibilityState={{ busy: loading, disabled: loading }}
            disabled={loading}
            onPress={refresh}
            style={[common.quietButton, styles.refresh, loading && common.disabled]}
          >
            <Text style={common.quietButtonText}>{t.ordersRefresh}</Text>
          </Pressable>
        </View>

        <FlatList
          contentContainerStyle={[common.sheetContent, styles.list]}
          data={result.kind === 'ready' ? result.orders : []}
          keyExtractor={(order) => order.id}
          renderItem={({ item }) => <OrderCard order={item} language={language} />}
          ListEmptyComponent={loading ? (
            <View style={styles.loading}>
              <ActivityIndicator color={colors.accent} />
              <Text accessibilityLiveRegion="polite" style={common.muted}>{t.ordersLoading}</Text>
            </View>
          ) : result.kind === 'error' ? (
            <Text accessibilityRole="alert" style={common.error}>{t.ordersError}</Text>
          ) : (
            <Text accessibilityLiveRegion="polite" style={common.muted}>{t.ordersEmpty}</Text>
          )}
        />
      </SafeAreaView>
    </Modal>
  );
}

function OrderCard({ order, language }: { order: CustomerOrder; language: Language }) {
  const t = copy[language];
  return (
    <View style={styles.card}>
      <View style={styles.row}>
        <Text accessibilityRole="header" style={common.body}>
          {dateFormats[language].format(new Date(order.createdAt))}
        </Text>
        <Text style={styles.status}>{t.orderStatus[order.status]}</Text>
      </View>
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
    </View>
  );
}

const styles = StyleSheet.create({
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
  total: { color: colors.ink, fontSize: 16, fontWeight: '800' },
});
