"use client";

import { useEffect, useState } from "react";
import type { createStorefrontClient, HubOperationsOverview, Language, OperationsOverviewQueueKey } from "@zooget/core";
import { copy } from "./copy";

export const operationsOverviewCopy = {
  en: {
    title: "Operations overview", refresh: "Refresh overview", loading: "Loading operations overview…",
    loadError: "We couldn’t load the operations overview. Refresh to try again.",
    ordering: "Storefront ordering", open: "Accepting new orders", closed: "New orders are closed",
    observed: "Snapshot as of", queues: "Queues", count: "In queue", oldest: "Oldest in queue", empty: "No entries"
  },
  ta: {
    title: "செயல்பாடுகளின் மேலோட்டம்", refresh: "மேலோட்டத்தைப் புதுப்பி", loading: "செயல்பாடுகளின் மேலோட்டம் ஏற்றப்படுகிறது…",
    loadError: "செயல்பாடுகளின் மேலோட்டத்தை ஏற்ற முடியவில்லை. புதுப்பித்து மீண்டும் முயலுங்கள்.",
    ordering: "கடையின் ஆர்டர் நிலை", open: "புதிய ஆர்டர்கள் ஏற்கப்படுகின்றன", closed: "புதிய ஆர்டர்கள் நிறுத்தப்பட்டுள்ளன",
    observed: "நிலை பதிவான நேரம்", queues: "செயல்பாட்டுப் பட்டியல்கள்", count: "பட்டியலில் உள்ளவை",
    oldest: "பட்டியலில் உள்ள பழைய பதிவு", empty: "பதிவுகள் இல்லை"
  }
};

type Destination = "orders" | "stockDiscrepancies" | "paymentReview" | "orderSupport" | "checkoutControls";
type Snapshot = { state: "loading" | "failed" } | { state: "ready"; overview: HubOperationsOverview };
const queueDestinations = {
  confirmed: "orders", picking: "orders", packed: "orders", out_for_delivery: "orders",
  stock_discrepancies: "stockDiscrepancies", payment_review: "paymentReview", order_support: "orderSupport"
} as const satisfies Record<OperationsOverviewQueueKey, Destination>;

export function OperationsOverview({ storefront, accessToken, language, sectionLabels, openSection }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  sectionLabels: Record<Destination, string>;
  openSection: (section: Destination) => void;
}) {
  const [snapshot, setSnapshot] = useState<Snapshot>({ state: "loading" });
  const [attempt, setAttempt] = useState(0);
  const labels = operationsOverviewCopy[language];
  const dates = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });
  const number = new Intl.NumberFormat(language === "ta" ? "ta-IN" : "en-IN");
  const queueLabels: Record<OperationsOverviewQueueKey, string> = {
    ...copy[language].orderStatus,
    stock_discrepancies: sectionLabels.stockDiscrepancies, payment_review: sectionLabels.paymentReview,
    order_support: sectionLabels.orderSupport
  };

  useEffect(() => {
    let active = true;
    setSnapshot({ state: "loading" });
    void storefront.getHubOperationsOverview(accessToken).then(overview => {
      if (active) setSnapshot({ state: "ready", overview });
    }, () => {
      if (active) setSnapshot({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, attempt]);

  function refresh() {
    setSnapshot({ state: "loading" });
    setAttempt(value => value + 1);
  }

  function indiaTime(value: string) {
    return <time dateTime={value}>{dates.format(new Date(value))} IST</time>;
  }

  const overview = snapshot.state === "ready" ? snapshot.overview : undefined;
  return <section className="operation-queue" aria-labelledby="operations-overview-title"
    aria-busy={snapshot.state === "loading"}>
    <div className="operation-card-heading operation-overview-heading">
      <h2 id="operations-overview-title">{labels.title}</h2>
      <button type="button" className="quiet" onClick={refresh} disabled={snapshot.state === "loading"}>{labels.refresh}</button>
    </div>
    {snapshot.state === "loading" && <p role="status">{labels.loading}</p>}
    {snapshot.state === "failed" && <p className="error" role="alert">{labels.loadError}</p>}
    {overview && <>
      <section className="operation-card operation-overview-status" aria-labelledby="operations-overview-ordering">
        <div>
          <h3 id="operations-overview-ordering">{labels.ordering}</h3>
          <p><strong>{overview.orderingOpen ? labels.open : labels.closed}</strong></p>
          <p className="operation-overview-observed">{labels.observed} {indiaTime(overview.observedAt)}</p>
        </div>
        <button type="button" className="quiet" onClick={() => openSection("checkoutControls")}>
          {sectionLabels.checkoutControls}
        </button>
      </section>
      <div className="operation-card-heading operation-overview-heading">
        <h3 id="operations-overview-queues">{labels.queues}</h3>
        <button type="button" className="quiet" onClick={() => openSection("orders")}>{sectionLabels.orders}</button>
      </div>
      <ul className="operation-overview-queues" aria-labelledby="operations-overview-queues">
        {overview.queues.map(({ key, count, oldestAt }) => {
          const destination = queueDestinations[key];
          return <li className="operation-overview-queue" key={key}>
            <h4>{destination === "orders" ? queueLabels[key] :
              <button type="button" className="operation-overview-link" onClick={() => openSection(destination)}>
                {queueLabels[key]}
              </button>}</h4>
            <dl>
              <div>
                <dt>{labels.count}</dt>
                <dd className="operation-overview-count">{number.format(count)}</dd>
              </div>
              <div>
                <dt>{labels.oldest}</dt>
                <dd>{oldestAt ? indiaTime(oldestAt) : labels.empty}</dd>
              </div>
            </dl>
          </li>;
        })}
      </ul>
    </>}
  </section>;
}
