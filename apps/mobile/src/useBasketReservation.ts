import type { Session } from '@supabase/supabase-js';
import { CheckoutError, type CheckoutRequest, type CheckoutReservation, type DeliveryAddress } from '@zooget/core';
import { randomUUID } from 'expo-crypto';
import { useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';

import { services } from './services';

export type VerifiedLocation = Pick<CheckoutRequest, 'latitude' | 'longitude'>;
type Notice = Exclude<CheckoutError['code'], 'unknown'> | 'released';
type ReservationRequest = CheckoutRequest & { deliveryAddress?: DeliveryAddress };
type Reservation = CheckoutReservation & { deliveryAddress?: DeliveryAddress };
type State =
  | { kind: 'idle'; notice?: Notice }
  | { kind: 'reserving' | 'retry'; attempt: ReservationRequest }
  | { kind: 'held'; reservation: Reservation; releaseFailed?: boolean }
  | { kind: 'releasing'; reservation: Reservation };

const idle: State = { kind: 'idle' };

export function useBasketReservation(
  session: Session | null,
  verifiedLocation: VerifiedLocation | null,
  items: CheckoutRequest['items'],
  deliveryAddress: DeliveryAddress | null,
) {
  const [record, setRecord] = useState<{ owner: string; state: State } | null>(null);
  const inFlight = useRef(false);
  const owner = session?.user.id;
  const state = record && record.owner === owner ? record.state : idle;
  const reservation = state.kind === 'held' || state.kind === 'releasing' ? state.reservation : null;
  const canCreateHold = Boolean(verifiedLocation && items.length &&
    (services.kind !== 'connected' || !services.deliveryAddressEnabled || deliveryAddress));
  const canReserve = Boolean(services.kind === 'connected' && session && (state.kind === 'retry' || canCreateHold));

  useEffect(() => {
    if (!reservation || state.kind !== 'held') return;

    const reservationId = reservation.id;
    const expiry = Date.parse(reservation.expiresAt);
    function expireIfNeeded() {
      if (Date.now() < expiry) return;
      setRecord((previous) => {
        if (!previous || previous.owner !== owner || previous.state.kind !== 'held' ||
          previous.state.reservation.id !== reservationId) return previous;
        return { owner: previous.owner, state: { kind: 'idle', notice: 'reservation_expired' } };
      });
    }

    const timer = setTimeout(expireIfNeeded, Math.max(0, expiry - Date.now()));
    const listener = AppState.addEventListener('change', (status) => {
      if (status === 'active') expireIfNeeded();
    });
    return () => {
      clearTimeout(timer);
      listener.remove();
    };
  }, [owner, reservation, state.kind]);

  async function reserve() {
    if (services.kind !== 'connected' || !session || inFlight.current) return;
    if (state.kind !== 'idle' && state.kind !== 'retry') return;

    const attempt: ReservationRequest | null = state.kind === 'retry' ? state.attempt : verifiedLocation && canCreateHold
      ? { ...verifiedLocation, items, requestId: randomUUID(), ...(deliveryAddress ? { deliveryAddress } : {}) }
      : null;
    if (!attempt) return;

    const owner = session.user.id;
    inFlight.current = true;
    setRecord({ owner, state: { kind: 'reserving', attempt } });
    try {
      const reservation = attempt.deliveryAddress
        ? await services.storefront.reserveCheckoutWithAddress({ ...attempt, deliveryAddress: attempt.deliveryAddress }, session.access_token)
        : await services.storefront.reserveCheckout(attempt, session.access_token);
      setRecord({ owner, state: { kind: 'held', reservation } });
    } catch (error) {
      if (error instanceof CheckoutError && error.code !== 'unknown') {
        setRecord({ owner, state: { kind: 'idle', notice: error.code } });
      } else {
        setRecord({ owner, state: { kind: 'retry', attempt } });
      }
    } finally {
      inFlight.current = false;
    }
  }

  async function release() {
    if (services.kind !== 'connected' || !session || state.kind !== 'held' || inFlight.current) return;

    const owner = session.user.id;
    const reservation = state.reservation;
    if (Date.parse(reservation.expiresAt) <= Date.now()) {
      setRecord({ owner, state: { kind: 'idle', notice: 'reservation_expired' } });
      return;
    }

    inFlight.current = true;
    setRecord({ owner, state: { kind: 'releasing', reservation } });
    try {
      const released = await services.storefront.releaseCheckout(reservation.id, session.access_token);
      setRecord({ owner, state: { kind: 'idle', notice: released ? 'released' : 'reservation_expired' } });
    } catch {
      setRecord({ owner, state: { kind: 'held', reservation, releaseFailed: true } });
    } finally {
      inFlight.current = false;
    }
  }

  function complete(reservationId: string) {
    setRecord((previous) => {
      if (!previous || previous.owner !== owner) return previous;
      if (previous.state.kind === 'idle' ||
          (previous.state.kind === 'held' && previous.state.reservation.id === reservationId)) {
        return { owner: previous.owner, state: idle };
      }
      return previous;
    });
  }

  return { state, reservation, locked: state.kind !== 'idle', canReserve, reserve, release, complete };
}
