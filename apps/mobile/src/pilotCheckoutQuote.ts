import {
  CheckoutQuoteError, quoteAcceptanceMatchesOffer, quoteMatchesActiveReservation,
  type CheckoutQuote, type CheckoutReservation, type createStorefrontClient,
} from '@zooget/core';

type QuoteClient = Pick<ReturnType<typeof createStorefrontClient>, 'getCheckoutQuote' | 'acceptCheckoutQuote'>;
type HeldReservation = Pick<CheckoutReservation, 'id' | 'subtotalPaise' | 'expiresAt'>;

export async function requestPilotCheckoutQuote(
  client: QuoteClient,
  reservation: HeldReservation,
  accessToken: string,
  isCurrent: () => boolean,
  offer?: CheckoutQuote,
) {
  if (!isCurrent()) return null;
  if (offer && (offer.acceptedAt !== null || !quoteMatchesActiveReservation(offer, reservation))) {
    throw new CheckoutQuoteError('unknown');
  }

  const quote = offer
    ? await client.acceptCheckoutQuote(reservation.id, offer.quoteId, accessToken)
    : await client.getCheckoutQuote(reservation.id, accessToken);
  if (!isCurrent()) return null;
  if (!quoteMatchesActiveReservation(quote, reservation) || (offer && !quoteAcceptanceMatchesOffer(offer, quote))) {
    throw new CheckoutQuoteError('unknown');
  }
  return quote;
}
