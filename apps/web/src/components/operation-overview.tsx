"use client";

import { useEffect, useState } from "react";
import type { createStorefrontClient, HubOperationsOverview, Language, OperationsOverviewQueueKey } from "@zooget/core";
import { getCaptureWorkerAlerts, type CaptureWorkerAlert } from "./capture-worker-alerts";
import { copy } from "./copy";
import { DeliveryDeadlines } from "./operation-delivery-deadlines";

const captureWorkerAlertCopy = {
  en: {
    needs_review: "Review the flagged captures against the Razorpay Test Mode ledger.",
    scheduler_paused: "Captures are due and the schedule is paused. Check Supabase Cron.",
    scheduler_not_registered: "Captures are due and the schedule is missing. Check Supabase Cron.",
    scheduler_unavailable: "Captures are due and the scheduler status is unavailable. Check Supabase Cron.",
    no_recent_run: "Captures are due and there is no recorded successful run in the available history. Check Supabase Cron.",
    stale_run: "Captures are due and the last successful run was at least one minute before this snapshot. Check Supabase Cron."
  },
  ta: {
    needs_review: "ஆய்வு தேவைப்படும் கட்டணங்களை Razorpay சோதனைப் பதிவேட்டுடன் ஒப்பிடுங்கள்.",
    scheduler_paused: "செயலாக்க வேண்டிய கட்டணங்கள் உள்ளன. தானியக்க அட்டவணை இடைநிறுத்தப்பட்டுள்ளது. Supabase Cron-ஐ சரிபாருங்கள்.",
    scheduler_not_registered: "செயலாக்க வேண்டிய கட்டணங்கள் உள்ளன. தானியக்க அட்டவணை பதிவுசெய்யப்படவில்லை. Supabase Cron-ஐ சரிபாருங்கள்.",
    scheduler_unavailable: "செயலாக்க வேண்டிய கட்டணங்கள் உள்ளன. தானியக்க இயக்க நிலை கிடைக்கவில்லை. Supabase Cron-ஐ சரிபாருங்கள்.",
    no_recent_run: "செயலாக்க வேண்டிய கட்டணங்கள் உள்ளன. கிடைக்கும் வரலாற்றில் வெற்றிகரமான இயக்கம் பதிவாகவில்லை. Supabase Cron-ஐ சரிபாருங்கள்.",
    stale_run: "செயலாக்க வேண்டிய கட்டணங்கள் உள்ளன. கடைசி வெற்றிகரமான இயக்கம் இந்த நிலை பதிவாவதற்கு குறைந்தது ஒரு நிமிடம் முன்பு நடந்தது. Supabase Cron-ஐ சரிபாருங்கள்."
  }
} satisfies Record<Language, Record<CaptureWorkerAlert, string>>;

export const operationsOverviewCopy = {
  en: {
    title: "Operations overview", refresh: "Refresh overview", loading: "Loading operations overview…",
    loadError: "We couldn’t load the operations overview. Refresh to try again.",
    ordering: "Storefront ordering", open: "Accepting new orders", closed: "New orders are closed",
    observed: "Snapshot as of", queues: "Queues", count: "In queue", oldest: "Oldest in queue", empty: "No entries",
    captureWorker: {
      title: "Capture worker", noData: "Capture worker details unavailable.",
      pending: "Pending", ready: "Ready", needsReview: "Needs review", oldestPending: "Oldest pending",
      lastRun: "Last successful scheduled run", noPending: "No pending captures", noRun: "No recent record",
      runUnavailable: "Unavailable",
      scheduler: {
        active: "Scheduler active", paused: "Scheduler paused", not_registered: "Schedule not registered",
        unavailable: "Scheduler unavailable"
      }
    }
  },
  ta: {
    title: "செயல்பாடுகளின் மேலோட்டம்", refresh: "மேலோட்டத்தைப் புதுப்பி", loading: "செயல்பாடுகளின் மேலோட்டம் ஏற்றப்படுகிறது…",
    loadError: "செயல்பாடுகளின் மேலோட்டத்தை ஏற்ற முடியவில்லை. புதுப்பித்து மீண்டும் முயலுங்கள்.",
    ordering: "கடையின் ஆர்டர் நிலை", open: "புதிய ஆர்டர்கள் ஏற்கப்படுகின்றன", closed: "புதிய ஆர்டர்கள் நிறுத்தப்பட்டுள்ளன",
    observed: "நிலை பதிவான நேரம்", queues: "செயல்பாட்டுப் பட்டியல்கள்", count: "பட்டியலில் உள்ளவை",
    oldest: "பட்டியலில் உள்ள பழைய பதிவு", empty: "பதிவுகள் இல்லை",
    captureWorker: {
      title: "கட்டணப் பதிவு செயலாக்கம்", noData: "கட்டணப் பதிவு செயலாக்க விவரங்கள் கிடைக்கவில்லை.",
      pending: "நிலுவையில்", ready: "தயார்", needsReview: "ஆய்வு தேவை", oldestPending: "மிகப் பழைய நிலுவைப் பதிவு",
      lastRun: "கடைசியாக வெற்றியடைந்த தானியக்க இயக்கம்", noPending: "நிலுவைப் பதிவுகள் இல்லை",
      noRun: "சமீபத்திய பதிவு இல்லை",
      runUnavailable: "கிடைக்கவில்லை",
      scheduler: {
        active: "தானியக்க இயக்கம் செயலில் உள்ளது", paused: "தானியக்க இயக்கம் நிறுத்தப்பட்டுள்ளது",
        not_registered: "தானியக்க அட்டவணை பதிவுசெய்யப்படவில்லை", unavailable: "தானியக்க இயக்க நிலை கிடைக்கவில்லை"
      }
    }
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
  const locale = language === "ta" ? "ta-IN" : "en-IN";
  const dateOptions = { timeZone: "Asia/Kolkata", dateStyle: "medium" } as const;
  const dates = new Intl.DateTimeFormat(locale, { ...dateOptions, timeStyle: "short" });
  const runDates = new Intl.DateTimeFormat(locale, { ...dateOptions, timeStyle: "medium" });
  const number = new Intl.NumberFormat(locale);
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

  function indiaTime(value: string, formatter = dates) {
    return <time dateTime={value}>{formatter.format(new Date(value))} IST</time>;
  }

  const overview = snapshot.state === "ready" ? snapshot.overview : undefined;
  const worker = overview?.captureWorker;
  const workerLabels = labels.captureWorker;
  const workerAlerts = overview && worker ? getCaptureWorkerAlerts(worker, overview.observedAt) : [];
  return <section className="operation-queue" aria-labelledby="operations-overview-title">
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
      <section className="operation-card operation-overview-worker" aria-labelledby="operations-overview-worker">
        <div className="operation-card-heading">
          <h3 id="operations-overview-worker">{workerLabels.title}</h3>
          {worker && <strong>{workerLabels.scheduler[worker.schedulerState]}</strong>}
        </div>
        {workerAlerts.length > 0 && <div className="operation-overview-worker-alerts" role="alert">
          <ul>{workerAlerts.map(alert => <li key={alert}>{captureWorkerAlertCopy[language][alert]}</li>)}</ul>
        </div>}
        {worker ? <dl>
          <div><dt>{workerLabels.pending}</dt><dd>{number.format(worker.pendingCount)}</dd></div>
          <div><dt>{workerLabels.ready}</dt><dd>{number.format(worker.dueCount)}</dd></div>
          <div><dt>{workerLabels.needsReview}</dt><dd>{number.format(worker.needsReviewCount)}</dd></div>
          <div>
            <dt>{workerLabels.oldestPending}</dt>
            <dd>{worker.oldestPendingAt ? indiaTime(worker.oldestPendingAt) : workerLabels.noPending}</dd>
          </div>
          <div>
            <dt>{workerLabels.lastRun}</dt>
            <dd>{worker.lastSuccessfulRunAt ? indiaTime(worker.lastSuccessfulRunAt, runDates) :
              worker.schedulerState === "unavailable" ? workerLabels.runUnavailable : workerLabels.noRun}</dd>
          </div>
        </dl> : <p className="operation-overview-observed">{workerLabels.noData}</p>}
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
    <DeliveryDeadlines storefront={storefront} accessToken={accessToken} language={language} />
  </section>;
}
