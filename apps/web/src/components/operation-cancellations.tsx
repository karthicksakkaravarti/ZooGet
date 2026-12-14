"use client";

import { useEffect, useState } from "react";
import { formatPrice, type CancellationRefund, type HubPilotCancellationRefund, type Language, type createStorefrontClient } from "@zooget/core";
import { pilotCancellationCopy } from "./pilot-cancellation-copy";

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

export const pilotCancellationReportCopy = {
  en: {
    title: "Pilot cancellations", empty: "No paid pilot orders have been cancelled.",
    withheld: "Items withheld from sellable stock",
    reasons: {
      missing_lot: "Original lot missing", quantity_mismatch: "Lot quantity mismatch", lot_retired: "Lot retired",
      lot_recalled: "Lot recalled", catalog_disabled: "Listing disabled", capacity_conflict: "Stock capacity conflict",
      lot_date_hold: "Lot past its sell-through cutoff", safety_withheld: "Packed goods held for physical review"
    }
  },
  ta: {
    title: "முன்னோட்ட ஆர்டர் ரத்துகள்", empty: "கட்டணம் செலுத்திய முன்னோட்ட ஆர்டர்கள் எதுவும் ரத்து செய்யப்படவில்லை.",
    withheld: "விற்பனை இருப்பில் சேர்க்கப்படாத பொருட்கள்",
    reasons: {
      missing_lot: "அசல் தொகுதி இல்லை", quantity_mismatch: "தொகுதி எண்ணிக்கை பொருந்தவில்லை", lot_retired: "தொகுதி ஓய்வுபெற்றது",
      lot_recalled: "தொகுதி திரும்பப் பெறப்பட்டது", catalog_disabled: "பொருள் பட்டியல் முடக்கப்பட்டது",
      capacity_conflict: "இருப்புத் திறன் முரண்பாடு", lot_date_hold: "தொகுதியின் விற்பனைக் கடைசித் தேதி கடந்தது",
      safety_withheld: "பொதி செய்த பொருட்கள் நேரடிச் சரிபார்ப்புக்காகத் தனியாக வைக்கப்பட்டுள்ளன"
    }
  }
};

type Ledger = { state: "loading" | "failed" } |
  { state: "ready"; refunds: (CancellationRefund | HubPilotCancellationRefund)[] };

export function CancellationLedger({ storefront, accessToken, language, pilot = false }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  pilot?: boolean;
}) {
  const copy = cancellationCopy[language];
  const report = pilotCancellationReportCopy[language];
  const paidCopy = pilotCancellationCopy[language];
  const [ledger, setLedger] = useState<Ledger>({ state: "loading" });
  const [revision, setRevision] = useState(0);
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  useEffect(() => {
    let active = true;
    const load = pilot ? storefront.getHubPilotCancellationRefunds(accessToken) : storefront.getHubCancellationRefunds(accessToken);
    void load.then((refunds) => {
      if (active) setLedger({ state: "ready", refunds });
    }, () => {
      if (active) setLedger({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, revision, pilot]);

  return <section className="operation-queue" aria-label={pilot ? report.title : copy.title} aria-busy={ledger.state === "loading"}>
    <button type="button" className="quiet" disabled={ledger.state === "loading"} onClick={() => {
      setLedger({ state: "loading" });
      setRevision(value => value + 1);
    }}>{copy.refresh}</button>
    {ledger.state === "loading" && <p role="status">{copy.loading}</p>}
    {ledger.state === "failed" && <p className="error" role="alert">{copy.error}</p>}
    {ledger.state === "ready" && (ledger.refunds.length === 0 ? <p>{pilot ? report.empty : copy.empty}</p> :
      <ul className="operation-list">
        {ledger.refunds.map(refund => <li className="operation-card" key={refund.orderId}>
          <div className="operation-card-heading">
            <h2>{"withheldItems" in refund ? paidCopy.statuses[refund.status] : copy.statuses[refund.status]}
              <span className="order-id">#{refund.orderId.slice(0, 8).toUpperCase()}</span>
            </h2>
            <time dateTime={refund.cancelledAt}>{date.format(new Date(refund.cancelledAt))}</time>
          </div>
          {refund.amountPaise > 0 && <div className="order-total">
            <span>{pilot ? paidCopy.refundAmount : copy.amount}</span><strong>{formatPrice(refund.amountPaise, language)}</strong>
          </div>}
          {"withheldItems" in refund && refund.withheldItems.length > 0 && <>
            <h3>{report.withheld}</h3>
            <ul>{refund.withheldItems.map(item => <li key={item.productId}>
              <span className="order-id">{item.productId}</span> × {item.quantity} · {report.reasons[item.reason]}
            </li>)}</ul>
          </>}
        </li>)}
      </ul>)}
  </section>;
}
