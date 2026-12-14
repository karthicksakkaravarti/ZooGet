"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import { isInventoryLotDateReference, type Language } from "@zooget/core";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { stockFromInput } from "./admin-model";
import {
  countSnapshotMatches, cycleCountFailure, parseCycleCount, parseCycleCountHistory, parseCycleCountLots, parseCycleCountSnapshot,
  type CycleCount, type CycleCountFailure, type CycleCountLot, type CycleCountSnapshot
} from "./inventory-cycle-count-model";

export const inventoryCycleCountCopy = {
  en: {
    title: "Inventory cycle counts", search: "Search by product or lot code", find: "Find lots", refresh: "Refresh counts",
    lots: "Sellable lots", loading: "Loading inventory counts…", noLots: "No eligible lots match this search.",
    noHistory: "No counts recorded.", record: "Record shelf count", history: "Count history", lotHistory: "View lot history",
    allHistory: "Show all counts", latest: "Latest 50 records", close: "Close", back: "Back", reload: "Reload lot snapshot",
    catalog: "Catalog stock", reserved: "Units reserved by checkout", unseparated: "Accepted order units still on shelf",
    expectedShelf: "Expected shelf count", counted: "Counted shelf units", target: "Calculated catalog stock",
    before: "Catalog stock before approval", after: "Approved catalog stock",
    allocatedShortage: "Accepted order units missing from shelf", unavailable: "Unavailable",
    countHelp: "Count sellable units physically on the shelf, including units reserved by checkout and accepted units still on the shelf. Leave out quarantined goods and the units already set aside for orders.",
    discrepancyHelp: "An open discrepancy or unverified allocation can block a stock change. The count can still be recorded with its evidence.",
    reason: "Count reason", reference: "Count evidence reference", approvalReference: "Approval evidence reference",
    reviewReport: "Review count", confirmReport: "Confirm record count", reviewApproval: "Review stock decrease",
    confirmApproval: "Confirm stock decrease", retry: "Retry same request",
    previewReport: "Confirm the physical count and evidence. Recording a count leaves catalog stock unchanged.",
    previewApproval: "Confirm the catalog stock decrease against the current lot and its obligations. Existing order allocations and checkout holds stay in place.",
    approved: "Stock decrease approved", pending: "Awaiting a second admin", logged: "Count recorded for review",
    self: "Another admin must approve a count that you recorded.",
    reportSaved: "Shelf count recorded.", approvalSaved: "Stock decrease approved and recorded.",
    referenceHelp: "Use a short internal reference from the signed count or approval record.",
    busy: "Saving…", at: "Snapshot taken",
    errors: {
      forbidden: "This account cannot access this cycle-count action.",
      mfa_required: "Verify your staff sign-in before using cycle counts.",
      invalid_cycle_count: "Enter a whole shelf count, a reason, and a valid internal evidence reference.",
      stale_cycle_count: "Stock, reservations, or picking activity changed. Reload the lot and record a fresh physical count.",
      request_conflict: "A different update has been recorded. Refresh count history before continuing.",
      lot_not_eligible: "The lot is no longer eligible for this inventory update.",
      cycle_count_self_approval: "A different active admin must approve this count.",
      cycle_count_unverified_allocations: "Order or checkout allocations need verification before stock can be changed.",
      cycle_count_open_discrepancy: "Work the open stock discrepancy before adjusting this lot.",
      cycle_count_not_adjustable: "The count supports no stock decrease.",
      cycle_count_reserved_stock: "The decrease would leave less stock than the units reserved by checkout.",
      unknown: "ZooGet couldn’t confirm this update. Retry the same request."
    },
    loadError: "Inventory evidence could not be loaded.", invalidSearch: "Enter up to 120 characters without line breaks."
  },
  ta: {
    title: "இருப்பு எண்ணிக்கை", search: "பொருள் அல்லது தொகுதிக் குறியீட்டைத் தேடுங்கள்", find: "தொகுதிகளைத் தேடு",
    refresh: "எண்ணிக்கைகளைப் புதுப்பி", lots: "விற்பனைக்குத் தகுதியான தொகுதிகள்", loading: "இருப்பு எண்ணிக்கைகள் ஏற்றப்படுகின்றன…",
    noLots: "இந்தத் தேடலுக்குத் தகுதியான தொகுதிகள் இல்லை.", noHistory: "எண்ணிக்கைகள் எதுவும் பதிவாகவில்லை.",
    record: "அலமாரி இருப்பைப் பதிவுசெய்", history: "எண்ணிக்கை வரலாறு", lotHistory: "தொகுதி வரலாற்றைப் பார்",
    allHistory: "அனைத்து எண்ணிக்கைகளையும் காட்டு", latest: "சமீபத்திய 50 பதிவுகள்", close: "மூடு", back: "பின்செல்",
    reload: "தொகுதி விவரங்களை மீண்டும் ஏற்று",
    catalog: "பட்டியலிலுள்ள இருப்பு", reserved: "வாங்குவதற்கு ஒதுக்கப்பட்ட அலகுகள்",
    unseparated: "ஏற்ற ஆர்டர்களுக்கான அலமாரியில் உள்ள அலகுகள்", expectedShelf: "எதிர்பார்க்கப்படும் அலமாரி இருப்பு",
    counted: "எண்ணப்பட்ட அலமாரி அலகுகள்", target: "கணக்கிட்ட பட்டியல் இருப்பு",
    before: "ஒப்புதலுக்கு முந்தைய பட்டியல் இருப்பு", after: "ஒப்புதல் அளிக்கப்பட்ட பட்டியல் இருப்பு",
    allocatedShortage: "ஏற்ற ஆர்டர்களுக்காக அலமாரியில் குறைந்த அலகுகள்", unavailable: "கிடைக்கவில்லை",
    countHelp: "அலமாரியில் விற்பனைக்குத் தகுதியான அலகுகளை எண்ணுங்கள். வாங்குவதற்கு ஒதுக்கியதும் ஏற்ற ஆர்டர்களுக்காக அலமாரியில் இருப்பதும் இதில் சேரும். தனிமைப்படுத்திய மற்றும் ஆர்டர்களுக்காகத் தனியாக வைத்த அலகுகளைச் சேர்க்க வேண்டாம்.",
    discrepancyHelp: "தீர்க்கப்படாத இருப்பு வேறுபாடு அல்லது சரிபார்க்கப்படாத ஒதுக்கீடு இருப்பு மாற்றத்தைத் தடுக்கலாம். ஆதாரத்துடன் எண்ணிக்கையைப் பதிவுசெய்யலாம்.",
    reason: "எண்ணிக்கைக்கான காரணம்", reference: "எண்ணிக்கை ஆதாரக் குறியீடு", approvalReference: "ஒப்புதல் ஆதாரக் குறியீடு",
    reviewReport: "எண்ணிக்கையைச் சரிபார்", confirmReport: "எண்ணிக்கைப் பதிவை உறுதிசெய்",
    reviewApproval: "இருப்புக் குறைப்பைச் சரிபார்", confirmApproval: "இருப்புக் குறைப்பை உறுதிசெய்",
    retry: "அதே கோரிக்கையை மீண்டும் முயல்",
    previewReport: "நேரில் எண்ணிய அலகுகளையும் ஆதாரத்தையும் உறுதிசெய்யவும். இந்தப் பதிவு பட்டியல் இருப்பை மாற்றாது.",
    previewApproval: "தற்போதைய தொகுதியையும் அதன் ஒதுக்கீடுகளையும் பார்த்து இருப்புக் குறைப்பை உறுதிசெய்யவும். ஆர்டர்களுக்கும் வாங்குவதற்கும் உள்ள ஒதுக்கீடுகள் தொடரும்.",
    approved: "இருப்புக் குறைப்புக்கு ஒப்புதல் அளிக்கப்பட்டது", pending: "மற்றொரு நிர்வாகியின் ஒப்புதல் நிலுவையில் உள்ளது",
    logged: "ஆய்வுக்காக எண்ணிக்கை பதிவானது", self: "நீங்கள் பதிவுசெய்த எண்ணிக்கைக்கு வேறொரு நிர்வாகி ஒப்புதல் அளிக்க வேண்டும்.",
    reportSaved: "அலமாரி இருப்பு எண்ணிக்கை பதிவானது.", approvalSaved: "இருப்புக் குறைப்பு உறுதிசெய்யப்பட்டுப் பதிவானது.",
    referenceHelp: "கையொப்பமிட்ட எண்ணிக்கை அல்லது ஒப்புதல் பதிவிலுள்ள சுருக்கமான உள் குறியீட்டைப் பயன்படுத்தவும்.",
    busy: "சேமிக்கப்படுகிறது…", at: "பதிவு எடுத்த நேரம்",
    errors: {
      forbidden: "இந்தக் கணக்கிற்கு இருப்பு எண்ணிக்கைச் செயலைச் செய்ய அனுமதி இல்லை.",
      mfa_required: "இருப்பு எண்ணிக்கையைப் பயன்படுத்தப் பணியாளர் உள்நுழைவைச் சரிபார்க்கவும்.",
      invalid_cycle_count: "அலமாரி இருப்பை முழு எண்ணாக உள்ளிட்டு, காரணத்தையும் செல்லுபடியான உள் ஆதாரக் குறியீட்டையும் சேர்க்கவும்.",
      stale_cycle_count: "இருப்பு, ஒதுக்கீடுகள் அல்லது பொருள் எடுக்கும் நிலை மாறியுள்ளது. தொகுதி விவரங்களை மீண்டும் ஏற்றி, நேரில் மறுபடியும் எண்ணவும்.",
      request_conflict: "வேறொரு புதுப்பிப்பு பதிவாகியுள்ளது. தொடரும் முன் எண்ணிக்கை வரலாற்றைப் புதுப்பிக்கவும்.",
      lot_not_eligible: "இந்த இருப்புப் புதுப்பிப்பிற்குத் தொகுதி இப்போது தகுதியற்றது.",
      cycle_count_self_approval: "மற்றொரு செயலில் உள்ள நிர்வாகி இந்த எண்ணிக்கைக்கு ஒப்புதல் அளிக்க வேண்டும்.",
      cycle_count_unverified_allocations: "இருப்பை மாற்றுவதற்கு முன் ஆர்டர் மற்றும் வாங்கும் ஒதுக்கீடுகளைச் சரிபார்க்க வேண்டும்.",
      cycle_count_open_discrepancy: "இந்தத் தொகுதியின் இருப்பை மாற்றுவதற்கு முன் நிலுவையிலுள்ள வேறுபாட்டைச் சரிசெய்யவும்.",
      cycle_count_not_adjustable: "இருப்பைக் குறைக்க வேண்டியதை இந்த எண்ணிக்கை காட்டவில்லை.",
      cycle_count_reserved_stock: "இவ்வளவு குறைத்தால் வாங்குவதற்கு ஒதுக்கப்பட்ட அலகுகளைவிடக் குறைவான இருப்பே இருக்கும்.",
      unknown: "இந்தப் புதுப்பிப்பை உறுதிசெய்ய முடியவில்லை. அதே கோரிக்கையை மீண்டும் முயலவும்."
    },
    loadError: "இருப்பு ஆதாரத்தை ஏற்ற முடியவில்லை.", invalidSearch: "வரி இடைவெளியின்றி 120 எழுத்துகள் வரை உள்ளிடவும்."
  }
};

type Labels = (typeof inventoryCycleCountCopy)[Language];
type Scope = { client: SupabaseClient; hubSlug: string; actorId: string; language: Language };
type Load<T> = { kind: "loading" } | { kind: "error"; code: CycleCountFailure } | { kind: "ready"; data: T };
type Editor = { kind: "report"; lot: CycleCountLot } | { kind: "approve"; count: CycleCount };
type Pending =
  | { kind: "report"; requestId: string; snapshot: CycleCountSnapshot; countedUnits: number; reason: string; reference: string }
  | { kind: "approve"; requestId: string; count: CycleCount; reference: string };

function formatDate(date: string, language: Language) {
  return new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    dateStyle: "medium", timeStyle: "short", timeZone: "Asia/Kolkata"
  }).format(new Date(date));
}

function Comparison({ labels, baseline, counted, approved }: {
  labels: Labels;
  baseline: Pick<CycleCount, "expectedUnits" | "reservedUnits" | "unseparatedOrderUnits" | "expectedShelfUnits">;
  counted?: number;
  approved?: number;
}) {
  const target = counted === undefined || baseline.unseparatedOrderUnits === null ? null :
    Math.max(0, counted - baseline.unseparatedOrderUnits);
  const shortage = counted === undefined || baseline.unseparatedOrderUnits === null ? 0 :
    Math.max(0, baseline.unseparatedOrderUnits - counted);
  return <dl className="operation-drop-off">
    <div><dt>{approved === undefined ? labels.catalog : labels.before}</dt><dd>{baseline.expectedUnits}</dd></div>
    <div><dt>{labels.reserved}</dt><dd>{baseline.reservedUnits}</dd></div>
    <div><dt>{labels.unseparated}</dt><dd>{baseline.unseparatedOrderUnits ?? labels.unavailable}</dd></div>
    <div><dt>{labels.expectedShelf}</dt><dd>{baseline.expectedShelfUnits ?? labels.unavailable}</dd></div>
    {counted !== undefined && <div><dt>{labels.counted}</dt><dd>{counted}</dd></div>}
    {shortage > 0 && <div><dt>{labels.allocatedShortage}</dt><dd>{shortage}</dd></div>}
    {approved !== undefined && <div><dt>{labels.after}</dt><dd>{approved}</dd></div>}
    {approved === undefined && target !== null && target < baseline.expectedUnits &&
      <div><dt>{labels.target}</dt><dd>{target}</dd></div>}
  </dl>;
}

function LoadMessage({ label, result }: { label: Labels; result: Load<unknown> }) {
  return result.kind === "loading" ? <p role="status">{label.loading}</p>
    : result.kind === "error" ? <p className="error" role="alert">
      {result.code === "unknown" ? label.loadError : label.errors[result.code]}
    </p> : null;
}

function CycleCountEditor({ client, hubSlug, actorId, language, editor, onClose, onSaved }: Scope & {
  editor: Editor;
  onClose: () => void;
  onSaved: (kind: Pending["kind"]) => void;
}) {
  const labels = inventoryCycleCountCopy[language];
  const lot = editor.kind === "report" ? editor.lot : editor.count;
  const [snapshot, setSnapshot] = useState<Load<CycleCountSnapshot>>({ kind: "loading" });
  const [revision, setRevision] = useState(0);
  const [review, setReview] = useState<Pending>();
  const [draft, setDraft] = useState<Pending>();
  const [failure, setFailure] = useState<CycleCountFailure>();
  const [busy, setBusy] = useState(false);
  const [retry, setRetry] = useState(false);
  const sending = useRef(false);
  const mounted = useRef(false);
  const heading = useRef<HTMLHeadingElement>(null);

  useEffect(() => {
    mounted.current = true;
    heading.current?.focus();
    return () => { mounted.current = false; };
  }, []);

  useEffect(() => {
    const controller = new AbortController();
    void (async () => {
      try {
        const { data, error } = await client.rpc("inventory_cycle_count_lot_v1", { p_hub_slug: hubSlug, p_lot_id: lot.lotId })
          .abortSignal(AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]));
        if (controller.signal.aborted) return;
        const detail = !error && parseCycleCountSnapshot(data, lot.lotId);
        setSnapshot(detail && detail.productId === lot.productId ? { kind: "ready", data: detail }
          : { kind: "error", code: cycleCountFailure(error) });
      } catch {
        if (!controller.signal.aborted) setSnapshot({ kind: "error", code: "unknown" });
      }
    })();
    return () => controller.abort();
  }, [client, hubSlug, lot.lotId, lot.productId, revision]);

  function reload() {
    setReview(undefined);
    setDraft(undefined);
    setFailure(undefined);
    setSnapshot({ kind: "loading" });
    setRevision(value => value + 1);
  }

  function preview(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (sending.current || snapshot.kind !== "ready") return;
    const fields = new FormData(event.currentTarget);
    const reference = String(fields.get("reference") ?? "").replace(/^ +| +$/g, "");
    if (!isInventoryLotDateReference(reference)) { setFailure("invalid_cycle_count"); return; }
    let proposed: Pending;
    if (editor.kind === "report") {
      const counted = stockFromInput(String(fields.get("counted") ?? ""));
      const reason = String(fields.get("reason") ?? "").replace(/^ +| +$/g, "");
      if (counted === null || [...reason].length < 3 || [...reason].length > 240 || /[\p{Cc}\p{Cs}]/u.test(reason)) {
        setFailure("invalid_cycle_count");
        return;
      }
      proposed = { kind: "report", requestId: crypto.randomUUID(), snapshot: snapshot.data, countedUnits: counted, reason, reference };
    } else {
      if (!countSnapshotMatches(editor.count, snapshot.data) || editor.count.reportedBy === actorId) return;
      proposed = { kind: "approve", requestId: crypto.randomUUID(), count: editor.count, reference };
    }
    setReview(proposed);
    setFailure(undefined);
  }

  async function save(request: Pending) {
    if (sending.current) return;
    sending.current = true;
    setBusy(true);
    setFailure(undefined);
    const params = request.kind === "report" ? {
      p_lot_id: request.snapshot.lotId, p_expected_catalog_revision: request.snapshot.catalogRevision,
      p_expected_activity_revision: request.snapshot.activityRevision, p_counted_units: request.countedUnits,
      p_reason: request.reason, p_evidence_reference: request.reference
    } : {
      p_count_id: request.count.countId, p_expected_catalog_revision: request.count.catalogRevision,
      p_approval_reference: request.reference
    };
    try {
      const rpc = request.kind === "report" ? "report_inventory_cycle_count_v1" : "approve_inventory_cycle_count_v1";
      const { data, error } = await client.rpc(rpc, { p_hub_slug: hubSlug, p_request_id: request.requestId, ...params })
        .abortSignal(AbortSignal.timeout(20_000));
      if (!mounted.current) return;
      if (error) {
        const code = cycleCountFailure(error);
        setFailure(code);
        setRetry(code === "unknown");
        if (code !== "unknown") setReview(undefined);
        return;
      }
      const recorded = Array.isArray(data) && data.length === 1 ? parseCycleCount(data[0]) : null;
      const matching = recorded && (request.kind === "report"
        ? recorded.lotId === request.snapshot.lotId && recorded.productId === request.snapshot.productId &&
          recorded.catalogRevision === request.snapshot.catalogRevision && recorded.activityRevision === request.snapshot.activityRevision &&
          recorded.expectedUnits === request.snapshot.expectedUnits && recorded.reservedUnits === request.snapshot.reservedUnits &&
          recorded.unseparatedOrderUnits === request.snapshot.unseparatedOrderUnits && recorded.countedUnits === request.countedUnits &&
          recorded.reportedBy === actorId && recorded.reason === request.reason && recorded.evidenceReference === request.reference
        : recorded.countId === request.count.countId && recorded.lotId === request.count.lotId &&
          recorded.catalogRevision === request.count.catalogRevision && recorded.activityRevision === request.count.activityRevision &&
          recorded.approval?.approvedBy === actorId && recorded.approval.approvalReference === request.reference &&
          recorded.approval.approvedUnits === request.count.targetUnits);
      if (!matching) {
        setFailure("unknown");
        setRetry(true);
        return;
      }
      onSaved(request.kind);
    } catch {
      if (mounted.current) {
        setFailure("unknown");
        setRetry(true);
      }
    } finally {
      sending.current = false;
      if (mounted.current) setBusy(false);
    }
  }

  const detail = snapshot.kind === "ready" ? snapshot.data : undefined;
  const mismatched = editor.kind === "approve" && detail && !countSnapshotMatches(editor.count, detail);
  const canEnter = detail && !mismatched && (!failure || failure === "invalid_cycle_count");
  return <section className="operation-card" aria-label={editor.kind === "report" ? labels.record : labels.reviewApproval} aria-busy={busy}>
    <div className="operation-card-heading">
      <h3 ref={heading} tabIndex={-1}>{language === "ta" ? lot.nameTa : lot.nameEn} <span className="order-id">{lot.lotCode}</span></h3>
      {!retry && <button type="button" className="quiet" disabled={busy} onClick={onClose}>{labels.close}</button>}
    </div>
    <LoadMessage label={labels} result={snapshot} />
    {busy && <p role="status">{labels.busy}</p>}
    {failure && <p className="error" role="alert">{labels.errors[failure]}</p>}
    {mismatched && <p className="error" role="alert">{labels.errors.stale_cycle_count}</p>}
    {detail && <p>{labels.at} <time dateTime={detail.asOf}>{formatDate(detail.asOf, language)}</time></p>}
    {detail && <Comparison labels={labels} baseline={detail} counted={review?.kind === "report" ? review.countedUnits
      : editor.kind === "approve" ? editor.count.countedUnits : undefined} />}
    {detail && editor.kind === "report" && (!detail.allocationsVerified || detail.openDiscrepancy) && <p>{labels.discrepancyHelp}</p>}
    {(snapshot.kind === "error" || (failure && !retry && failure !== "invalid_cycle_count")) &&
      <button type="button" className="quiet" disabled={busy} onClick={reload}>{labels.reload}</button>}
    {review ? <div className="operation-refund-review">
      <p>{review.kind === "report" ? labels.previewReport : labels.previewApproval}</p>
      {review.kind === "report" && <p>{labels.reason} · {review.reason}</p>}
      <p>{review.kind === "report" ? labels.reference : labels.approvalReference} · {review.reference}</p>
      <div className="operation-actions">
        <button type="button" className="primary" disabled={busy} onClick={() => void save(review)}>
          {retry ? labels.retry : review.kind === "report" ? labels.confirmReport : labels.confirmApproval}
        </button>
        {!retry && <button type="button" className="quiet" disabled={busy} onClick={() => {
          setDraft(review);
          setReview(undefined);
        }}>{labels.back}</button>}
      </div>
    </div> : canEnter && <form className="operation-form" onSubmit={preview}>
      {editor.kind === "report" && <>
        <p>{labels.countHelp}</p>
        <label>{labels.counted}<input name="counted" inputMode="numeric" type="number" min="0" max="2147483647" step="1"
          required defaultValue={draft?.kind === "report" ? draft.countedUnits : undefined} /></label>
        <label>{labels.reason}<input name="reason" minLength={3} required autoComplete="off"
          defaultValue={draft?.kind === "report" ? draft.reason : undefined} /></label>
      </>}
      <label>{editor.kind === "report" ? labels.reference : labels.approvalReference}
        <input name="reference" required autoComplete="off" spellCheck={false} defaultValue={draft?.reference} />
      </label>
      <p>{labels.referenceHelp}</p>
      <button type="submit" className="primary">{editor.kind === "report" ? labels.reviewReport : labels.reviewApproval}</button>
    </form>}
  </section>;
}

export function InventoryCycleCounts({ client, hubSlug, actorId, language, mayApprove }: Scope & { mayApprove: boolean }) {
  const labels = inventoryCycleCountCopy[language];
  const [filter, setFilter] = useState("");
  const [search, setSearch] = useState("");
  const [historyLot, setHistoryLot] = useState<CycleCountLot>();
  const [revision, setRevision] = useState(0);
  const [lots, setLots] = useState<Load<CycleCountLot[]>>({ kind: "loading" });
  const [history, setHistory] = useState<Load<CycleCount[]>>({ kind: "loading" });
  const [editor, setEditor] = useState<Editor>();
  const [notice, setNotice] = useState<Pending["kind"]>();
  const [searchInvalid, setSearchInvalid] = useState(false);

  useEffect(() => {
    const controller = new AbortController();
    void (async () => {
      try {
        const { data, error } = await client.rpc("hub_inventory_cycle_count_lots_v1", { p_hub_slug: hubSlug, p_search: search })
          .abortSignal(AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]));
        if (controller.signal.aborted) return;
        const rows = !error && parseCycleCountLots(data);
        setLots(rows ? { kind: "ready", data: rows } : { kind: "error", code: cycleCountFailure(error) });
      } catch {
        if (!controller.signal.aborted) setLots({ kind: "error", code: "unknown" });
      }
    })();
    return () => controller.abort();
  }, [client, hubSlug, revision, search]);

  useEffect(() => {
    const controller = new AbortController();
    void (async () => {
      try {
        const { data, error } = await client.rpc("hub_inventory_cycle_counts_v1", { p_hub_slug: hubSlug, p_lot_id: historyLot?.lotId ?? null })
          .abortSignal(AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]));
        if (controller.signal.aborted) return;
        const rows = !error && parseCycleCountHistory(data);
        setHistory(rows && (!historyLot || rows.every(row => row.lotId === historyLot.lotId)) ? { kind: "ready", data: rows }
          : { kind: "error", code: cycleCountFailure(error) });
      } catch {
        if (!controller.signal.aborted) setHistory({ kind: "error", code: "unknown" });
      }
    })();
    return () => controller.abort();
  }, [client, hubSlug, historyLot, revision]);

  const scope = { client, hubSlug, actorId, language };
  if (editor) return <CycleCountEditor key={editor.kind === "report" ? editor.lot.lotId : editor.count.countId}
    {...scope} editor={editor} onClose={() => setEditor(undefined)} onSaved={kind => {
      setEditor(undefined);
      setNotice(kind);
      setHistory({ kind: "loading" });
      setRevision(value => value + 1);
    }} />;

  return <section className="operation-queue" aria-label={labels.title}>
    <h2>{labels.title}</h2>
    {notice && <p role="status">{notice === "report" ? labels.reportSaved : labels.approvalSaved}</p>}
    <button type="button" className="quiet" onClick={() => {
      setLots({ kind: "loading" });
      setHistory({ kind: "loading" });
      setRevision(value => value + 1);
      setNotice(undefined);
    }}>{labels.refresh}</button>
    <section className="operation-queue" aria-label={labels.lots}>
      <h3>{labels.lots}</h3>
      <form className="operation-form" onSubmit={event => {
        event.preventDefault();
        const query = filter.trim();
        const invalid = [...query].length > 120 || /[\p{Cc}\p{Cs}]/u.test(query);
        setSearchInvalid(invalid);
        if (!invalid && query !== search) {
          setLots({ kind: "loading" });
          setSearch(query);
        }
      }}>
        <label>{labels.search}<input type="search" value={filter} onChange={event => setFilter(event.target.value)} /></label>
        <button type="submit" className="quiet">{labels.find}</button>
        {searchInvalid && <p className="error" role="alert">{labels.invalidSearch}</p>}
      </form>
      <LoadMessage label={labels} result={lots} />
      {lots.kind === "ready" && (lots.data.length === 0 ? <p>{labels.noLots}</p> : <ul className="operation-list">
        {lots.data.map(lot => <li key={lot.lotId} className="operation-card">
          <h4>{language === "ta" ? lot.nameTa : lot.nameEn} <span className="order-id">{lot.lotCode}</span></h4>
          <div className="operation-actions">
            <button type="button" className="quiet" onClick={() => {
              if (historyLot?.lotId !== lot.lotId) setHistory({ kind: "loading" });
              setHistoryLot(lot);
              setEditor({ kind: "report", lot });
              setNotice(undefined);
            }}>{labels.record}</button>
            <button type="button" className="quiet" onClick={() => {
              if (historyLot?.lotId !== lot.lotId) {
                setHistory({ kind: "loading" });
                setHistoryLot(lot);
              }
            }}>{labels.lotHistory}</button>
          </div>
        </li>)}
      </ul>)}
    </section>
    <section className="operation-queue" aria-label={labels.history}>
      <h3>{labels.history}</h3>
      {historyLot ? <div className="operation-actions">
        <strong>{language === "ta" ? historyLot.nameTa : historyLot.nameEn} · {historyLot.lotCode}</strong>
        <button type="button" className="quiet" onClick={() => {
          setHistory({ kind: "loading" });
          setHistoryLot(undefined);
        }}>{labels.allHistory}</button>
      </div> : <p>{labels.latest}</p>}
      <LoadMessage label={labels} result={history} />
      {history.kind === "ready" && (history.data.length === 0 ? <p>{labels.noHistory}</p> : <ul className="operation-list">
        {history.data.map(count => <li key={count.countId} className="operation-card">
          <div className="operation-card-heading">
            <h4>{language === "ta" ? count.nameTa : count.nameEn} <span className="order-id">{count.lotCode}</span></h4>
            <time dateTime={count.reportedAt}>{formatDate(count.reportedAt, language)}</time>
          </div>
          <p>{count.approval ? labels.approved : count.blockReason ? labels.logged : labels.pending}</p>
          <Comparison labels={labels} baseline={count} counted={count.countedUnits} approved={count.approval?.approvedUnits} />
          <p>{labels.reason} · {count.reason}</p>
          <p>{labels.reference} · {count.evidenceReference}</p>
          {count.approval && <p>{labels.approvalReference} · {count.approval.approvalReference} ·{" "}
            <time dateTime={count.approval.approvedAt}>{formatDate(count.approval.approvedAt, language)}</time>
          </p>}
          {count.blockReason && <p>{labels.errors[count.blockReason]}</p>}
          {mayApprove && !count.approval && !count.blockReason && (count.reportedBy === actorId ? <p>{labels.self}</p> :
            <button type="button" className="quiet" onClick={() => {
              setEditor({ kind: "approve", count });
              setNotice(undefined);
            }}>{labels.reviewApproval}</button>)}
        </li>)}
      </ul>)}
    </section>
  </section>;
}
