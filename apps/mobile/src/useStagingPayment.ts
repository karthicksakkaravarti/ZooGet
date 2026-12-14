import AsyncStorage from '@react-native-async-storage/async-storage';
import type { Session } from '@supabase/supabase-js';
import { CheckoutPaymentError, type CheckoutPayment, type CheckoutReservation, type Language } from '@zooget/core';
import { useEffect, useRef, useState } from 'react';

import { createPendingPayment, paymentJournalKey, readPendingPayment, verifyTestPayment, type PendingTestPayment } from './paymentJournal';
import { openRazorpayTestCheckout, razorpayTestCheckoutAvailable } from './razorpayTestCheckout';
import { services } from './services';

type PaymentState =
  | { kind: 'idle' | 'loading' | 'working' | 'pending' | 'expired' | 'unavailable' | 'refund_required' }
  | { kind: 'storageError'; reading: boolean }
  | { kind: 'confirmed'; orderId: string };

export function useStagingPayment(
  session: Session | null,
  reservation: CheckoutReservation | null,
  language: Language,
  onRecovered: (quantities: PendingTestPayment['quantities']) => void,
  onSettled: (attempt: PendingTestPayment, confirmed: boolean) => void,
) {
  const configured = services.kind === 'connected' && services.stagingRazorpayCheckoutEnabled;
  const key = configured && session ? paymentJournalKey(session.user.id) : null;
  const [state, setState] = useState<PaymentState>({ kind: key ? 'loading' : 'idle' });
  const [pending, setPending] = useState<PendingTestPayment | null>(null);
  const [readAttempt, setReadAttempt] = useState(0);
  const saved = useRef<PendingTestPayment | null>(null);
  const currentScope = useRef<symbol | null>(null);
  const running = useRef(false);

  useEffect(() => {
    if (!key) return;
    const scope = Symbol();
    currentScope.current = scope;
    setState({ kind: 'loading' });
    AsyncStorage.getItem(key).then((raw) => {
      if (currentScope.current !== scope) return;
      const recovered = readPendingPayment(raw);
      saved.current = recovered;
      setPending(recovered);
      if (recovered) onRecovered(recovered.quantities);
      setState({ kind: recovered ? 'pending' : 'idle' });
    }).catch(() => {
      if (currentScope.current === scope) setState({ kind: 'storageError', reading: true });
    });
    return () => { currentScope.current = null; };
  }, [key, onRecovered, readAttempt]);

  const working = state.kind === 'loading' || state.kind === 'working';
  const needsRead = state.kind === 'storageError' && state.reading;
  const payable = pending ?? reservation;
  const nativeAvailable = configured && razorpayTestCheckoutAvailable();
  const canStart = nativeAvailable && !working && !needsRead && state.kind !== 'expired' &&
    Boolean(payable && payable.subtotalPaise >= 100 && Date.parse(payable.expiresAt) > Date.now());
  const canCheck = Boolean(pending && !working);

  async function persist(scope: symbol, next: PendingTestPayment | null) {
    if (!key || currentScope.current !== scope) return false;
    try {
      if (next) await AsyncStorage.setItem(key, JSON.stringify(next));
      else await AsyncStorage.removeItem(key);
    } catch {
      if (currentScope.current === scope) setState({ kind: 'storageError', reading: false });
      return false;
    }
    if (currentScope.current !== scope) return false;
    saved.current = next;
    setPending(next);
    return true;
  }

  async function finish(scope: symbol, attempt: PendingTestPayment, payment: CheckoutPayment, checked: boolean) {
    if (currentScope.current !== scope) return;
    if (payment.status === 'pending') {
      setState({ kind: checked && Date.parse(attempt.expiresAt) <= Date.now() ? 'expired' : 'pending' });
      return;
    }
    if (!await persist(scope, null)) return;
    const orderId = payment.status === 'confirmed' ? payment.orderId : null;
    onSettled(attempt, orderId !== null);
    if (orderId !== null) setState({ kind: 'confirmed', orderId });
    else setState({ kind: 'refund_required' });
  }

  async function run(action: 'start' | 'check' | 'discard') {
    if (services.kind !== 'connected' || !session || !key || running.current) return;
    const scope = currentScope.current;
    if (!scope) return;
    const previous = saved.current;
    const attempt = previous ?? (action === 'start' && reservation ? createPendingPayment(reservation) : null);
    if (!attempt) return;
    if (action === 'start' && Date.parse(attempt.expiresAt) <= Date.now()) {
      if (previous) setState({ kind: 'pending' });
      return;
    }
    running.current = true;
    setState({ kind: 'working' });
    let activeAttempt = attempt;
    try {
      if (action === 'discard') {
        if (await persist(scope, null)) {
          onSettled(attempt, false);
          setState({ kind: 'idle' });
        }
        return;
      }
      if (!previous && !await persist(scope, attempt)) return;
      const { storefront } = services;
      const token = session.access_token;
      if (action === 'check') {
        const status = verifyTestPayment(attempt, await storefront.getPaymentStatus(attempt.id, token));
        await finish(scope, attempt, status, true);
        return;
      }
      const started = verifyTestPayment(attempt, await storefront.startPayment(attempt.id, token));
      const gateway = started.gateway;
      if (started.status !== 'pending' || !gateway || Date.parse(attempt.expiresAt) <= Date.now()) {
        await finish(scope, attempt, started, false);
        return;
      }
      activeAttempt = { ...attempt, providerOrderId: gateway.orderId };
      if (!await persist(scope, activeAttempt)) return;
      const confirmation = await openRazorpayTestCheckout(activeAttempt, started, language);
      if (currentScope.current !== scope) return;
      const status = verifyTestPayment(activeAttempt, await storefront.confirmPayment(confirmation, token));
      await finish(scope, activeAttempt, status, false);
    } catch (error) {
      if (currentScope.current !== scope) return;
      if (error instanceof CheckoutPaymentError && activeAttempt.providerOrderId === null &&
          (error.code === 'forbidden' || error.code === 'payment_disabled' || error.code === 'reservation_expired')) {
        if (error.code === 'reservation_expired') {
          setState({ kind: action === 'start' || Date.parse(attempt.expiresAt) <= Date.now() ? 'expired' : 'pending' });
        }
        else if (await persist(scope, null)) setState({ kind: 'unavailable' });
      } else {
        setState({ kind: 'pending' });
      }
    } finally {
      running.current = false;
    }
  }

  return {
    configured, nativeAvailable, state, pending, working, needsRead, canStart, canCheck,
    locked: working || needsRead || pending !== null,
    mayRelease: () => !running.current && !saved.current && !needsRead && !working,
    start: () => canStart && void run('start'),
    check: () => canCheck && void run('check'),
    discard: () => state.kind === 'expired' && void run('discard'),
    retryRead: () => needsRead && setReadAttempt((count) => count + 1),
    resetResult: () => { if (!saved.current && !running.current && !needsRead) setState({ kind: 'idle' }); },
  };
}
