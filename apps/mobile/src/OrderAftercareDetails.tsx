import {
  formatPrice, OrderAftercareError, pilotCheckoutQuoteCopy, pilotReceiptNoticeCopy, type createStorefrontClient, type Language, type OrderReceipt,
  type OrderSupportCategory, type OrderSupportRequest,
} from '@zooget/core';
import { randomUUID } from 'expo-crypto';
import { useEffect, useRef, useState } from 'react';
import { ActivityIndicator, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';

import { copy } from './copy';
import { colors, common } from './theme';

type Props = {
  orderId: string;
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  pilot: boolean;
};
type Result = { kind: 'loading' | 'error' | 'unavailable' } | { kind: 'ready'; receipt: OrderReceipt };
type Notice = 'submitted' | 'requestError' | 'retry' | 'alreadyOpen';

const categories: OrderSupportCategory[] = ['missing_or_damaged', 'delivery', 'payment', 'other'];
const dateOptions: Intl.DateTimeFormatOptions = {
  dateStyle: 'medium', timeStyle: 'short', timeZone: 'Asia/Kolkata',
};
const dates = {
  en: new Intl.DateTimeFormat('en-IN', dateOptions),
  ta: new Intl.DateTimeFormat('ta-IN', dateOptions),
};

export function OrderAftercareDetails({ orderId, storefront, accessToken, language, pilot }: Props) {
  const t = copy[language];
  const labels = t.aftercare;
  const breakdown = pilotCheckoutQuoteCopy[language];
  const [result, setResult] = useState<Result>({ kind: 'loading' });
  const [revision, setRevision] = useState(0);
  const [selected, setSelected] = useState<OrderSupportCategory>();
  const [notice, setNotice] = useState<Notice>();
  const [submitting, setSubmitting] = useState(false);
  const pending = useRef<OrderSupportRequest | null>(null);
  const sending = useRef(false);
  const mounted = useRef(false);

  useEffect(() => {
    mounted.current = true;
    return () => { mounted.current = false; };
  }, []);

  useEffect(() => {
    let active = true;
    setResult({ kind: 'loading' });
    void storefront.getOrderReceipt(orderId, accessToken).then(receipt => {
      if (!active) return;
      if (receipt?.tickets.some(ticket => ticket.category === pending.current?.category && ticket.status === 'open')) {
        pending.current = null;
        setSelected(undefined);
        setNotice(undefined);
      }
      setResult(receipt ? { kind: 'ready', receipt } : { kind: 'unavailable' });
    }, () => { if (active) setResult({ kind: 'error' }); });
    return () => { active = false; };
  }, [storefront, orderId, accessToken, revision]);

  async function submit() {
    if (!selected || sending.current || result.kind !== 'ready' ||
        result.receipt.tickets.some(ticket => ticket.category === selected && ticket.status === 'open')) return;
    const request = pending.current ?? { orderId, category: selected, requestId: randomUUID() };
    if (request.category !== selected) return;
    pending.current = request;
    sending.current = true;
    setNotice(undefined);
    setSubmitting(true);
    try {
      const ticket = await storefront.openOrderSupport(request, accessToken);
      if (!mounted.current) return;
      pending.current = null;
      setSelected(undefined);
      setNotice('submitted');
      setResult(previous => previous.kind === 'ready' ? {
        kind: 'ready', receipt: {
          ...previous.receipt,
          tickets: [ticket, ...previous.receipt.tickets.filter(current => current.ticketId !== ticket.ticketId)],
        },
      } : previous);
    } catch (error) {
      if (!mounted.current) return;
      if (error instanceof OrderAftercareError && error.code !== 'unknown') {
        pending.current = null;
        if (error.code === 'ticket_already_open') {
          setSelected(undefined);
          setNotice('alreadyOpen');
          setRevision(value => value + 1);
        } else {
          setNotice('requestError');
        }
      } else {
        setNotice('retry');
      }
    } finally {
      sending.current = false;
      if (mounted.current) setSubmitting(false);
    }
  }

  const receipt = result.kind === 'ready' ? result.receipt : undefined;
  const available = categories.filter(category => !receipt?.tickets.some(ticket => ticket.category === category && ticket.status === 'open'));
  const canSubmit = selected !== undefined && available.includes(selected) && !submitting;
  const refresh = () => { if (!sending.current) setRevision(value => value + 1); };
  if (!receipt) return (
    <View style={common.sheetContent}>
      {result.kind === 'loading' ? (
        <View style={styles.loading}>
          <ActivityIndicator color={colors.ink} />
          <Text accessibilityLiveRegion="polite" style={common.muted}>{labels.loading}</Text>
        </View>
      ) : (
        <>
          <Text accessibilityRole="alert" style={common.error}>
            {result.kind === 'unavailable' ? (pilot ? labels.paidUnavailable : labels.unavailable) : labels.failed}
          </Text>
          <Pressable accessibilityRole="button" style={common.quietButton} onPress={refresh}>
            <Text style={common.quietButtonText}>{t.tryAgain}</Text>
          </Pressable>
        </>
      )}
    </View>
  );

  const paid = receipt.kind === 'razorpay_live';
  return (
    <ScrollView contentContainerStyle={common.sheetContent}>
      <View style={styles.card}>
        <Text accessibilityRole="header" style={styles.heading}>{labels[receipt.kind]}</Text>
        <Text style={common.body}>{labels.order} #{receipt.orderId.slice(0, 8).toUpperCase()} · {t.orderStatus[receipt.status]}</Text>
        <Text style={common.muted}>{dates[language].format(new Date(receipt.createdAt))}</Text>
        {paid && receipt.fulfillmentNotice && (
          <Text accessibilityLiveRegion="polite" style={common.body}>
            {pilotReceiptNoticeCopy[language][receipt.fulfillmentNotice]}
          </Text>
        )}
        {receipt.items.map(item => (
          <ValueLine
            key={item.productId}
            label={language === 'ta' ? item.nameTa : item.nameEn}
            value={`${item.quantity} × ${formatPrice(item.unitPricePaise, language)}`}
          />
        ))}
        <View style={styles.amounts}>
          {paid ? <>
            <ValueLine label={breakdown.merchandise} value={formatPrice(receipt.subtotalPaise, language)} />
            <ValueLine label={breakdown.deliveryFee} value={formatPrice(receipt.deliveryFeePaise, language)} />
            {receipt.includedTaxPaise > 0 &&
              <ValueLine label={breakdown.includedTax} value={formatPrice(receipt.includedTaxPaise, language)} />}
            <ValueLine label={breakdown.additionalTax} value={formatPrice(receipt.additionalTaxPaise, language)} />
            <ValueLine label={labels.paidTotal} value={formatPrice(receipt.paidTotalPaise, language)} />
          </> : <>
            <ValueLine label={labels.total} value={formatPrice(receipt.subtotalPaise, language)} />
            <ValueLine label={labels.charged} value={formatPrice(0, language)} />
          </>}
          {receipt.processedRefundPaise > 0 &&
            <ValueLine label={paid ? labels.paidProcessed : labels.processed} value={formatPrice(receipt.processedRefundPaise, language)} />}
          {receipt.pendingRefundPaise > 0 &&
            <ValueLine label={paid ? labels.paidPending : labels.pending} value={formatPrice(receipt.pendingRefundPaise, language)} />}
          {paid && (receipt.reviewRefundPaise ?? 0) > 0 &&
            <ValueLine label={pilotReceiptNoticeCopy[language].refundReview}
              value={formatPrice(receipt.reviewRefundPaise ?? 0, language)} />}
          {receipt.failedRefundPaise > 0 &&
            <ValueLine label={paid ? labels.paidFailed : labels.refundFailed} value={formatPrice(receipt.failedRefundPaise, language)} />}
        </View>
      </View>

      <View style={styles.card}>
        <Text accessibilityRole="header" style={styles.heading}>{labels.support}</Text>
        {receipt.tickets.map(ticket => (
          <View key={ticket.ticketId} style={styles.ticket}>
            <Text style={styles.heading}>{labels.reference} #{ticket.ticketId.slice(0, 8).toUpperCase()}</Text>
            <Text style={common.muted}>{labels.categories[ticket.category]} · {labels.statuses[ticket.status]}</Text>
          </View>
        ))}
        {available.length > 0 && (
          <>
            <Text style={common.muted}>{labels.choose}</Text>
            <View style={styles.choices}>
              {available.map(category => {
                const disabled = submitting || (pending.current !== null && pending.current.category !== category);
                return (
                  <Pressable
                    key={category}
                    accessibilityRole="button"
                    accessibilityState={{ selected: selected === category, disabled }}
                    disabled={disabled}
                    onPress={() => { setSelected(category); setNotice(undefined); }}
                    style={[styles.choice, selected === category && styles.selected, disabled && common.disabled]}
                  >
                    <Text style={common.quietButtonText}>{labels.categories[category]}</Text>
                  </Pressable>
                );
              })}
            </View>
            <Pressable
              accessibilityRole="button"
              accessibilityState={{ busy: submitting, disabled: !canSubmit }}
              disabled={!canSubmit}
              onPress={() => void submit()}
              style={[common.button, !canSubmit && common.disabled]}
            >
              <Text style={common.buttonText}>{submitting ? labels.submitting : pending.current ? t.tryAgain : labels.submit}</Text>
            </Pressable>
          </>
        )}
        {notice && <Text accessibilityLiveRegion="polite" style={notice === 'submitted' ? common.body : common.error}>{labels[notice]}</Text>}
        <Pressable accessibilityRole="button" disabled={submitting} onPress={refresh} style={[common.quietButton, submitting && common.disabled]}>
          <Text style={common.quietButtonText}>{labels.refresh}</Text>
        </Pressable>
      </View>
    </ScrollView>
  );
}

function ValueLine({ label, value }: { label: string; value: string }) {
  return (
    <View style={styles.row}>
      <Text style={[common.muted, styles.label]}>{label}</Text>
      <Text style={styles.value}>{value}</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  card: { backgroundColor: colors.surface, borderColor: colors.border, borderRadius: 16, borderWidth: 1, padding: 16, gap: 12 },
  heading: { color: colors.ink, fontSize: 17, fontWeight: '800' },
  row: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 12 },
  label: { flexShrink: 1 },
  value: { color: colors.ink, fontWeight: '700' },
  amounts: { borderTopWidth: 1, borderTopColor: colors.border, paddingTop: 10, gap: 8 },
  loading: { flexDirection: 'row', alignItems: 'center', gap: 10 },
  ticket: { backgroundColor: colors.background, padding: 12, borderRadius: 10, gap: 4 },
  choices: { flexDirection: 'row', flexWrap: 'wrap', gap: 8 },
  choice: { minHeight: 44, justifyContent: 'center', borderColor: colors.border, borderWidth: 1, borderRadius: 12, paddingHorizontal: 12 },
  selected: { backgroundColor: colors.pale, borderColor: colors.accent },
});
