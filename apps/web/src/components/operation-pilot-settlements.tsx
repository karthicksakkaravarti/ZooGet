"use client";

import { useEffect, useState, type FormEvent } from "react";
import {
  formatPrice, PilotSettlementError, type Language, type PilotSettlementBatch, type PilotSettlementReport,
  type PilotSettlementRow, type createStorefrontClient
} from "@zooget/core";

export const pilotSettlementCopy = {
  en: {
    title: "Pilot settlements", date: "Settlement date (IST)", view: "View report", reportDay: "Report for",
    loading: "Checking Razorpay settlements…", empty: "No settlement entries were linked to pilot payments on this date.",
    unavailable: "The settlement report could not be loaded. Try again.",
    disabled: "Pilot settlement reporting is disabled.",
    limit: "Razorpay returned more entries than this report can verify. Review this date in Razorpay.",
    forbidden: "An active hub admin account is required to view this report.",
    invalid: "Choose a valid settlement date.",
    batches: "Razorpay batches", entries: "Pilot-linked entries", settlement: "Batch",
    utr: "Bank transfer reference (UTR)", noUtr: "Reference unavailable",
    bank: "Compare the batch amount and UTR with the bank statement to confirm receipt.",
    batchAmount: "Razorpay batch amount", pilotNet: "Net linked to pilot", unattributedNet: "Unattributed net",
    unattributedRows: "Unattributed entries in these batches",
    batchMismatch: "Batch evidence differs. Review the batch in Razorpay.",
    openCase: "Review payment case", gross: "Gross", fees: "Fees", tax: "Tax", net: "Net",
    previous: "Previous", next: "Next",
    showing: (first: number, last: number, total: number) => `Showing ${first}–${last} of ${total} pilot-linked entries`,
    rowStatus: { matched: "Matched", needs_review: "Needs review", pending: "Pending" },
    batchStatus: { created: "Created by Razorpay", processed: "Processed by Razorpay", failed: "Razorpay settlement failed" },
    kind: { payment: "Payment", refund: "Refund", other: "Adjustment or other entry" },
    reason: {
      ledger_conflict: "The ZooGet payment or refund needs review.",
      missing_refund: "This Razorpay refund has no verified ZooGet refund record.",
      value_mismatch: "Razorpay and ZooGet disagree on the payment or refund details.",
      adjustment: "Check this adjustment against its ZooGet case.",
      on_hold: "Razorpay is holding this entry.",
      awaiting_settlement: "Razorpay settlement is pending.",
      batch_mismatch: "Check the associated Razorpay batch."
    }
  },
  ta: {
    title: "முன்னோடித் திட்ட பணப் பட்டுவாடா", date: "பட்டுவாடா தேதி (IST)", view: "அறிக்கையைப் பார்", reportDay: "அறிக்கை தேதி",
    loading: "Razorpay பட்டுவாடா பதிவுகள் சரிபார்க்கப்படுகின்றன…",
    empty: "இந்தத் தேதியில் முன்னோடித் திட்டக் கட்டணங்களுடன் இணைந்த பட்டுவாடா பதிவுகள் இல்லை.",
    unavailable: "பட்டுவாடா அறிக்கையை ஏற்ற முடியவில்லை. மீண்டும் முயலுங்கள்.",
    disabled: "முன்னோடித் திட்ட பட்டுவாடா அறிக்கை முடக்கப்பட்டுள்ளது.",
    limit: "Razorpay வழங்கிய பதிவுகளின் எண்ணிக்கை சரிபார்ப்பு வரம்பை மீறியது. இந்தத் தேதியை Razorpay தளத்தில் ஆய்வு செய்யுங்கள்.",
    forbidden: "இந்த அறிக்கையைப் பார்க்க, மைய நிர்வாகியின் செயலில் உள்ள கணக்கு தேவை.",
    invalid: "சரியான பட்டுவாடா தேதியைத் தேர்ந்தெடுங்கள்.",
    batches: "Razorpay பட்டுவாடா தொகுப்புகள்", entries: "முன்னோடித் திட்டத்துடன் இணைந்த பதிவுகள்",
    settlement: "தொகுப்பு", utr: "வங்கிப் பரிமாற்றக் குறிப்பு (UTR)",
    noUtr: "Razorpay குறிப்பு கிடைக்கவில்லை",
    bank: "பணம் பெறப்பட்டதை உறுதிப்படுத்த, தொகுப்பின் தொகையையும் UTR குறிப்பையும் வங்கிக் கணக்கு அறிக்கையுடன் ஒப்பிடுங்கள்.",
    batchAmount: "Razorpay தொகுப்பின் தொகை", pilotNet: "முன்னோடித் திட்டத்துடன் இணைந்த நிகரத் தொகை",
    unattributedNet: "இணைக்கப்படாத நிகரத் தொகை", unattributedRows: "இந்தத் தொகுப்புகளில் இணைக்கப்படாத பதிவுகள்",
    batchMismatch: "தொகுப்பின் ஆதார விவரங்கள் வேறுபடுகின்றன. Razorpay தளத்தில் ஆய்வு செய்யுங்கள்.",
    openCase: "கட்டணப் பதிவை ஆய்வு செய்", gross: "மொத்தத் தொகை", fees: "கட்டணம்", tax: "வரி", net: "நிகரத் தொகை",
    previous: "முந்தையவை", next: "அடுத்தவை",
    showing: (first: number, last: number, total: number) => `${total} பதிவுகளில் ${first} முதல் ${last} வரை காட்டப்படுகின்றன`,
    rowStatus: { matched: "பொருந்துகிறது", needs_review: "ஆய்வு தேவை", pending: "நிலுவையில்" },
    batchStatus: {
      created: "Razorpay உருவாக்கியது", processed: "Razorpay செயலாக்கியது", failed: "Razorpay பட்டுவாடா தோல்வியடைந்தது"
    },
    kind: { payment: "கட்டணம்", refund: "திருப்புத் தொகை", other: "சரிசெய்தல் அல்லது வேறு பதிவு" },
    reason: {
      ledger_conflict: "ZooGet கட்டணம் அல்லது திருப்புத் தொகையை ஆய்வு செய்ய வேண்டும்.",
      missing_refund: "இந்த Razorpay திருப்புத் தொகைக்கு சரிபார்க்கப்பட்ட ZooGet பதிவு இல்லை.",
      value_mismatch: "Razorpay மற்றும் ZooGet கட்டணம் அல்லது திருப்புத் தொகை விவரங்கள் வேறுபடுகின்றன.",
      adjustment: "இந்தச் சரிசெய்தலை அதன் ZooGet பதிவுடன் ஒப்பிடுங்கள்.",
      on_hold: "Razorpay இந்தப் பதிவை நிறுத்தி வைத்துள்ளது.",
      awaiting_settlement: "Razorpay பட்டுவாடா நிலுவையில் உள்ளது.",
      batch_mismatch: "இணைந்த Razorpay தொகுப்பை ஆய்வு செய்யுங்கள்."
    }
  }
};

type Report = { state: "idle" | "loading" } | { state: "failed"; code: PilotSettlementError["code"] } |
  { state: "ready"; data: PilotSettlementReport };
const istDay = new Intl.DateTimeFormat("en-CA", {
  timeZone: "Asia/Kolkata", year: "numeric", month: "2-digit", day: "2-digit"
});
const pageSize = 25;

function MoneyDetails({ values, language }: { values: ReadonlyArray<readonly [string, number]>; language: Language }) {
  return <dl>{values.map(([label, paise]) =>
    <div key={label}><dt>{label}</dt><dd>{formatPrice(paise, language)}</dd></div>
  )}</dl>;
}

function SettlementBatch({ batch, language }: { batch: PilotSettlementBatch; language: Language }) {
  const labels = pilotSettlementCopy[language];
  return <li className="operation-card operation-overview-worker">
    <div className="operation-card-heading">
      <h3>{labels.settlement} <code className="order-id">{batch.id}</code></h3>
      <span className="operation-test-label">{labels.batchStatus[batch.status]}</span>
    </div>
    <MoneyDetails language={language}
      values={[[labels.batchAmount, batch.merchantAmountPaise], [labels.pilotNet, batch.pilotNetPaise],
        [labels.unattributedNet, batch.unattributedNetPaise]]} />
    <p>{labels.utr} <strong>{batch.utr ?? labels.noUtr}</strong></p>
    {batch.mismatch && <p className="error">{labels.batchMismatch}</p>}
  </li>;
}

function SettlementEntry({ row, language, openCase }: {
  row: PilotSettlementRow;
  language: Language;
  openCase: (id: string) => void;
}) {
  const labels = pilotSettlementCopy[language];
  return <li className="operation-card operation-overview-worker">
    <div className="operation-card-heading">
      <h3>{labels.kind[row.kind]} <code className="order-id">#{row.caseId.slice(0, 8).toUpperCase()}</code></h3>
      <span className="operation-test-label">{labels.rowStatus[row.status]}</span>
    </div>
    <MoneyDetails language={language}
      values={[[labels.gross, row.grossPaise], [labels.fees, row.feePaise], [labels.tax, row.taxPaise], [labels.net, row.netPaise]]} />
    {row.settlementId && <p>{labels.settlement} <code className="order-id">{row.settlementId}</code></p>}
    {row.reason && <p>{labels.reason[row.reason]}</p>}
    {row.status === "needs_review" && <div className="operation-actions">
      <button type="button" className="quiet" onClick={() => openCase(row.caseId)}>{labels.openCase}</button>
    </div>}
  </li>;
}

export function PilotSettlementPanel({ storefront, accessToken, language, openCase }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  openCase: (id: string) => void;
}) {
  const labels = pilotSettlementCopy[language];
  const [selection, setSelection] = useState<{ day: string; accessToken: string }>();
  const [report, setReport] = useState<Report>({ state: "idle" });
  const [offset, setOffset] = useState(0);
  const today = istDay.format(new Date());
  const scopedReport = selection?.accessToken === accessToken ? report : { state: "idle" as const };
  const busy = scopedReport.state === "loading";

  useEffect(() => {
    if (!selection || selection.accessToken !== accessToken) return;
    let active = true;
    void storefront.getPilotSettlementReport(selection.day, accessToken).then(data => {
      if (active) setReport({ state: "ready", data });
    }, (error: unknown) => {
      if (active) setReport({ state: "failed", code: error instanceof PilotSettlementError ? error.code : "unknown" });
    });
    return () => { active = false; };
  }, [storefront, selection, accessToken]);

  function view(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy) return;
    const day = new FormData(event.currentTarget).get("day");
    if (typeof day !== "string" || !day) return;
    setOffset(0);
    setReport({ state: "loading" });
    setSelection({ day, accessToken });
  }

  const errors: Partial<Record<PilotSettlementError["code"], string>> = {
    settlement_disabled: labels.disabled, settlement_limit: labels.limit,
    unauthorized: labels.forbidden,
    forbidden: labels.forbidden, invalid_request: labels.invalid
  };
  const data = scopedReport.state === "ready" ? scopedReport.data : undefined;
  const rows = data?.rows ?? [];
  const lastEntry = Math.min(offset + pageSize, rows.length);
  const locale = language === "ta" ? "ta-IN" : "en-IN";
  const number = new Intl.NumberFormat(locale);
  const reportDate = new Intl.DateTimeFormat(locale, { timeZone: "Asia/Kolkata", dateStyle: "medium" });
  return <section className="operation-queue" aria-label={labels.title} aria-busy={busy}>
    <h2>{labels.title}</h2>
    <form className="operation-form" onSubmit={view}>
      <label>{labels.date}<input name="day" type="date" defaultValue={today} max={today} disabled={busy} required /></label>
      <button type="submit" className="quiet" disabled={busy}>{labels.view}</button>
    </form>
    {busy && <p role="status">{labels.loading}</p>}
    {scopedReport.state === "failed" && <p className="error" role="alert">{errors[scopedReport.code] ?? labels.unavailable}</p>}
    {data && <p role="status">{labels.reportDay} <time dateTime={data.day}>{reportDate.format(new Date(`${data.day}T00:00:00+05:30`))}</time></p>}
    {data && (rows.length ? <>
      {data.batches.length > 0 && <>
        <h3>{labels.batches}</h3>
        <p className="admin-help">{labels.bank}</p>
        {data.unattributedRowCount > 0 && <p>{labels.unattributedRows} <strong>{number.format(data.unattributedRowCount)}</strong>
          {" · "}{labels.unattributedNet} <strong>{formatPrice(data.unattributedNetPaise, language)}</strong></p>}
        <ul className="operation-list">{data.batches.map(batch => <SettlementBatch key={batch.id} batch={batch} language={language} />)}</ul>
      </>}
      <h3>{labels.entries}</h3>
      {rows.length > pageSize && <p role="status">{labels.showing(offset + 1, lastEntry, rows.length)}</p>}
      <ul className="operation-list">{rows.slice(offset, lastEntry).map((row, index) =>
        <SettlementEntry key={offset + index} row={row} language={language} openCase={openCase} />
      )}</ul>
      {rows.length > pageSize && <div className="operation-actions">
        <button type="button" className="quiet" disabled={offset === 0} onClick={() => setOffset(offset - pageSize)}>{labels.previous}</button>
        <button type="button" className="quiet" disabled={lastEntry === rows.length}
          onClick={() => setOffset(offset + pageSize)}>{labels.next}</button>
      </div>}
    </> : <p role="status">{labels.empty}</p>)}
  </section>;
}
