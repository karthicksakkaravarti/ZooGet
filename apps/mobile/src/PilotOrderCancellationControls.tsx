import { formatPrice, type createStorefrontClient, type Language, type PilotCancellationOrderWithAddress } from '@zooget/core';
import { useEffect, useRef, useState } from 'react';
import { Alert, Pressable, Text, View } from 'react-native';

import { common } from './theme';

const copy = {
  en: {
    cancel: 'Cancel order', confirm: 'Cancel this order?', keep: 'Keep order',
    note: (amount: string) => `If picking has yet to start, ZooGet will request a refund of ${amount} to your original payment method.`,
    amount: 'Refund amount', check: 'Check refund status', resume: 'Continue refund',
    working: 'Checking your order…', retry: 'Refresh your order to confirm the latest status.',
    states: { pending: 'Refund pending', processed: 'Refund processed', failed: 'Refund needs review', needs_review: 'Refund needs review' },
  },
  ta: {
    cancel: 'ஆர்டரை ரத்து செய்', confirm: 'இந்த ஆர்டரை ரத்து செய்யவா?', keep: 'ஆர்டரை வைத்திரு',
    note: (amount: string) => `பொருட்களை எடுக்கத் தொடங்கவில்லை என்றால் ${amount} அசல் கட்டண முறைக்குத் திருப்பிக் கோரப்படும்.`,
    amount: 'திருப்பித் தரும் தொகை', check: 'திருப்புத் தொகை நிலையைப் பார்', resume: 'திருப்புத் தொகையைத் தொடர்',
    working: 'ஆர்டரின் நிலை சரிபார்க்கப்படுகிறது…', retry: 'சமீபத்திய நிலையைக் காண ஆர்டரைப் புதுப்பிக்கவும்.',
    states: {
      pending: 'திருப்புத் தொகை நிலுவையில் உள்ளது', processed: 'தொகை திருப்பித் தரப்பட்டது',
      failed: 'திருப்புத் தொகையை ஆய்வு செய்ய வேண்டும்', needs_review: 'திருப்புத் தொகையை ஆய்வு செய்ய வேண்டும்',
    },
  },
};

export function PilotOrderCancellationControls({ order, storefront, accessToken, language, refresh }: {
  order: PilotCancellationOrderWithAddress;
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  refresh: () => void;
}) {
  const t = copy[language];
  const [busy, setBusy] = useState(false);
  const [uncertain, setUncertain] = useState(false);
  const running = useRef(false);
  const scope = useRef(0);
  useEffect(() => () => { scope.current += 1; }, [order.id, accessToken]);
  const fullRefundAmount = order.fullRefundAmountPaise;
  const canCancel = order.canCancel && fullRefundAmount !== null;
  const pending = order.refundStatus === 'pending';
  const canCheck = pending || order.refundStatus === 'needs_review';

  async function request(action: 'cancel' | 'status') {
    if (running.current || (action === 'cancel' ? !canCancel && !pending : !canCheck)) return;
    running.current = true;
    const currentScope = scope.current;
    setBusy(true);
    setUncertain(false);
    try {
      const refund = action === 'cancel'
        ? await storefront.cancelPilotOrder(order.id, accessToken)
        : await storefront.getPilotOrderCancellationStatus(order.id, accessToken);
      if (refund.refundAmountPaise !== (order.refundAmountPaise ?? fullRefundAmount)) {
        throw new Error('Refund amount differs from this order');
      }
    } catch {
      if (scope.current === currentScope) setUncertain(true);
    } finally {
      running.current = false;
      if (scope.current === currentScope) {
        setBusy(false);
        refresh();
      }
    }
  }

  function confirm(amount: number) {
    const currentScope = scope.current;
    Alert.alert(t.confirm, t.note(formatPrice(amount, language)), [
      { text: t.keep, style: 'cancel' },
      { text: t.cancel, style: 'destructive', onPress: () => {
        if (scope.current === currentScope) void request('cancel');
      } },
    ]);
  }

  if (!canCancel && !order.refundStatus && !uncertain) return null;
  return (
    <View style={{ gap: 8 }}>
      {order.refundStatus && <Text style={common.body}>{t.states[order.refundStatus]}</Text>}
      {order.refundAmountPaise !== null &&
        <Text style={common.muted}>{t.amount} {formatPrice(order.refundAmountPaise, language)}</Text>}
      {busy && <Text accessibilityLiveRegion="polite" style={common.muted}>{t.working}</Text>}
      {uncertain && <Text accessibilityRole="alert" style={common.error}>{t.retry}</Text>}
      {canCancel && (
        <CancellationButton title={t.cancel} disabled={busy} onPress={() => confirm(fullRefundAmount)} />
      )}
      {canCheck && (
        <CancellationButton title={t.check} disabled={busy} onPress={() => void request('status')} />
      )}
      {pending && (
        <CancellationButton title={t.resume} disabled={busy} onPress={() => void request('cancel')} />
      )}
    </View>
  );
}

function CancellationButton({ title, disabled, onPress }: { title: string; disabled: boolean; onPress: () => void }) {
  return <Pressable accessibilityRole="button" disabled={disabled} onPress={onPress}
    style={[common.quietButton, disabled && common.disabled]}>
    <Text style={common.quietButtonText}>{title}</Text>
  </Pressable>;
}
