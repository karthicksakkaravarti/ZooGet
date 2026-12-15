"use client";

import { useEffect, useState } from "react";
import type { createStorefrontClient, HubOperationsOverview, Language, OperationsOverviewQueueKey } from "@zooget/core";
import { getCaptureWorkerAlerts, type CaptureWorkerAlert } from "./capture-worker-alerts";
import { copy } from "./copy";
import { HubIcon } from "./hub-icon";
import { DeliveryDeadlines } from "./operation-delivery-deadlines";
import "./operation-overview.css";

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
    observed: "Snapshot as of", queues: "Review queues", count: "In queue", oldest: "Oldest in queue", empty: "No entries",
    active: "Active orders", stage: "Stage", oldestEntry: "Oldest",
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
    observed: "நிலை பதிவான நேரம்", queues: "ஆய்வுப் பட்டியல்கள்", count: "பட்டியலில் உள்ளவை",
    active: "செயலில் உள்ள ஆர்டர்கள்", stage: "நிலை", oldestEntry: "மிகப் பழைய பதிவு",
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

type Queue = HubOperationsOverview["queues"][number];
const stageColors = {
  confirmed: "#eda008", picking: "#4475cb", packed: "#7958bd", out_for_delivery: "#0c917c"
};
type Stage = Queue & { key: keyof typeof stageColors };

function OrderRing({ stages, number, label }: { stages: Stage[]; number: Intl.NumberFormat; label: string }) {
  // Only the mutually exclusive order stages contribute to this total. Review queues can overlap.
  const total = stages.reduce((sum, stage) => sum + stage.count, 0);
  const segments = [];
  let offset = 0;
  for (const { key, count } of stages) {
    if (!count) continue;
    const share = 100 * count / total;
    segments.push(<circle key={key} cx="60" cy="60" r="53" pathLength="100" stroke={stageColors[key]}
      strokeDasharray={`${share} 100`} strokeDashoffset={-offset} />);
    offset += share;
  }
  return <div className="overview-ring">
    <svg viewBox="0 0 120 120" aria-hidden="true" fill="none" strokeWidth="13">
      <circle cx="60" cy="60" r="53" stroke="#eaf0f7" />
      {segments}
    </svg>
    <span><strong>{number.format(total)}</strong>{label}</span>
  </div>;
}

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
  const stages = overview?.queues.filter((queue): queue is Stage => queueDestinations[queue.key] === "orders") ?? [];
  const reviews = overview?.queues.filter(queue => queueDestinations[queue.key] !== "orders") ?? [];
  return <section className="hub-overview" lang={language} aria-labelledby="operations-overview-title">
    <header className="overview-heading">
      <div>
        <h2 id="operations-overview-title">{labels.title}</h2>
        {overview && <p>{labels.observed} {indiaTime(overview.observedAt, runDates)}</p>}
      </div>
      <button type="button" className="quiet" onClick={refresh} disabled={snapshot.state === "loading"}>
        <HubIcon name="refresh" size={16} />{labels.refresh}
      </button>
    </header>
    {snapshot.state === "loading" && <p className="overview-panel overview-loading" role="status">{labels.loading}</p>}
    {snapshot.state === "failed" && <p className="overview-panel error" role="alert">{labels.loadError}</p>}
    {overview && <>
      <section className="overview-panel overview-ordering" aria-labelledby="operations-overview-ordering">
        <div className="overview-store">
          <h3 id="operations-overview-ordering"><HubIcon name="storefront" size={19} />{labels.ordering}</h3>
          <strong className="overview-status" data-active={overview.orderingOpen}>
            {overview.orderingOpen ? labels.open : labels.closed}
          </strong>
        </div>
        <button type="button" className="overview-link" onClick={() => openSection("checkoutControls")}>
          {sectionLabels.checkoutControls}<HubIcon name="arrowRight" size={16} />
        </button>
      </section>
      <div className="overview-columns">
        <section className="overview-panel overview-orders" aria-labelledby="operations-overview-active">
          <div className="overview-heading">
            <h3 id="operations-overview-active">{labels.active}</h3>
            <button type="button" className="overview-link" onClick={() => openSection("orders")}>
              {sectionLabels.orders}<HubIcon name="arrowRight" size={16} />
            </button>
          </div>
          <div className="overview-stages">
            <OrderRing stages={stages} number={number} label={labels.count} />
            <table aria-labelledby="operations-overview-active">
              <thead><tr><th scope="col">{labels.stage}</th><th scope="col">{labels.count}</th>
                <th scope="col">{labels.oldest}</th></tr></thead>
              <tbody>{stages.map(({ key, count, oldestAt }) =>
                <tr key={key}>
                  <th scope="row"><span><i style={{ backgroundColor: stageColors[key] }} />{queueLabels[key]}</span></th>
                  <td>{number.format(count)}</td>
                  <td>{oldestAt ? indiaTime(oldestAt) : labels.empty}</td>
                </tr>)}</tbody>
            </table>
          </div>
        </section>
        <section className="overview-panel overview-reviews" aria-labelledby="operations-overview-queues">
          <h3 id="operations-overview-queues">{labels.queues}</h3>
          <ul>{reviews.map(({ key, count, oldestAt }) => {
            const destination = queueDestinations[key];
            return <li key={key}>
              <button type="button" onClick={() => openSection(destination)}
                aria-labelledby={`overview-${key}`} aria-describedby={`overview-count-${key} overview-oldest-${key}`}>
                <span className="overview-icon" data-queue={key}><HubIcon name={destination} size={18} /></span>
                <span className="overview-review-name"><strong id={`overview-${key}`}>{queueLabels[key]}</strong>
                  <span id={`overview-oldest-${key}`}>{oldestAt ? <>{labels.oldestEntry} {indiaTime(oldestAt)}</> : labels.empty}</span>
                </span>
                <strong className="overview-review-count" data-empty={count === 0} id={`overview-count-${key}`}>
                  {number.format(count)}
                </strong>
                <HubIcon name="arrowRight" size={15} />
              </button>
            </li>;
          })}</ul>
        </section>
      </div>
      <section className="overview-panel overview-worker" aria-labelledby="operations-overview-worker">
        <div className="overview-heading">
          <h3 id="operations-overview-worker"><HubIcon name="clock" size={18} />{workerLabels.title}</h3>
          {worker && <strong className="overview-status" data-active={worker.schedulerState === "active"}>
            {workerLabels.scheduler[worker.schedulerState]}
          </strong>}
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
    </>}
    <DeliveryDeadlines storefront={storefront} accessToken={accessToken} language={language} />
  </section>;
}
