import { formatPrice, pilotCheckoutQuoteCopy, type Language } from '@zooget/core';
import { Pressable, StyleSheet, Text, View } from 'react-native';

import { colors, common } from './theme';
import type { usePilotCheckoutQuote } from './usePilotCheckoutQuote';

export function PilotCheckoutQuotePanel({ checkoutQuote, language, paymentConfigured = false }: {
  checkoutQuote: NonNullable<ReturnType<typeof usePilotCheckoutQuote>>;
  language: Language;
  paymentConfigured?: boolean;
}) {
  const t = pilotCheckoutQuoteCopy[language];
  const { state, load, accept } = checkoutQuote;
  const quote = 'quote' in state ? state.quote : null;
  const accepted = quote !== null && quote.acceptedAt !== null;
  const busy = state.kind === 'loading' || state.kind === 'accepting';
  const retry = state.kind === 'loadError' || state.kind === 'acceptError';
  const action = quote ? t[busy ? 'accepting' : 'accept'] : t[busy ? 'loading' : 'load'];

  return (
    <View style={styles.panel}>
      <Text accessibilityRole="header" style={styles.heading}>{t.title}</Text>
      {quote && (
        <View style={styles.breakdown}>
          <QuoteAmount language={language} label={t.merchandise} paise={quote.merchandisePaise} />
          <QuoteAmount language={language} label={t.deliveryFee} paise={quote.deliveryFeePaise} />
          <QuoteAmount language={language} label={t.additionalTax} paise={quote.additionalTaxPaise} />
          <QuoteAmount language={language} label={t.includedTax} paise={quote.includedTaxPaise} muted />
          <View testID="pilot-quote-total" style={styles.total}>
            <Text style={styles.totalLabel}>{t.total}</Text>
            <Text style={styles.totalAmount}>{formatPrice(quote.payablePaise, language)}</Text>
          </View>
        </View>
      )}
      {quote?.fullCancellationBeforePicking && <Text style={common.muted}>{t.cancellationTerms}</Text>}
      {retry && <Text accessibilityRole="alert" style={common.error}>{t.error}</Text>}
      {accepted ? (
        <Text testID="pilot-quote-accepted" accessibilityLiveRegion="polite" style={styles.accepted}>{t.accepted}</Text>
      ) : state.kind === 'expired' ? (
        <Text accessibilityRole="alert" style={common.error}>{t.expired}</Text>
      ) : (
        <Pressable
          testID={quote ? 'pilot-quote-accept' : 'pilot-quote-load'}
          accessibilityRole="button"
          accessibilityState={{ busy, disabled: busy }}
          disabled={busy}
          onPress={quote ? accept : load}
          style={[common.button, busy && common.disabled]}
        >
          <Text style={common.buttonText}>{retry ? t.retry : action}</Text>
        </Pressable>
      )}
      {!paymentConfigured && <Text style={common.muted}>{t.unavailable}</Text>}
    </View>
  );
}

function QuoteAmount({ language, label, paise, muted }: {
  language: Language;
  label: string;
  paise: number;
  muted?: boolean;
}) {
  return (
    <View style={styles.row}>
      <Text style={[styles.label, muted && common.muted]}>{label}</Text>
      <Text style={[styles.amount, muted && common.muted]}>{formatPrice(paise, language)}</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  panel: { gap: 14, padding: 16, borderWidth: 1, borderColor: colors.border, borderRadius: 18, backgroundColor: colors.surface },
  heading: { color: colors.ink, fontWeight: '800', fontSize: 18 },
  breakdown: { gap: 8 },
  row: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', alignItems: 'baseline', columnGap: 12 },
  label: { fontSize: 15, color: colors.ink, flexShrink: 1 },
  amount: { color: colors.ink, fontSize: 15, fontWeight: '700', fontVariant: ['tabular-nums'] },
  total: {
    flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', alignItems: 'baseline', gap: 8,
    marginTop: 4, paddingTop: 12, borderTopWidth: 1, borderTopColor: colors.border,
  },
  totalLabel: { color: colors.ink, fontSize: 16, fontWeight: '800', flexShrink: 1 },
  totalAmount: { color: colors.ink, fontSize: 20, fontWeight: '800', fontVariant: ['tabular-nums'] },
  accepted: { color: colors.ink, fontWeight: '800', backgroundColor: colors.pale, padding: 12, borderRadius: 10 },
});
