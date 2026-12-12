"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import { formatPrice, type createStorefrontClient, type Language, type PaymentReconciliation, type ReconciliationCheck,
  type ReconciliationEntry } from "@zooget/core";

export const paymentReconciliationCopy = {
  en: {
    title: "Payment reconciliation", date: "Capture date (IST)", view: "View report", loading: "Loading payment reconciliation…",
    unavailable: "Payment reconciliation could not be loaded.", empty: "No captures were recorded on this date.",
    test: "Razorpay Test Mode captures", processed: "Processed test refunds", pending: "Pending test refunds",
    failed: "Failed test refunds", sandbox: "No-charge sandbox orders", nominal: "Sandbox order value",
    review: "Cases needing review", asOf: "ZooGet refund status as of", payment: "Payment", order: "Order",
    accepted: "Order accepted", refundRequired: "Capture sent to refund review", sandboxEntry: "No-charge sandbox",
    orderMissing: "Order record needs review",
    reviewRequired: "Review required", captured: "Captured amount", check: "Verify with Razorpay",
    checking: "Checking Razorpay Test Mode…", verifyError: "The Razorpay record could not be checked. Try again.",
    verified: { matched: "Matched in Razorpay Test Mode", needs_review: "Razorpay record needs review", mismatch: "Razorpay record differs" },
    readAt: "Verified at", showing: (first: number, last: number, total: number) => `Showing ${first}–${last} of ${total} captures`,
    previous: "Previous", next: "Next"
  },
  ta: {
    title: "கட்டண ஒப்பீடு", date: "கட்டணம் பெறப்பட்ட தேதி (IST)", view: "அறிக்கையைப் பார்", loading: "கட்டண ஒப்பீடு ஏற்றப்படுகிறது…",
    unavailable: "கட்டண ஒப்பீட்டை ஏற்ற முடியவில்லை.", empty: "இந்தத் தேதியில் கட்டணப் பதிவுகள் இல்லை.",
    test: "Razorpay சோதனைக் கட்டணங்கள்", processed: "முடிந்த சோதனைத் திருப்புத் தொகைகள்", pending: "நிலுவையிலுள்ள சோதனைத் திருப்புத் தொகைகள்",
    failed: "தோல்வியுற்ற சோதனைத் திருப்புத் தொகைகள்", sandbox: "கட்டணமில்லா சோதனை ஆர்டர்கள்", nominal: "சோதனை ஆர்டர் மதிப்பு",
    review: "ஆய்வு செய்ய வேண்டிய பதிவுகள்", asOf: "ZooGet திருப்புத் தொகை நிலை பதிவான நேரம்", payment: "கட்டணம்", order: "ஆர்டர்",
    accepted: "ஆர்டர் ஏற்கப்பட்டது", refundRequired: "திருப்புத் தொகை ஆய்வுக்கு அனுப்பப்பட்ட கட்டணம்",
    orderMissing: "ஆர்டர் பதிவை ஆய்வு செய்ய வேண்டும்",
    sandboxEntry: "கட்டணமில்லா சோதனை", reviewRequired: "ஆய்வு தேவை", captured: "பெறப்பட்ட தொகை", check: "Razorpay மூலம் சரிபார்",
    checking: "Razorpay சோதனை நிலை சரிபார்க்கப்படுகிறது…", verifyError: "Razorpay பதிவைச் சரிபார்க்க முடியவில்லை. மீண்டும் முயலுங்கள்.",
    verified: { matched: "Razorpay சோதனைப் பதிவு பொருந்துகிறது", needs_review: "Razorpay பதிவை ஆய்வு செய்ய வேண்டும்", mismatch: "Razorpay பதிவில் வேறுபாடு உள்ளது" },
    readAt: "சரிபார்க்கப்பட்ட நேரம்",
    showing: (first: number, last: number, total: number) => `${total} கட்டணங்களில் ${first} முதல் ${last} வரை காட்டப்படுகின்றன`,
    previous: "முந்தையவை", next: "அடுத்தவை"
  }
};

type Report = { state: "loading" | "unavailable" } | { state: "ready"; data: PaymentReconciliation };
const pageSize = 25;
const istDay = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata", dateStyle: "short" });

function PaymentEntry({ entry, language, checking, error, result, onVerify }: {
  entry: ReconciliationEntry;
  language: Language;
  checking: string | undefined;
  error: boolean;
  result?: ReconciliationCheck;
  onVerify: () => void;
}) {
  const labels = paymentReconciliationCopy[language];
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });
  const isSandbox = entry.kind === "sandbox";
  return <li className="operation-card">
    <div className="operation-card-heading">
      <h2>{labels.payment} <span className="order-id">#{entry.caseId.slice(0, 8).toUpperCase()}</span></h2>
      <time dateTime={entry.receivedAt}>{date.format(new Date(entry.receivedAt))}</time>
    </div>
    {entry.orderId && <p>{labels.order} <strong>#{entry.orderId.slice(0, 8).toUpperCase()}</strong></p>}
    <p>{isSandbox ? labels.sandboxEntry : entry.disposition === "refund_required" ? labels.refundRequired :
      entry.orderId ? labels.accepted : labels.orderMissing}</p>
    <div className="order-total"><span>{isSandbox ? labels.nominal : labels.captured}</span>
      <strong>{formatPrice(entry.amountPaise, language)}</strong>
    </div>
    {!isSandbox && (entry.processedRefundPaise > 0 || entry.pendingRefundPaise > 0 || entry.failedRefundPaise > 0) &&
      <dl className="operation-drop-off">
        {entry.processedRefundPaise > 0 && <div><dt>{labels.processed}</dt><dd>{formatPrice(entry.processedRefundPaise, language)}</dd></div>}
        {entry.pendingRefundPaise > 0 && <div><dt>{labels.pending}</dt><dd>{formatPrice(entry.pendingRefundPaise, language)}</dd></div>}
        {entry.failedRefundPaise > 0 && <div><dt>{labels.failed}</dt><dd>{formatPrice(entry.failedRefundPaise, language)}</dd></div>}
      </dl>}
    {entry.needsReview && <p>{labels.reviewRequired}</p>}
    {checking === entry.caseId && <p role="status">{labels.checking}</p>}
    {error && <p className="error" role="alert">{labels.verifyError}</p>}
    {result && <p role="status">
      <strong>{labels.verified[result.status]}</strong> · {labels.readAt} <time dateTime={result.checkedAt}>
        {date.format(new Date(result.checkedAt))}
      </time>
    </p>}
    {!isSandbox && <div className="operation-actions">
      <button type="button" className="quiet" disabled={Boolean(checking)} onClick={onVerify}>{labels.check}</button>
    </div>}
  </li>;
}

export function PaymentReconciliationPanel({ storefront, accessToken, language }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
}) {
  const labels = paymentReconciliationCopy[language];
  const [selection, setSelection] = useState(() => ({ day: istDay.format(new Date()), offset: 0 }));
  const [report, setReport] = useState<Report>({ state: "loading" });
  const [checks, setChecks] = useState<Record<string, ReconciliationCheck>>({});
  const [checking, setChecking] = useState<string>();
  const [error, setError] = useState<string>();
  const running = useRef(false);
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });
  const count = new Intl.NumberFormat(language === "ta" ? "ta-IN" : "en-IN");

  useEffect(() => {
    let active = true;
    void storefront.getHubPaymentReconciliation(selection.day, selection.offset, accessToken).then(data => {
      if (active) setReport({ state: "ready", data });
    }, () => {
      if (active) setReport({ state: "unavailable" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, selection]);

  function select(day: string, offset: number) {
    if (running.current) return;
    setReport({ state: "loading" });
    setError(undefined);
    setChecks({});
    setSelection({ day, offset });
  }

  function view(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const day = new FormData(event.currentTarget).get("day");
    if (typeof day === "string" && day) select(day, 0);
  }

  async function verify(entry: ReconciliationEntry) {
    if (running.current || entry.kind !== "razorpay_test") return;
    running.current = true;
    setChecking(entry.caseId);
    setError(undefined);
    setChecks(before => {
      const current = { ...before };
      delete current[entry.caseId];
      return current;
    });
    try {
      const result = await storefront.verifyReconciliationCapture(entry.caseId, accessToken);
      setChecks(before => ({ ...before, [entry.caseId]: result }));
    } catch {
      setError(entry.caseId);
    } finally {
      running.current = false;
      setChecking(undefined);
    }
  }

  const data = report.state === "ready" ? report.data : undefined;
  const total = data ? data.summary.testCaptureCount + data.summary.sandboxCount : 0;
  const money = (paise: number) => formatPrice(paise, language);
  return <section className="operation-queue" aria-label={labels.title} aria-busy={report.state === "loading" || Boolean(checking)}>
    <form className="operation-form" onSubmit={view}>
      <label>{labels.date}<input type="date" name="day" defaultValue={selection.day} required disabled={Boolean(checking)} /></label>
      <button type="submit" className="quiet" disabled={report.state === "loading" || Boolean(checking)}>{labels.view}</button>
    </form>
    {report.state === "loading" && <p role="status">{labels.loading}</p>}
    {report.state === "unavailable" && <p className="error" role="alert">{labels.unavailable}</p>}
    {data && <>
      <dl className="operation-drop-off">
        <div><dt>{labels.test}</dt><dd>{count.format(data.summary.testCaptureCount)} · {money(data.summary.testCapturePaise)}</dd></div>
        <div><dt>{labels.processed}</dt><dd>{money(data.summary.testProcessedRefundPaise)}</dd></div>
        <div><dt>{labels.pending}</dt><dd>{money(data.summary.testPendingRefundPaise)}</dd></div>
        <div><dt>{labels.failed}</dt><dd>{money(data.summary.testFailedRefundPaise)}</dd></div>
        <div><dt>{labels.sandbox}</dt><dd>{count.format(data.summary.sandboxCount)}</dd></div>
        <div><dt>{labels.nominal}</dt><dd>{money(data.summary.sandboxNominalPaise)}</dd></div>
        <div><dt>{labels.review}</dt><dd>{count.format(data.summary.reviewCount)}</dd></div>
      </dl>
      <p>{labels.asOf} <time dateTime={data.asOf}>{date.format(new Date(data.asOf))}</time></p>
      {data.entries.length ? <>
        <p>{labels.showing(selection.offset + 1, selection.offset + data.entries.length, total)}</p>
        <ul className="operation-list">{data.entries.map(entry =>
          <PaymentEntry key={entry.caseId} entry={entry} language={language} checking={checking}
            result={checks[entry.caseId]} error={error === entry.caseId} onVerify={() => void verify(entry)} />
        )}</ul>
      </> : <p>{labels.empty}</p>}
      {(selection.offset > 0 || total > pageSize) && <div className="operation-actions">
        <button type="button" className="quiet" disabled={Boolean(checking) || selection.offset === 0}
          onClick={() => select(selection.day, Math.max(0, selection.offset - pageSize))}>{labels.previous}</button>
        <button type="button" className="quiet" disabled={Boolean(checking) || selection.offset + pageSize >= total}
          onClick={() => select(selection.day, selection.offset + pageSize)}>{labels.next}</button>
      </div>}
    </>}
  </section>;
}
