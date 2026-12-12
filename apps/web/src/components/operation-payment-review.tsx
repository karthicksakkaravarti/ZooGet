"use client";

import { useEffect, useRef, useState } from "react";
import { CaptureRefundError, formatPrice, type CaptureReview, type createStorefrontClient, type Language } from "@zooget/core";

export const paymentReviewCopy = {
  en: {
    title: "Payment review", refresh: "Refresh", loading: "Loading payments…", empty: "No captured test payments to review.",
    loadError: "Payment review could not be loaded.", amount: "Captured amount", refund: "Review test refund",
    check: "Check refund status", submit: "Submit full test refund", back: "Back", working: "Checking test refund…",
    order: "Related order", disabled: "Staging payment refunds are unavailable.",
    uncertain: "The refund could not be checked. Refresh and retry the same case.",
    statuses: { needs_review: "Needs refund review", pending: "Test refund pending", processed: "Test refund processed", failed: "Test refund failed" }
  },
  ta: {
    title: "கட்டண ஆய்வு", refresh: "புதுப்பிக்கவும்", loading: "கட்டணங்கள் ஏற்றப்படுகின்றன…", empty: "ஆய்வுக்கான சோதனைக் கட்டணங்கள் இல்லை.",
    loadError: "கட்டண ஆய்வை ஏற்ற முடியவில்லை.", amount: "பெறப்பட்ட தொகை", refund: "சோதனைத் திருப்புத் தொகையை ஆய்வு செய்",
    check: "திருப்புத் தொகையின் நிலையைப் பார்", submit: "முழுச் சோதனைத் தொகையைத் திருப்பு", back: "பின்செல்",
    working: "சோதனைத் திருப்புத் தொகை சரிபார்க்கப்படுகிறது…", order: "தொடர்புடைய ஆர்டர்",
    disabled: "சோதனைத் திருப்புத் தொகை தற்போது கிடைக்கவில்லை.",
    uncertain: "திருப்புத் தொகையின் நிலையைச் சரிபார்க்க முடியவில்லை. புதுப்பித்து அதே கோரிக்கையை மீண்டும் முயற்சிக்கவும்.",
    statuses: { needs_review: "திருப்புத் தொகையை ஆய்வு செய்ய வேண்டும்", pending: "சோதனைத் திருப்புத் தொகை நிலுவையில் உள்ளது",
      processed: "சோதனைத் திருப்புத் தொகை வழங்கப்பட்டது", failed: "சோதனைத் திருப்புத் தொகை தோல்வியுற்றது" }
  }
};

type Storefront = ReturnType<typeof createStorefrontClient>;
type Ledger = { state: "loading" | "failed" } | { state: "ready"; cases: CaptureReview[] };

export function PaymentReview({ storefront, accessToken, language }: {
  storefront: Storefront; accessToken: string; language: Language;
}) {
  const copy = paymentReviewCopy[language];
  const [ledger, setLedger] = useState<Ledger>({ state: "loading" });
  const [revision, setRevision] = useState(0);
  const [review, setReview] = useState<string>();
  const [busy, setBusy] = useState<string>();
  const [error, setError] = useState<{ caseId: string; disabled: boolean }>();
  const sending = useRef(false);
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  useEffect(() => {
    let active = true;
    void storefront.getHubCaptureRefunds(accessToken).then(cases => {
      if (active) setLedger({ state: "ready", cases });
    }, () => {
      if (active) setLedger({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, revision]);

  function refresh() {
    setLedger({ state: "loading" });
    setReview(undefined);
    setError(undefined);
    setRevision(value => value + 1);
  }

  async function reconcile(capture: CaptureReview) {
    if (sending.current || (capture.status !== "needs_review" && capture.status !== "pending")) return;
    sending.current = true;
    setBusy(capture.caseId);
    setError(undefined);
    try {
      const result = capture.status === "needs_review" ?
        await storefront.refundCapturedPayment(capture, accessToken) :
        await storefront.checkCaptureRefund(capture, accessToken);
      setLedger(previous => previous.state === "ready" ? {
        state: "ready",
        cases: previous.cases.map(item => item.caseId === result.caseId ? { ...item, status: result.status } : item)
      } : previous);
    } catch (failure) {
      setError({ caseId: capture.caseId,
        disabled: failure instanceof CaptureRefundError && failure.code === "capture_refund_disabled" });
    } finally {
      setReview(undefined);
      setBusy(undefined);
      sending.current = false;
    }
  }

  return <section className="operation-queue" aria-label={copy.title} aria-busy={ledger.state === "loading"}>
    <button type="button" className="quiet" onClick={refresh} disabled={ledger.state === "loading" || Boolean(busy)}>
      {copy.refresh}
    </button>
    {ledger.state === "loading" && <p role="status">{copy.loading}</p>}
    {ledger.state === "failed" && <p className="error" role="alert">{copy.loadError}</p>}
    {ledger.state === "ready" && (ledger.cases.length === 0 ? <p>{copy.empty}</p> :
      <ul className="operation-list">{ledger.cases.map(capture => <li className="operation-card" key={capture.caseId}>
        <div className="operation-card-heading">
          <h2>{copy.statuses[capture.status]} <span className="order-id">#{capture.caseId.slice(0, 8).toUpperCase()}</span></h2>
          <time dateTime={capture.receivedAt}>{date.format(new Date(capture.receivedAt))}</time>
        </div>
        {capture.orderId && <p className="operation-assignment">
          {copy.order} <strong>#{capture.orderId.slice(0, 8).toUpperCase()}</strong>
        </p>}
        <div className="order-total"><span>{copy.amount}</span><strong>{formatPrice(capture.amountPaise, language)}</strong></div>
        {busy === capture.caseId && <p role="status">{copy.working}</p>}
        {error?.caseId === capture.caseId && <p className="error" role="alert">{error.disabled ? copy.disabled : copy.uncertain}</p>}
        {capture.status === "needs_review" && <div className="operation-actions">
          {review === capture.caseId ? <>
            <button type="button" className="primary" disabled={Boolean(busy)}
              onClick={() => void reconcile(capture)}>{copy.submit}</button>
            <button type="button" className="quiet" disabled={Boolean(busy)}
              onClick={() => setReview(undefined)}>{copy.back}</button>
          </> : <button type="button" className="quiet" disabled={Boolean(busy)}
            onClick={() => setReview(capture.caseId)}>{copy.refund}</button>}
        </div>}
        {capture.status === "pending" && <div className="operation-actions">
          <button type="button" className="quiet" disabled={Boolean(busy)}
            onClick={() => void reconcile(capture)}>{copy.check}</button>
        </div>}
      </li>)}</ul>)}
  </section>;
}
