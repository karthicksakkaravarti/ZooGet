"use client";

import { useEffect, useState, type FormEvent } from "react";
import type { SupabaseClient } from "@supabase/supabase-js";
import { formatPrice, type Language } from "@zooget/core";
import {
  decodePilotOperationsScorecard, defaultPilotOperationsDateRange,
  isPilotOperationsDateRangeValid, pilotOperationsDateToday, type PilotOperationsDateRange, type PilotOperationsScorecard
} from "@zooget/core/pilot-operations-scorecard";
import { copy } from "./copy";

export const pilotOperationsScorecardCopy = {
  en: {
    title: "Pilot scorecard",
    staging: "The scorecard becomes available in the designated paid-pilot environment. Use Operations overview to review Test Mode orders here.",
    start: "Start date (IST)", end: "End date (IST)", view: "View scorecard", retry: "Retry",
    range: "Choose up to 31 days, including the start and end dates.",
    invalid: "Choose a valid range of up to 31 days ending today or earlier in IST.",
    loading: "Loading paid-pilot evidence…", unavailable: "The scorecard couldn’t be loaded. Try again.",
    forbidden: "An active hub administrator account is required.",
    disabled: "The paid-pilot scorecard is unavailable in this environment.",
    snapshot: "Updated (IST)", window: "Reporting window (IST)", noEvidence: "No orders to measure",
    accepted: "Accepted paid orders", acceptedGoal: "Target ≥200", onTime: "Delivered within 20 minutes", onTimeGoal: "Target ≥90%",
    serviceDays: "Verified service days", serviceDaysGoal: "Target ≥14", manual: "Manual evidence required",
    provisional: "Orders still within their delivery deadline can change this rate.",
    deliveryTitle: "Delivery evidence",
    deliveryNote: "Timing starts at the first verified payment. A PIN handoff verifies delivery. Accepted cancellations count as misses.",
    late: "Delivered late", cancelled: "Accepted then cancelled", overdue: "Open past deadline",
    withinWindow: "Open within deadline", unverified: "Missing or conflicting evidence",
    activityDays: "Dates with accepted orders", orderedUnits: "Units ordered", pickedUnits: "Units picked with lot evidence",
    activityNote: "Use staffed shift records for service days, and inventory and audit records for fill and picking accuracy.",
    exceptionTitle: "Current exceptions", exceptionNote: "Open issues across the pilot, independent of the reporting window.",
    oldestOverdue: "Oldest overdue orders", dueAt: "Deadline (IST)",
    showingOverdue: (shown: string, total: string) => `Showing the oldest ${shown} of ${total} overdue orders.`,
    unmatchedCaptures: "Unmatched captures", conflictingCaptures: "Conflicting captures",
    lateCaptureRefunds: "Late-capture refunds needing review", stockHolds: "Stock holds", recallHolds: "Recall holds",
    unverifiedHandoffs: "Unverified handoffs", missingPaymentEvidence: "Orders missing payment evidence",
    approvalTitle: "Current operating controls", approvalReady: "Approved boundary and schedule are in use",
    approvalReview: "Review pilot operating controls", hub: "Hub", checkout: "Checkout", intake: "Order intake",
    zone: "Delivery area", schedule: "Schedule enforcement", enabled: "Enabled", disabledControl: "Disabled",
    approvedZone: "Approved area revision", currentZone: "Current area revision", approvedSchedule: "Approved schedule revision",
    currentSchedule: "Current schedule revision", noRevision: "Unavailable",
    capacityTitle: "Current window capacity (IST)", noCapacity: "No active approved window to measure.",
    capacityNote: "This estimate counts active payment holds. A capture in progress can still reserve an expired hold.",
    limit: "Window limit", held: "Payment holds", remaining: "Remaining",
    financeTitle: "Payments and refunds",
    financeNote: "The ledger groups captures and processed refunds by their own dates in the selected window. Finance verifies bank receipt separately.",
    captures: "Confirmed order captures", captured: "Captured for orders", additionalCaptures: "Additional captures",
    refundRequiredCaptures: "Captures marked for refund", refundRequiredCaptured: "Amount marked for refund",
    refunds: "Processed refunds", refunded: "Refunded amount", bankMatch: "Bank statement match",
    daily: "Daily delivery breakdown", day: "Date (IST)", noDaily: "No accepted paid orders in this window.",
    manualTitle: "Pilot sign-off evidence",
    manualChecks: [
      "Record at least 14 actual service days in the staffed shift log.",
      "Verify at least 97% item fill by units ordered and 99% picking accuracy by units audited.",
      "Verify fulfillment-caused cancellations are 3% or less of accepted paid orders.",
      "Reconcile payments and refunds every day and confirm zero duplicate charges or oversells.",
      "Confirm zero unresolved critical or high-severity incidents and zero uncontained food safety incidents."
    ]
  },
  ta: {
    title: "முன்னோட்டச் செயல்திறன்",
    staging: "கட்டண முன்னோட்டத்திற்கான சூழலில் இந்த அறிக்கை கிடைக்கும். இங்கே சோதனை ஆர்டர்களைச் செயல்பாட்டு மேலோட்டத்தில் பார்க்கலாம்.",
    start: "தொடக்கத் தேதி (IST)", end: "முடிவுத் தேதி (IST)", view: "அறிக்கையைப் பார்", retry: "மீண்டும் முயலுங்கள்",
    range: "தொடக்க மற்றும் முடிவுத் தேதிகள் உட்பட 31 நாட்கள் வரை தேர்ந்தெடுக்கலாம்.",
    invalid: "இந்திய நேரப்படி இன்று அல்லது அதற்கு முன் முடியும், 31 நாட்களுக்கு மிகாத தேதிகளைத் தேர்ந்தெடுங்கள்.",
    loading: "கட்டண முன்னோட்டப் பதிவுகள் ஏற்றப்படுகின்றன…", unavailable: "அறிக்கையை ஏற்ற முடியவில்லை. மீண்டும் முயலுங்கள்.",
    forbidden: "செயலில் உள்ள மைய நிர்வாகிக் கணக்கு தேவை.",
    disabled: "இந்தச் சூழலில் கட்டண முன்னோட்ட அறிக்கை கிடைக்கவில்லை.",
    snapshot: "புதுப்பித்த நேரம் (IST)", window: "அறிக்கைக் காலம் (IST)", noEvidence: "அளவிட ஆர்டர்கள் இல்லை",
    accepted: "ஏற்கப்பட்ட கட்டண ஆர்டர்கள்", acceptedGoal: "இலக்கு ≥200", onTime: "20 நிமிடத்திற்குள் விநியோகம்", onTimeGoal: "இலக்கு ≥90%",
    serviceDays: "உறுதிசெய்த சேவை நாட்கள்", serviceDaysGoal: "இலக்கு ≥14", manual: "பதிவுகளை நேரடியாகச் சரிபார்க்க வேண்டும்",
    provisional: "விநியோகக் காலக்கெடுவுக்குள் உள்ள ஆர்டர்கள் இந்த விகிதத்தை மாற்றக்கூடும்.",
    deliveryTitle: "விநியோகப் பதிவுகள்",
    deliveryNote: "முதல் உறுதிசெய்த கட்டணத்தில் நேரம் தொடங்கும். PIN மூலம் விநியோகம் உறுதிசெய்யப்படும். ஏற்ற பிறகு ரத்தான ஆர்டர்களும் இலக்கைத் தவறியவையாகக் கணக்கிடப்படும்.",
    late: "தாமதமாக விநியோகிக்கப்பட்டவை", cancelled: "ஏற்ற பிறகு ரத்தானவை", overdue: "காலக்கெடு கடந்த நிலுவை",
    withinWindow: "காலக்கெடுவுக்குள் நிலுவை", unverified: "ஆதாரம் இல்லை அல்லது பொருந்தவில்லை",
    activityDays: "ஆர்டர்கள் ஏற்கப்பட்ட நாட்கள்", orderedUnits: "ஆர்டர் செய்யப்பட்ட அலகுகள்", pickedUnits: "தொகுதி ஆதாரத்துடன் சேகரித்த அலகுகள்",
    activityNote: "சேவை நாட்களுக்கு பணிநேரப் பதிவுகளைப் பார்க்கவும். பூர்த்தி மற்றும் சேகரிப்புத் துல்லியத்திற்குச் சரக்கு மற்றும் தணிக்கைப் பதிவுகளைப் பார்க்கவும்.",
    exceptionTitle: "தற்போதைய சிக்கல்கள்", exceptionNote: "தேர்ந்தெடுத்த தேதிகளைப் பொருட்படுத்தாமல், முன்னோட்டத்தில் இன்னும் தீராத சிக்கல்கள்.",
    oldestOverdue: "நீண்ட நேரமாகத் தாமதமான ஆர்டர்கள்", dueAt: "காலக்கெடு (IST)",
    showingOverdue: (shown: string, total: string) => `${total} தாமதமான ஆர்டர்களில் பழைய ${shown} காட்டப்படுகின்றன.`,
    unmatchedCaptures: "இணைக்கப்படாத கட்டணங்கள்", conflictingCaptures: "முரண்பட்ட கட்டணங்கள்",
    lateCaptureRefunds: "ஆய்வு தேவைப்படும் தாமதக் கட்டணத் திருப்பங்கள்", stockHolds: "சரக்குத் தடைகள்",
    recallHolds: "பொருள் திரும்பப்பெறுதல் தடைகள்", unverifiedHandoffs: "உறுதிசெய்யாத விநியோகங்கள்",
    missingPaymentEvidence: "கட்டண ஆதாரமில்லாத ஆர்டர்கள்",
    approvalTitle: "தற்போதைய செயல்பாட்டுக் கட்டுப்பாடுகள்", approvalReady: "ஒப்புதல் பெற்ற எல்லையும் அட்டவணையும் பயன்பாட்டில் உள்ளன",
    approvalReview: "முன்னோட்டக் கட்டுப்பாடுகளைச் சரிபார்க்கவும்", hub: "மையம்", checkout: "ஆர்டர் நிறைவு",
    intake: "ஆர்டர் ஏற்றல்", zone: "விநியோகப் பகுதி", schedule: "அட்டவணைக் கட்டுப்பாடு", enabled: "இயக்கத்தில்",
    disabledControl: "முடக்கப்பட்டுள்ளது", approvedZone: "அங்கீகரித்த பகுதிப் பதிப்பு", currentZone: "தற்போதைய பகுதிப் பதிப்பு",
    approvedSchedule: "அங்கீகரித்த அட்டவணைப் பதிப்பு", currentSchedule: "தற்போதைய அட்டவணைப் பதிப்பு", noRevision: "கிடைக்கவில்லை",
    capacityTitle: "தற்போதைய நேரப்பகுதியின் கொள்ளளவு (IST)", noCapacity: "அளவிட அங்கீகரிக்கப்பட்ட நேரப்பகுதி தற்போது இல்லை.",
    capacityNote: "இந்த மதிப்பீட்டில் செயலில் உள்ள கட்டண ஒதுக்கீடுகள் கணக்கிடப்படும். கட்டணம் செயலாக்கத்தில் இருந்தால் காலாவதியான ஒதுக்கீடும் தொடரலாம்.",
    limit: "நேரப்பகுதி வரம்பு", held: "கட்டண ஒதுக்கீடுகள்", remaining: "மீதமுள்ளது",
    financeTitle: "கட்டணங்களும் திருப்புத் தொகைகளும்",
    financeNote: "பதிவேடு கட்டணங்களையும் முடிந்த திருப்புத் தொகைகளையும் தேர்ந்தெடுத்த காலத்தில் அவற்றின் தேதிப்படி காட்டும். வங்கியில் பணம் பெறப்பட்டதை நிதிக் குழு தனியாக உறுதிசெய்யும்.",
    captures: "உறுதிசெய்த ஆர்டர் கட்டணங்கள்", captured: "ஆர்டர்களுக்காகப் பெறப்பட்ட தொகை", additionalCaptures: "கூடுதல் கட்டணங்கள்",
    refundRequiredCaptures: "திருப்புவதற்காகக் குறிக்கப்பட்ட கட்டணங்கள்", refundRequiredCaptured: "அந்தக் கட்டணங்களின் தொகை",
    refunds: "முடிந்த திருப்பங்கள்", refunded: "திருப்பிய தொகை", bankMatch: "வங்கிக் கணக்கு அறிக்கை ஒப்பீடு",
    daily: "தினசரி விநியோக விவரம்", day: "தேதி (IST)", noDaily: "இந்தக் காலத்தில் கட்டண ஆர்டர்கள் ஏற்கப்படவில்லை.",
    manualTitle: "முன்னோட்ட ஒப்புதலுக்கான ஆதாரம்",
    manualChecks: [
      "பணிநேரப் பதிவில் குறைந்தது 14 உண்மையான சேவை நாட்களைப் பதிவு செய்யுங்கள்.",
      "ஆர்டர் செய்யப்பட்ட அலகுகளில் குறைந்தது 97% பூர்த்தியையும் தணிக்கை அலகுகளில் 99% சேகரிப்புத் துல்லியத்தையும் உறுதிசெய்யுங்கள்.",
      "செயல்பாட்டுக் காரணங்களால் ரத்தானவை ஏற்கப்பட்ட கட்டண ஆர்டர்களில் 3% அல்லது அதற்குக் குறைவு என்பதை உறுதிசெய்யுங்கள்.",
      "கட்டணங்களையும் திருப்புத் தொகைகளையும் தினமும் ஒப்பிட்டு, இரட்டைக் கட்டணமோ இருப்புக்கு மீறிய விற்பனையோ இல்லாததை உறுதிசெய்யுங்கள்.",
      "தீர்க்கப்படாத மிகக் கடுமையான அல்லது கடுமையான சம்பவங்களும் கட்டுப்படுத்தப்படாத உணவுப் பாதுகாப்புச் சம்பவங்களும் இல்லாததை உறுதிசெய்யுங்கள்."
    ]
  }
};

type Report = { state: "loading" } | { state: "ready"; data: PilotOperationsScorecard } |
  { state: "failed"; reason: "forbidden" | "invalid" | "disabled" | "unavailable" };
type PanelLink = { label: string; open: () => void };

function Metrics({ values }: { values: readonly (readonly [string, string | number])[] }) {
  return <dl>{values.map(([label, value]) =>
    <div key={label}><dt>{label}</dt><dd>{value}</dd></div>
  )}</dl>;
}

function ReportContents({ data, language, links }: {
  data: PilotOperationsScorecard; language: Language; links: PanelLink[];
}) {
  const labels = pilotOperationsScorecardCopy[language];
  const locale = language === "ta" ? "ta-IN" : "en-IN";
  const number = new Intl.NumberFormat(locale);
  const percent = new Intl.NumberFormat(locale, { style: "percent", maximumFractionDigits: 2 });
  const date = new Intl.DateTimeFormat(locale, { timeZone: "UTC", dateStyle: "medium" });
  const dateTime = new Intl.DateTimeFormat(locale, { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" });
  const period = date.formatRange(new Date(`${data.startDate}T00:00:00Z`), new Date(`${data.endDate}T00:00:00Z`));
  const { approval, capacity, delivery, evidence, exceptions, finance } = data;
  const count = (value: number) => number.format(value);
  const active = (enabled: boolean) => enabled ? labels.enabled : labels.disabledControl;
  const deliveryDetails = [[labels.onTime, "onTime"], [labels.late, "late"], [labels.cancelled, "cancelled"],
    [labels.overdue, "openOverdue"], [labels.withinWindow, "openWithinWindow"], [labels.unverified, "unverified"]] as const;

  return <>
    <p className="scorecard-observed" role="status">
      <span>{labels.window} <strong>{period}</strong></span>
      <span>{labels.snapshot} <time dateTime={data.observedAt}>{dateTime.format(new Date(data.observedAt))}</time></span>
    </p>
    <ul className="scorecard-highlights">
      <li><p>{labels.accepted}</p><strong>{count(delivery.accepted)}</strong><p>{labels.acceptedGoal}</p></li>
      <li><p>{labels.onTime}</p><strong>{delivery.onTimeBasisPoints === null ? labels.noEvidence :
        percent.format(delivery.onTimeBasisPoints / 10_000)}</strong>
        <p>{labels.onTimeGoal}{delivery.accepted > 0 && ` · ${count(delivery.onTime)} / ${count(delivery.accepted)}`}</p>
      </li>
      <li><p>{labels.serviceDays}</p><strong>{labels.manual}</strong><p>{labels.serviceDaysGoal}</p></li>
    </ul>
    {delivery.openWithinWindow > 0 && <p className="operation-deadline-warning">{labels.provisional}</p>}
    <section className="operation-card operation-overview-worker scorecard-card">
      <h3>{labels.exceptionTitle}</h3><p>{labels.exceptionNote}</p>
      <Metrics values={[
        [labels.overdue, count(exceptions.openOverdue)], [labels.stockHolds, count(exceptions.stockHolds)],
        [labels.recallHolds, count(exceptions.recallHolds)], [labels.unverifiedHandoffs, count(exceptions.unverifiedHandoffs)],
        [labels.missingPaymentEvidence, count(exceptions.missingPaymentEvidence)],
        [labels.unmatchedCaptures, count(exceptions.unmatchedCaptures)], [labels.conflictingCaptures, count(exceptions.conflictingCaptures)],
        [labels.lateCaptureRefunds, count(exceptions.lateCaptureRefunds)]
      ]} />
      {data.overdueOrders.length > 0 && <div className="operation-deadline-backlog">
        <h4>{labels.oldestOverdue}</h4>
        {exceptions.openOverdue > data.overdueOrders.length && <p>
          {labels.showingOverdue(count(data.overdueOrders.length), count(exceptions.openOverdue))}
        </p>}
        <ul>{data.overdueOrders.map(({ orderReference, status, deadlineAt }, index) => <li key={`${orderReference}-${index}`}>
          <code className="order-id">#{orderReference}</code> <strong>{copy[language].orderStatus[status]}</strong>
          <span>{labels.dueAt} <time dateTime={deadlineAt}>{dateTime.format(new Date(deadlineAt))}</time></span>
        </li>)}</ul>
      </div>}
      {links.length > 0 && <div className="operation-actions">
        {links.map(link => <button type="button" className="quiet" key={link.label} onClick={link.open}>{link.label}</button>)}
      </div>}
    </section>
    <section className="operation-card operation-overview-worker scorecard-card">
      <h3>{labels.deliveryTitle}</h3><p>{labels.deliveryNote}</p>
      <Metrics values={deliveryDetails.map(([label, key]) => [label, count(delivery[key])])} />
      <Metrics values={[
        [labels.activityDays, count(evidence.orderActivityDays)], [labels.orderedUnits, count(evidence.orderedUnits)],
        [labels.pickedUnits, count(evidence.pickedUnitsWithLotEvidence)]
      ]} />
      <p>{labels.activityNote}</p>
    </section>
    <section className="operation-card operation-overview-worker scorecard-card">
      <h3>{labels.approvalTitle}</h3><p><strong>{approval.ready ? labels.approvalReady : labels.approvalReview}</strong></p>
      <Metrics values={[
        [labels.hub, active(approval.hubEnabled)], [labels.checkout, active(approval.checkoutEnabled)],
        [labels.intake, active(approval.intakeEnabled)], [labels.zone, active(approval.zoneEnabled)],
        [labels.schedule, active(approval.scheduleEnforced)]
      ]} />
      <Metrics values={[
        [labels.approvedZone, approval.approvedZoneRevision ?? labels.noRevision],
        [labels.currentZone, approval.currentZoneRevision ?? labels.noRevision],
        [labels.approvedSchedule, approval.approvedWindowRevision ?? labels.noRevision],
        [labels.currentSchedule, approval.currentWindowRevision ?? labels.noRevision]
      ]} />
    </section>
    <section className="operation-card operation-overview-worker scorecard-card">
      <h3>{labels.capacityTitle}</h3>
      {capacity ? <>
        <p><time dateTime={capacity.startsAt}>{dateTime.format(new Date(capacity.startsAt))}</time>{" – "}
          <time dateTime={capacity.endsAt}>{dateTime.format(new Date(capacity.endsAt))}</time></p>
        <Metrics values={[
          [labels.limit, count(capacity.orderLimit)], [labels.accepted, count(capacity.accepted)],
          [labels.held, count(capacity.held)], [labels.remaining, count(capacity.remaining)]
        ]} />
        <p>{labels.capacityNote}</p>
      </> : <p>{labels.noCapacity}</p>}
    </section>
    <section className="operation-card operation-overview-worker scorecard-card">
      <h3>{labels.financeTitle}</h3><p>{labels.financeNote}</p>
      <Metrics values={[
        [labels.captures, count(finance.confirmedCaptures)], [labels.captured, formatPrice(finance.confirmedCapturePaise, language)],
        [labels.refundRequiredCaptures, count(finance.refundRequiredCaptures)],
        [labels.refundRequiredCaptured, formatPrice(finance.refundRequiredCapturePaise, language)],
        [labels.additionalCaptures, count(finance.additionalCaptures)], [labels.refunds, count(finance.processedRefunds)],
        [labels.refunded, formatPrice(finance.processedRefundPaise, language)], [labels.bankMatch, labels.manual]
      ]} />
    </section>
    <section className="operation-card scorecard-card" aria-labelledby="pilot-scorecard-daily">
      <h3 id="pilot-scorecard-daily">{labels.daily}</h3>
      {delivery.accepted === 0 ? <p>{labels.noDaily}</p> : <div className="scorecard-table-scroll" tabIndex={0}
        role="region" aria-labelledby="pilot-scorecard-daily">
        <table aria-labelledby="pilot-scorecard-daily">
          <thead><tr><th scope="col">{labels.day}</th><th scope="col">{labels.accepted}</th>
            {deliveryDetails.map(([label]) => <th scope="col" key={label}>{label}</th>)}
          </tr></thead>
          <tbody>{data.days.filter(day => day.accepted > 0).map(day => <tr key={day.serviceDate}>
            <th scope="row"><time dateTime={day.serviceDate}>{date.format(new Date(`${day.serviceDate}T00:00:00Z`))}</time></th>
            <td>{count(day.accepted)}</td>
            {deliveryDetails.map(([, key]) => <td key={key}>{count(day[key])}</td>)}
          </tr>)}</tbody>
        </table>
      </div>}
    </section>
    <section className="operation-card scorecard-card">
      <h3>{labels.manualTitle}</h3>
      <ul>{labels.manualChecks.map(check => <li key={check}>{check}</li>)}</ul>
    </section>
  </>;
}

function LiveScorecard({ client, language, links }: { client: SupabaseClient; language: Language; links: PanelLink[] }) {
  const [request, setRequest] = useState(defaultPilotOperationsDateRange);
  const [report, setReport] = useState<Report>({ state: "loading" });
  const [invalid, setInvalid] = useState(false);
  const labels = pilotOperationsScorecardCopy[language];
  const today = pilotOperationsDateToday();
  const busy = report.state === "loading";

  useEffect(() => {
    const controller = new AbortController();
    void (async () => {
      try {
        const { data, error } = await client.rpc("get_pilot_operations_scorecard", {
          p_start_date: request.startDate, p_end_date: request.endDate
        }).abortSignal(controller.signal);
        if (controller.signal.aborted) return;
        if (error) {
          if (error.message === "pilot_scorecard_disabled") setReport({ state: "failed", reason: "disabled" });
          else if (error.message === "invalid_request") setReport({ state: "failed", reason: "invalid" });
          else if (error.code === "42501") setReport({ state: "failed", reason: "forbidden" });
          else setReport({ state: "failed", reason: "unavailable" });
          return;
        }
        setReport({ state: "ready", data: decodePilotOperationsScorecard(data, request) });
      } catch {
        if (!controller.signal.aborted) setReport({ state: "failed", reason: "unavailable" });
      }
    })();
    return () => controller.abort();
  }, [client, request]);

  function load(range: PilotOperationsDateRange) {
    setInvalid(false);
    setReport({ state: "loading" });
    setRequest(range);
  }

  function view(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy) return;
    const form = new FormData(event.currentTarget);
    const range = { startDate: String(form.get("start") ?? ""), endDate: String(form.get("end") ?? "") };
    if (!isPilotOperationsDateRangeValid(range, today)) {
      setInvalid(true);
      return;
    }
    load(range);
  }

  return <div className="scorecard-report">
    <form className="operation-form" onSubmit={view} aria-describedby="pilot-scorecard-range">
      <label>{labels.start}<input name="start" type="date" max={today} defaultValue={request.startDate} required
        disabled={busy} aria-invalid={invalid} /></label>
      <label>{labels.end}<input name="end" type="date" max={today} defaultValue={request.endDate} required
        disabled={busy} aria-invalid={invalid} /></label>
      <button type="submit" className="quiet" disabled={busy}>{labels.view}</button>
    </form>
    <p id="pilot-scorecard-range" className="scorecard-hint">{labels.range}</p>
    {invalid && <p className="error" role="alert">{labels.invalid}</p>}
    {busy && <p role="status">{labels.loading}</p>}
    {report.state === "failed" && <div className="operation-actions">
      <p className="error" role="alert">{labels[report.reason]}</p>
      {report.reason === "unavailable" && <button type="button" className="quiet" onClick={() => load({ ...request })}>
        {labels.retry}
      </button>}
    </div>}
    {report.state === "ready" && <ReportContents data={report.data} language={language} links={links} />}
  </div>;
}

export function PilotOperationsScorecardPanel({ client, language, links }: {
  client?: SupabaseClient; language: Language; links: PanelLink[];
}) {
  const labels = pilotOperationsScorecardCopy[language];
  return <section className="operation-queue" aria-labelledby="pilot-scorecard-title">
    <h2 id="pilot-scorecard-title">{labels.title}</h2>
    {client ? <LiveScorecard client={client} language={language} links={links} /> :
      <p className="operation-card scorecard-card">{labels.staging}</p>}
  </section>;
}
