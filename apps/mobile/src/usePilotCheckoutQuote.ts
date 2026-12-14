import type { Session } from '@supabase/supabase-js';
import { CheckoutQuoteError, type CheckoutQuote, type CheckoutReservation, type DeliveryAddress } from '@zooget/core';
import { useLayoutEffect, useMemo, useRef, useState } from 'react';

import { requestPilotCheckoutQuote } from './pilotCheckoutQuote';
import { services } from './services';

type Scope = { owner: string; reservation: Pick<CheckoutReservation, 'id' | 'subtotalPaise' | 'expiresAt'> };
type State =
  | { kind: 'idle' | 'loading' | 'loadError' | 'expired' }
  | { kind: 'ready' | 'accepting' | 'acceptError'; quote: CheckoutQuote };
type Release = () => Promise<void>;

const idle: State = { kind: 'idle' };

export function usePilotCheckoutQuote(
  session: Session | null,
  reservation: (CheckoutReservation & { deliveryAddress?: DeliveryAddress }) | null,
) {
  const client = services.kind === 'connected' && services.pilotCheckoutQuoteEnabled ? services.storefront : null;
  const owner = session?.user.id;
  const scope = useMemo<Scope | null>(() => {
    if (!client || !owner || !reservation?.deliveryAddress) return null;
    const { id, subtotalPaise, expiresAt } = reservation;
    return { owner, reservation: { id, subtotalPaise, expiresAt } };
  }, [client, owner, reservation]);
  const [record, setRecord] = useState<{ scope: Scope; state: State } | null>(null);
  const active = useRef<{ scope: Scope; session: Session } | null>(null);
  const operation = useRef<{ scope: Scope } | null>(null);
  const releasing = useRef<Scope | null>(null);
  const state: State = scope && Date.now() >= Date.parse(scope.reservation.expiresAt)
    ? { kind: 'expired' }
    : record?.scope === scope ? record.state : idle;

  useLayoutEffect(() => {
    active.current = scope && session ? { scope, session } : null;
    return () => { active.current = null; };
  }, [scope, session]);

  async function run(offer?: CheckoutQuote) {
    if (!client || !scope || operation.current?.scope === scope || releasing.current === scope) return;
    const initial = active.current;
    if (initial?.scope !== scope) return;
    const request = { scope };
    const isCurrent = () => {
      const latest = active.current;
      const now = Date.now();
      return operation.current === request && latest?.scope === scope && latest.session.user.id === scope.owner &&
        Boolean(latest.session.expires_at && now < latest.session.expires_at * 1_000) &&
        now < Date.parse(scope.reservation.expiresAt);
    };

    operation.current = request;
    try {
      if (!isCurrent()) return;
      setRecord({ scope, state: offer ? { kind: 'accepting', quote: offer } : { kind: 'loading' } });
      const quote = await requestPilotCheckoutQuote(client, scope.reservation, initial.session.access_token, isCurrent, offer);
      if (quote && isCurrent()) setRecord({ scope, state: { kind: 'ready', quote } });
    } catch (error) {
      if (!isCurrent()) return;
      const next: State = error instanceof CheckoutQuoteError && error.code === 'reservation_expired'
        ? { kind: 'expired' }
        : offer ? { kind: 'acceptError', quote: offer } : { kind: 'loadError' };
      setRecord({ scope, state: next });
    } finally {
      if (operation.current === request) operation.current = null;
    }
  }

  async function releaseHold(release: Release) {
    if (!scope || active.current?.scope !== scope || releasing.current === scope) return;
    releasing.current = scope;
    operation.current = null;
    setRecord(null);
    try {
      await release();
    } finally {
      if (releasing.current === scope) releasing.current = null;
    }
  }

  return scope ? {
    state,
    load: () => {
      if (state.kind === 'idle' || state.kind === 'loadError') void run();
    },
    accept: () => {
      if ((state.kind === 'ready' || state.kind === 'acceptError') && state.quote.acceptedAt === null) void run(state.quote);
    },
    releaseHold,
  } : null;
}
