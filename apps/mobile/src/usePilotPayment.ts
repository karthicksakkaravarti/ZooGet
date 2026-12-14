import AsyncStorage from '@react-native-async-storage/async-storage';
import type { Session } from '@supabase/supabase-js';
import { CheckoutPaymentError, quoteMatchesActiveReservation, type CheckoutQuote, type CheckoutReservation, type Language } from '@zooget/core';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';

import {
  archiveExpiredPilotPayment, createPendingPilotPayment, mayClearUnboundPilotPayment, pilotPaymentJournalKey,
  readPilotPaymentJournal, removePilotPayment, runSavedPilotPayment, type PendingPilotPayment, type PilotPaymentJournal,
} from './pilotPaymentJournal';
import { openRazorpayPilotCheckout, razorpayPilotCheckoutAvailable } from './razorpayPilotCheckout';
import { services } from './services';

type PaymentState =
  | { kind: 'idle' | 'loading' | 'working' | 'pending' | 'noAttempt' | 'unavailable' | 'refund_required' }
  | { kind: 'storageError'; reading: boolean }
  | { kind: 'confirmed'; orderId: string };

const emptyJournal: PilotPaymentJournal = { current: null, earlier: [] };

export function usePilotPayment(
  session: Session | null,
  reservation: CheckoutReservation | null,
  quote: CheckoutQuote | null,
  language: Language,
  onRecovered: (quantities: PendingPilotPayment['quantities']) => void,
  onSettled: (attempt: PendingPilotPayment, confirmed: boolean) => void,
) {
  const project = services.kind === 'connected' ? services.pilotRazorpayProjectUrl : null;
  const owner = session?.user.id;
  const key = project && owner ? pilotPaymentJournalKey(project, owner) : null;
  const [state, setState] = useState<PaymentState>({ kind: key ? 'loading' : 'idle' });
  const [journal, setJournal] = useState(emptyJournal);
  const [earlierResult, setEarlierResult] = useState<{ reservationId: string; state: PaymentState } | null>(null);
  const [readAttempt, setReadAttempt] = useState(0);
  const [, setClock] = useState(Date.now);
  const saved = useRef(emptyJournal);
  const storageScope = useRef<symbol | null>(null);
  const operation = useRef<symbol | null>(null);
  const settledId = useRef<string | null>(null);
  const releasedOffer = useRef<CheckoutQuote | null>(null);
  const latest = useRef({ session, reservation, quote, onSettled });

  useLayoutEffect(() => {
    latest.current = { session, reservation, quote, onSettled };
  }, [session, reservation, quote, onSettled]);

  useLayoutEffect(() => {
    if (!key || !project || !owner) return;
    const scope = Symbol();
    storageScope.current = scope;
    setState({ kind: 'loading' });
    AsyncStorage.getItem(key).then((raw) => {
      if (storageScope.current !== scope) return;
      const recovered = readPilotPaymentJournal(raw, project, owner);
      saved.current = recovered;
      setJournal(recovered);
      if (recovered.current) onRecovered(recovered.current.quantities);
      setState({ kind: recovered.current ? 'pending' : 'idle' });
    }).catch(() => {
      if (storageScope.current === scope) setState({ kind: 'storageError', reading: true });
    });
    return () => { storageScope.current = null; };
  }, [key, project, owner, onRecovered, readAttempt]);

  const pending = journal.current;
  const expiresAt = pending?.expiresAt ?? reservation?.expiresAt;
  useEffect(() => {
    if (!project || !expiresAt) return;
    const remaining = Date.parse(expiresAt) - Date.now();
    if (remaining <= 0) return;
    const refresh = () => setClock(Date.now());
    const timer = setTimeout(refresh, remaining);
    const foreground = AppState.addEventListener('change', (status) => { if (status === 'active') refresh(); });
    return () => { clearTimeout(timer); foreground.remove(); };
  }, [expiresAt, project]);

  const configured = Boolean(project);
  const nativeAvailable = configured && razorpayPilotCheckoutAvailable();
  const working = state.kind === 'working' || state.kind === 'loading' || earlierResult?.state.kind === 'working';
  const needsRead = state.kind === 'storageError' && state.reading;
  const expired = Boolean(expiresAt && Date.parse(expiresAt) <= Date.now());
  const canStart = nativeAvailable && !working && !needsRead && !expired && (pending !== null ||
    Boolean(reservation && quote && quote.acceptedAt !== null && quoteMatchesActiveReservation(quote, reservation)));
  const canCheck = pending !== null && !working && !needsRead;

  async function run(action: 'start' | 'status' | 'archive', earlierReservationId?: string) {
    const scope = storageScope.current;
    if (!project || !key || !owner || services.kind !== 'connected' || !scope || operation.current || needsRead || working) return;
    const journalKey = key;
    const storefront = services.storefront;
    const initial = saved.current;
    const previous = earlierReservationId
      ? initial.earlier.find(({ id }) => id === earlierReservationId) : initial.current;
    let attempt = previous;
    if (!attempt) {
      const { reservation: hold, quote: accepted } = latest.current;
      if (action !== 'start' || !hold || !accepted || accepted === releasedOffer.current || hold.id === settledId.current ||
          initial.earlier.some(({ id }) => id === hold.id)) return;
      try {
        attempt = createPendingPilotPayment(project, owner, hold, accepted);
      } catch {
        setState({ kind: 'unavailable' });
        return;
      }
    }
    if (action === 'start' && (!nativeAvailable || Date.parse(attempt.expiresAt) <= Date.now())) return;
    const checkedAfterExpiry = action === 'status' && Date.parse(attempt.expiresAt) <= Date.now();

    const request = Symbol();
    operation.current = request;
    const isCurrent = () => storageScope.current === scope && operation.current === request;
    const accessToken = () => {
      const current = latest.current.session;
      return isCurrent() && current?.user.id === owner && current.expires_at && current.expires_at * 1_000 > Date.now()
        ? current.access_token : null;
    };
    function updateStatus(update: (previousState: PaymentState) => PaymentState) {
      if (earlierReservationId) {
        setEarlierResult((result) => ({
          reservationId: earlierReservationId,
          state: update(result?.reservationId === earlierReservationId ? result.state : { kind: 'idle' }),
        }));
      } else {
        setState(update);
      }
    }
    async function persist(next: PilotPaymentJournal) {
      if (!isCurrent()) return false;
      try {
        if (next.current || next.earlier.length) await AsyncStorage.setItem(journalKey, JSON.stringify(next));
        else await AsyncStorage.removeItem(journalKey);
      } catch {
        if (isCurrent()) updateStatus(() => ({ kind: 'storageError', reading: false }));
        return false;
      }
      if (!isCurrent()) return false;
      saved.current = next;
      setJournal(next);
      return true;
    }

    updateStatus(() => ({ kind: 'working' }));
    try {
      if (action === 'archive') {
        const next = archiveExpiredPilotPayment(initial);
        if (next && await persist(next)) {
          latest.current.onSettled(attempt, false);
          updateStatus(() => ({ kind: 'idle' }));
        }
        return;
      }
      if (!accessToken() || (!previous && !await persist({ ...initial, current: attempt }))) return;
      const payment = await runSavedPilotPayment(action, attempt, {
        storefront,
        accessToken,
        saveBinding: (current) => persist({ ...saved.current, current }),
        present: (bound, started) => openRazorpayPilotCheckout(bound, started, language),
      });
      if (!payment || !isCurrent() || payment.status === 'pending') return;
      if (!await persist(removePilotPayment(saved.current, attempt.id))) return;
      if (!earlierReservationId) {
        settledId.current = attempt.id;
        latest.current.onSettled(attempt, payment.status === 'confirmed');
      }
      const orderId = payment.orderId;
      updateStatus(() => payment.status === 'confirmed' && orderId
        ? { kind: 'confirmed', orderId } : { kind: 'refund_required' });
    } catch (error) {
      if (!isCurrent()) return;
      const unbound = earlierReservationId
        ? saved.current.earlier.find(({ id }) => id === earlierReservationId) : saved.current.current;
      const reportedNoAttempt = checkedAfterExpiry && error instanceof CheckoutPaymentError &&
        error.code === 'reservation_expired' && error.httpStatus === 404;
      if (unbound && mayClearUnboundPilotPayment(unbound, reportedNoAttempt) &&
          await persist(removePilotPayment(saved.current, unbound.id))) {
        if (!earlierReservationId) {
          settledId.current = unbound.id;
          latest.current.onSettled(unbound, false);
        }
        updateStatus(() => ({ kind: 'noAttempt' }));
      }
    } finally {
      if (isCurrent()) {
        updateStatus((current) => current.kind === 'working'
          ? { kind: earlierReservationId || saved.current.current ? 'pending' : 'idle' } : current);
      }
      if (operation.current === request) operation.current = null;
    }
  }

  return {
    configured, nativeAvailable, state, pending, working, needsRead, expired, canStart, canCheck,
    earlier: journal.earlier, earlierResult,
    locked: working || needsRead || pending !== null,
    mayRelease: () => !operation.current && !saved.current.current && !needsRead && !working,
    blockReleasedOffer: () => { releasedOffer.current = latest.current.quote; },
    start: () => { if (canStart) void run('start'); },
    check: () => { if (canCheck) void run('status'); },
    archive: () => { if (canCheck && expired) void run('archive'); },
    checkEarlier: (reservationId: string) => { void run('status', reservationId); },
    retryRead: () => { if (needsRead) setReadAttempt((count) => count + 1); },
    resetResult: () => { if (!saved.current.current && !operation.current && !needsRead && !working) setState({ kind: 'idle' }); },
  };
}
