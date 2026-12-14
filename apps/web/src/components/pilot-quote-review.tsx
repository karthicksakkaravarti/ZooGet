import { useEffect, useRef, useState } from "react";
import {
  CheckoutQuoteError, formatPrice, pilotCheckoutQuoteCopy, quoteAcceptanceMatchesOffer, quoteMatchesActiveReservation,
  type CheckoutQuote, type CheckoutReservationWithAddress, type Language, type createStorefrontClient
} from "@zooget/core";

type QuoteReview =
  | { status: "idle" | "loading" | "expired" }
  | { status: "ready" | "accepting"; offer: CheckoutQuote }
  | { status: "error"; offer?: CheckoutQuote };

export function PilotQuoteReview({ reservation, client, accessToken, language, isCurrent, lockCheckout, onAccepted }: {
  reservation: CheckoutReservationWithAddress;
  client: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  isCurrent: () => boolean;
  lockCheckout: () => (() => void) | undefined;
  onAccepted?: (quote: CheckoutQuote) => void;
}) {
  const [review, setReview] = useState<QuoteReview>({ status: "idle" });
  const operation = useRef<(() => void) | undefined>(undefined);
  const labels = pilotCheckoutQuoteCopy[language];
  const offer = "offer" in review ? review.offer : undefined;
  const busy = review.status === "loading" || review.status === "accepting";

  useEffect(() => () => operation.current?.(), []);

  async function reviewTotal(toAccept?: CheckoutQuote) {
    if (operation.current || !isCurrent() || (toAccept && !quoteMatchesActiveReservation(toAccept, reservation))) return;
    const unlock = lockCheckout();
    if (!unlock) return;
    const finish = () => {
      if (operation.current !== finish) return;
      operation.current = undefined;
      unlock();
    };
    operation.current = finish;
    setReview(toAccept ? { status: "accepting", offer: toAccept } : { status: "loading" });

    try {
      const result = toAccept
        ? await client.acceptCheckoutQuote(reservation.id, toAccept.quoteId, accessToken)
        : await client.getCheckoutQuote(reservation.id, accessToken);
      if (operation.current !== finish || !isCurrent()) return;
      if (!quoteMatchesActiveReservation(result, reservation) || (toAccept && !quoteAcceptanceMatchesOffer(toAccept, result))) {
        throw new CheckoutQuoteError("quote_mismatch");
      }
      setReview({ status: "ready", offer: result });
      if (result.acceptedAt !== null) onAccepted?.(result);
    } catch (error) {
      if (operation.current !== finish || !isCurrent()) return;
      const code = error instanceof CheckoutQuoteError ? error.code : "unknown";
      setReview(code === "reservation_expired" ? { status: "expired" }
        : { status: "error", offer: code === "unknown" ? toAccept : undefined });
    } finally {
      finish();
    }
  }

  return <section className="payment-actions pilot-quote" aria-labelledby="pilot-quote-heading" aria-busy={busy}>
    <h3 id="pilot-quote-heading">{labels.title}</h3>
    {offer && <dl className="pilot-quote-lines">
      <div><dt>{labels.merchandise}</dt><dd>{formatPrice(offer.merchandisePaise, language)}</dd></div>
      <div><dt>{labels.deliveryFee}</dt><dd>{formatPrice(offer.deliveryFeePaise, language)}</dd></div>
      <div><dt>{labels.additionalTax}</dt><dd>{formatPrice(offer.additionalTaxPaise, language)}</dd></div>
      <div className="pilot-quote-included"><dt>{labels.includedTax}</dt><dd>{formatPrice(offer.includedTaxPaise, language)}</dd></div>
      <div className="pilot-quote-total"><dt>{labels.total}</dt><dd>{formatPrice(offer.payablePaise, language)}</dd></div>
    </dl>}
    {offer?.fullCancellationBeforePicking && <p>{labels.cancellationTerms}</p>}
    {busy && <p role="status">{review.status === "loading" ? labels.loading : labels.accepting}</p>}
    {review.status === "expired" && <p className="error" role="alert">{labels.expired}</p>}
    {review.status === "idle" && <button type="button" className="primary" onClick={() => void reviewTotal()}>{labels.load}</button>}
    {review.status === "error" && <>
      <p className="error" role="alert">{labels.error}</p>
      <button type="button" className="quiet" onClick={() => void reviewTotal(offer)}>{labels.retry}</button>
    </>}
    {review.status === "ready" && (review.offer.acceptedAt
      ? <p role="status">{labels.accepted}</p>
      : <button type="button" className="primary" onClick={() => void reviewTotal(review.offer)}>{labels.accept}</button>)}
    {!onAccepted && <p className="pilot-quote-unavailable">{labels.unavailable}</p>}
  </section>;
}
