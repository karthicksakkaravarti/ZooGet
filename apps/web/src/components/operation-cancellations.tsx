"use client";

import { useEffect, useState } from "react";
import { formatPrice, type CancellationRefund, type Language, type createStorefrontClient } from "@zooget/core";

export const cancellationCopy = {
  en: {
    title: "Cancellations", refresh: "Refresh", loading: "Loading cancellations…",
    empty: "No test orders have been cancelled.", error: "Cancellations could not be loaded.",
    amount: "Test refund amount",
    statuses: { pending: "Test refund pending", processed: "Test refund processed", failed: "Test refund failed",
      not_required: "No refund required" }
  },
  ta: {
    title: "ரத்து செய்யப்பட்டவை", refresh: "புதுப்பிக்கவும்", loading: "ரத்து செய்யப்பட்ட ஆர்டர்கள் ஏற்றப்படுகின்றன…",
    empty: "சோதனை ஆர்டர்கள் எதுவும் ரத்து செய்யப்படவில்லை.", error: "ரத்து செய்யப்பட்ட ஆர்டர்களை ஏற்ற முடியவில்லை.",
    amount: "சோதனைத் திருப்புத் தொகை",
    statuses: { pending: "சோதனைத் திருப்புத் தொகை நிலுவையில் உள்ளது", processed: "சோதனைத் திருப்புத் தொகை வழங்கப்பட்டது",
      failed: "சோதனைத் திருப்புத் தொகை தோல்வியுற்றது", not_required: "திருப்புத் தொகை தேவையில்லை" }
  }
};

type Ledger = { state: "loading" | "failed" } | { state: "ready"; refunds: CancellationRefund[] };

export function CancellationLedger({ storefront, accessToken, language }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
}) {
  const copy = cancellationCopy[language];
  const [ledger, setLedger] = useState<Ledger>({ state: "loading" });
  const [revision, setRevision] = useState(0);
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  useEffect(() => {
    let active = true;
    void storefront.getHubCancellationRefunds(accessToken).then((refunds) => {
      if (active) setLedger({ state: "ready", refunds });
    }, () => {
      if (active) setLedger({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, revision]);

  return <section className="operation-queue" aria-label={copy.title} aria-busy={ledger.state === "loading"}>
    <button type="button" className="quiet" disabled={ledger.state === "loading"} onClick={() => {
      setLedger({ state: "loading" });
      setRevision(value => value + 1);
    }}>{copy.refresh}</button>
    {ledger.state === "loading" && <p role="status">{copy.loading}</p>}
    {ledger.state === "failed" && <p className="error" role="alert">{copy.error}</p>}
    {ledger.state === "ready" && (ledger.refunds.length === 0 ? <p>{copy.empty}</p> :
      <ul className="operation-list">
        {ledger.refunds.map(refund => <li className="operation-card" key={refund.orderId}>
          <div className="operation-card-heading">
            <h2>{copy.statuses[refund.status]}
              <span className="order-id">#{refund.orderId.slice(0, 8).toUpperCase()}</span>
            </h2>
            <time dateTime={refund.cancelledAt}>{date.format(new Date(refund.cancelledAt))}</time>
          </div>
          {refund.amountPaise > 0 && <div className="order-total">
            <span>{copy.amount}</span><strong>{formatPrice(refund.amountPaise, language)}</strong>
          </div>}
        </li>)}
      </ul>)}
  </section>;
}
