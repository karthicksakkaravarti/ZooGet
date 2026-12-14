"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import { isInventoryLotDateReference, type Language } from "@zooget/core";
import { useCallback, useEffect, useRef, useState, type FormEvent } from "react";
import {
  financeVerificationInIst, parsePrivacyReviewList, parsePrivacyReviewReferences, parsePrivacyReviewRow, privacyReviewActions,
  privacyReviewFailure, privacyReviewPageSize,
  type DisputeStatus, type PrivacyReferenceKind, type PrivacyReviewAccess, type PrivacyReviewAction, type PrivacyReviewFailure, type PrivacyReviewRow
} from "./pilot-deletion-review-model";

export const privacyReviewCopy = {
  en: {
    title: "Privacy review", loading: "Checking account deletion reviews…", empty: "There are no account deletion requests to review.",
    intro: "Review current orders, support and financial obligations before approving the next step of account deletion. Finance and Operations reviews require different staff members.",
    refresh: "Refresh review queue", refreshSnapshot: "Refresh this snapshot", back: "Back to review queue",
    next: "Next page", first: "First page", previous: "Previous references", more: "More references", references: "References",
    referenceKind: "Reference type", noReferences: "No references of this type.", referenceError: "The references could not be loaded.",
    referenceKinds: { order: "Orders", support_case: "Support cases", recall: "Product recalls", provider_order: "Provider orders",
      provider_payment: "Provider payments", provider_receipt: "Provider receipts" },
    accessLost: "Access to the privacy review has changed.", checkAccess: "Check review access",
    saved: "Review update recorded.", submit: "Confirm review action", retry: "Retry the same review action", busy: "Recording review…",
    requested: "Requested", updated: "Last review update", finance: "Finance review", operations: "Operations review", awaiting: "Pending",
    blockers: "Current blockers", noBlockers: "No current blockers", reference: "Internal evidence reference",
    referenceHelp: "Use the internal reference from the review record. Leave customer and payment details out of this reference.",
    dispute: "Dispute review result", settlement: "Settlement review result", recallFollowup: "Recall follow-up result",
    evidenceTime: "Finance verification date and time (IST)",
    choose: "Choose a result", disputeStatuses: { clear: "Clear", open: "Open", unknown: "Unknown" },
    states: { requested: "Requested", under_review: "Under review", ready_for_erasure: "Approved for next step" },
    actions: { start_review: "Start review", record_finance: "Record Finance review", record_operations: "Record Operations review",
      mark_ready: "Approve next step" },
    actionDetails: {
      start_review: "Move this request into review. Existing customer orders and account access continue.",
      record_finance: "Record when you checked the Finance evidence and confirm the dispute and settlement results. An open or unknown result blocks approval.",
      record_operations: "Review the current account deletion snapshot and record the result of any product recall follow-up.",
      mark_ready: "Approve this case for the next step of account deletion. Erasure takes place separately."
    },
    blockedBy: {
      open_holds: "Open checkout holds", unbound_payments: "Unbound payments", bound_payments_without_capture: "Payments without a verified capture",
      ambiguous_captures: "Captures needing review", unresolved_refunds: "Unresolved refunds", open_fulfillment: "Orders still in fulfillment",
      open_support: "Open support cases", staff_conflicts: "Staff access conflicts", dispute_holds: "Dispute holds",
      settlement_holds: "Settlement holds", recall_followup_holds: "Recall follow-up holds",
      finance_review_required: "Finance review required", operations_review_required: "Operations review required",
      disposition_approval_missing: "Approved data disposition policy required"
    },
    errors: {
      forbidden: "This account no longer has access to this review action.", mfa_required: "Verify your staff sign-in before opening privacy reviews.",
      invalid_request: "Check the internal evidence reference and any required review results and verification time.",
      request_conflict: "The saved request conflicts with this action. Review the latest snapshot before continuing.",
      stale_review: "The review or its obligations changed. Check the current snapshot before submitting again.",
      review_blocked: "This action is blocked by the current review or outstanding obligations.",
      deletion_unavailable: "The privacy review is unavailable with the current pilot settings.", request_not_found: "This request is no longer in the review queue.",
      unknown: "ZooGet couldn’t confirm the update. Retry the same review action."
    },
    loadError: "Account deletion reviews could not be loaded."
  },
  ta: {
    title: "தனியுரிமை ஆய்வு", loading: "கணக்கு நீக்க ஆய்வுகள் சரிபார்க்கப்படுகின்றன…", empty: "ஆய்வு செய்யக் கணக்கு நீக்கக் கோரிக்கைகள் இல்லை.",
    intro: "கணக்கு நீக்கத்தின் அடுத்த கட்டத்திற்கு ஒப்புதல் அளிக்கும் முன் தற்போதைய ஆர்டர்கள், உதவி மற்றும் நிதிப் பொறுப்புகளை ஆய்வு செய்யவும். நிதி மற்றும் செயல்பாட்டு ஆய்வுகளை வெவ்வேறு பணியாளர்கள் செய்ய வேண்டும்.",
    refresh: "ஆய்வுப் பட்டியலைப் புதுப்பி", refreshSnapshot: "இந்த ஆய்வு விவரங்களைப் புதுப்பி", back: "ஆய்வுப் பட்டியலுக்குத் திரும்பவும்",
    next: "அடுத்த பக்கம்", first: "முதல் பக்கம்", previous: "முந்தைய குறிப்புகள்", more: "மேலும் குறிப்புகள்", references: "குறிப்புகள்",
    referenceKind: "குறிப்பின் வகை", noReferences: "இந்த வகைக்கான குறிப்புகள் இல்லை.", referenceError: "குறிப்புகளை ஏற்ற முடியவில்லை.",
    referenceKinds: { order: "ஆர்டர்கள்", support_case: "உதவிக் கோரிக்கைகள்", recall: "பொருட்களைத் திரும்பப்பெறும் பதிவுகள்", provider_order: "கட்டண வழங்குநரின் ஆர்டர்கள்",
      provider_payment: "வழங்குநரின் கட்டணங்கள்", provider_receipt: "வழங்குநரின் பற்றுச்சீட்டுகள்" },
    accessLost: "தனியுரிமை ஆய்வுக்கான அணுகல் மாறியுள்ளது.", checkAccess: "ஆய்வுக்கான அணுகலைச் சரிபார்",
    saved: "ஆய்வுப் புதுப்பிப்பு பதிவானது.", submit: "ஆய்வு நடவடிக்கையை உறுதிசெய்",
    retry: "அதே ஆய்வு நடவடிக்கையை மீண்டும் முயல்", busy: "ஆய்வு பதிவுசெய்யப்படுகிறது…",
    requested: "கோரிக்கை நேரம்", updated: "கடைசியாகப் புதுப்பித்த நேரம்", finance: "நிதி ஆய்வு", operations: "செயல்பாட்டு ஆய்வு", awaiting: "நிலுவையில் உள்ளது",
    blockers: "தற்போதைய தடைகள்", noBlockers: "தற்போது தடைகள் ஏதுமில்லை", reference: "உள் ஆதாரக் குறியீடு",
    referenceHelp: "ஆய்வுப் பதிவிலுள்ள உள் குறியீட்டைப் பயன்படுத்தவும். வாடிக்கையாளர் மற்றும் கட்டண விவரங்களை இதில் சேர்க்க வேண்டாம்.",
    dispute: "சர்ச்சை ஆய்வின் முடிவு", settlement: "பணத் தீர்வு ஆய்வின் முடிவு", recallFollowup: "பொருள் திரும்பப்பெறும் நடவடிக்கையின் முடிவு",
    evidenceTime: "நிதிச் சரிபார்ப்பு தேதி மற்றும் நேரம் (IST)",
    choose: "முடிவைத் தேர்வுசெய்", disputeStatuses: { clear: "தடை இல்லை", open: "நிலுவையில் உள்ளது", unknown: "தெரியவில்லை" },
    states: { requested: "கோரிக்கை பெறப்பட்டது", under_review: "ஆய்வில் உள்ளது", ready_for_erasure: "அடுத்த கட்டத்திற்கு ஒப்புதல்" },
    actions: { start_review: "ஆய்வைத் தொடங்கு", record_finance: "நிதி ஆய்வைப் பதிவுசெய்", record_operations: "செயல்பாட்டு ஆய்வைப் பதிவுசெய்",
      mark_ready: "அடுத்த கட்டத்திற்கு ஒப்புதல் அளி" },
    actionDetails: {
      start_review: "இந்தக் கோரிக்கையை ஆய்வுக்கு நகர்த்தவும். தற்போதைய ஆர்டர்களும் வாடிக்கையாளரின் கணக்கு அணுகலும் தொடரும்.",
      record_finance: "நிதி ஆதாரத்தைச் சரிபார்த்த நேரத்தைப் பதிவுசெய்து சர்ச்சை மற்றும் பணத் தீர்வு முடிவுகளை உறுதிசெய்யவும். நிலுவையான அல்லது தெரியாத முடிவு ஒப்புதலைத் தடுக்கும்.",
      record_operations: "தற்போதைய கணக்கு நீக்க ஆய்வு விவரங்களைப் பார்த்து பொருட்களைத் திரும்பப்பெறும் நடவடிக்கையின் முடிவைப் பதிவுசெய்யவும்.",
      mark_ready: "கணக்கு நீக்கத்தின் அடுத்த கட்டத்திற்கு இந்தக் கோரிக்கையை அங்கீகரிக்கவும். தரவு நீக்கம் தனியாக நடைபெறும்."
    },
    blockedBy: {
      open_holds: "வாங்குவதற்காக நிலுவையில் உள்ள ஒதுக்கீடுகள்", unbound_payments: "இணைக்கப்படாத கட்டணங்கள்",
      bound_payments_without_capture: "வரவு உறுதியாகாத கட்டணங்கள்", ambiguous_captures: "ஆய்வு தேவைப்படும் வரவுகள்", unresolved_refunds: "நிலுவை பணத்திருப்பல்கள்",
      open_fulfillment: "நிறைவேற்றப்படாத ஆர்டர்கள்", open_support: "தீராத உதவிக் கோரிக்கைகள்", staff_conflicts: "பணியாளர் அணுகல் முரண்பாடுகள்",
      dispute_holds: "சர்ச்சைத் தடைகள்", settlement_holds: "பணத் தீர்வுத் தடைகள்", recall_followup_holds: "பொருட்களைத் திரும்பப்பெறும் நடவடிக்கையின் தடைகள்",
      finance_review_required: "நிதி ஆய்வு தேவை", operations_review_required: "செயல்பாட்டு ஆய்வு தேவை",
      disposition_approval_missing: "தரவைக் கையாள அங்கீகரிக்கப்பட்ட கொள்கை தேவை"
    },
    errors: {
      forbidden: "இந்தக் கணக்கிற்கு இந்த ஆய்வு நடவடிக்கைக்கான அணுகல் தற்போது இல்லை.",
      mfa_required: "தனியுரிமை ஆய்வைத் திறப்பதற்கு முன் பணியாளர் உள்நுழைவைச் சரிபார்க்கவும்.",
      invalid_request: "உள் ஆதாரக் குறியீட்டையும் தேவையான ஆய்வு முடிவுகளையும் சரிபார்ப்பு நேரத்தையும் சரிபார்க்கவும்.",
      request_conflict: "சேமித்த கோரிக்கை இந்த நடவடிக்கையுடன் முரண்படுகிறது. தொடர்வதற்கு முன் சமீபத்திய விவரங்களை ஆய்வு செய்யவும்.",
      stale_review: "ஆய்வு அல்லது நிலுவைப் பொறுப்புகள் மாறியுள்ளன. மீண்டும் அனுப்புவதற்கு முன் தற்போதைய விவரங்களைச் சரிபார்க்கவும்.",
      review_blocked: "தற்போதைய ஆய்வு அல்லது நிலுவைப் பொறுப்புகளால் இந்த நடவடிக்கை தடுக்கப்பட்டுள்ளது.",
      deletion_unavailable: "தற்போதைய முன்னோட்ட அமைப்புகளில் தனியுரிமை ஆய்வு கிடைக்கவில்லை.",
      request_not_found: "இந்தக் கோரிக்கை தற்போது ஆய்வுப் பட்டியலில் இல்லை.",
      unknown: "புதுப்பிப்பை உறுதிசெய்ய முடியவில்லை. அதே ஆய்வு நடவடிக்கையை மீண்டும் முயலவும்."
    },
    loadError: "கணக்கு நீக்க ஆய்வுகளை ஏற்ற முடியவில்லை."
  }
};

type Labels = (typeof privacyReviewCopy)[Language];
type Queue = { kind: "loading" } | { kind: "error"; code: PrivacyReviewFailure } | { kind: "ready"; rows: PrivacyReviewRow[] };
type Cursor = Pick<PrivacyReviewRow, "requestId" | "requestedAt">;
type Selection = { requestId: string; action?: PrivacyReviewAction };
type Editor = { row: PrivacyReviewRow; action?: PrivacyReviewAction };
type Attempt = Editor & { action: PrivacyReviewAction; operationId: string; evidenceReference: string | null;
  disputeStatus: DisputeStatus | null; settlementStatus: DisputeStatus | null; evidenceVerifiedAt: string | null;
  recallFollowupStatus: DisputeStatus | null };

function ReviewSummary({ row, labels, dates }: { row: PrivacyReviewRow; labels: Labels; dates: Intl.DateTimeFormat }) {
  return <>
    <dl className="operation-drop-off">
      <div><dt>{labels.requested}</dt><dd><time dateTime={row.requestedAt}>{dates.format(new Date(row.requestedAt))}</time></dd></div>
      <div><dt>{labels.updated}</dt><dd><time dateTime={row.updatedAt}>{dates.format(new Date(row.updatedAt))}</time></dd></div>
      <div><dt>{labels.finance}</dt><dd>{row.financeReviewedAt
        ? <time dateTime={row.financeReviewedAt}>{dates.format(new Date(row.financeReviewedAt))}</time> : labels.awaiting}</dd></div>
      <div><dt>{labels.operations}</dt><dd>{row.operationsReviewedAt
        ? <time dateTime={row.operationsReviewedAt}>{dates.format(new Date(row.operationsReviewedAt))}</time> : labels.awaiting}</dd></div>
    </dl>
    {row.blockers.length ? <>
      <p>{labels.blockers}</p>
      <ul aria-label={labels.blockers}>{row.blockers.map(blocker => <li key={blocker.name}>
        {labels.blockedBy[blocker.name]} · {blocker.count}
      </li>)}</ul>
    </> : <p>{labels.noBlockers}</p>}
  </>;
}

function ReviewReferences({ client, hubSlug, requestId, finance, labels, onAccessLost }: {
  client: SupabaseClient; hubSlug: string; requestId: string; finance: boolean; labels: Labels; onAccessLost: () => void;
}) {
  const [kind, setKind] = useState<PrivacyReferenceKind>("order");
  const [offset, setOffset] = useState(0);
  const [result, setResult] = useState<ReturnType<typeof parsePrivacyReviewReferences>>();
  const kinds: readonly PrivacyReferenceKind[] = finance
    ? ["order", "support_case", "recall", "provider_order", "provider_payment", "provider_receipt"] : ["order", "support_case", "recall"];

  useEffect(() => {
    const controller = new AbortController();
    void (async () => {
      try {
        const { data, error } = await client.rpc("hub_pilot_account_deletion_review_detail_v1", {
          p_hub_slug: hubSlug, p_request_id: requestId, p_kind: kind, p_offset: offset
        }).abortSignal(AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]));
        if (controller.signal.aborted) return;
        if (error) {
          const code = privacyReviewFailure(error);
          if (code === "forbidden" || code === "mfa_required") onAccessLost();
          else setResult(null);
        } else setResult(parsePrivacyReviewReferences(data, kind));
      } catch {
        if (!controller.signal.aborted) setResult(null);
      }
    })();
    return () => controller.abort();
  }, [client, hubSlug, kind, offset, onAccessLost, requestId]);

  return <section className="operation-queue" aria-label={labels.references} aria-busy={result === undefined}>
    <h4>{labels.references}</h4>
    <div className="operation-form">
      <label>{labels.referenceKind}<select aria-label={labels.referenceKind} value={kind} onChange={event => {
        const next = kinds.find(value => value === event.target.value);
        if (next && next !== kind) { setKind(next); setOffset(0); setResult(undefined); }
      }}>{kinds.map(value => <option key={value} value={value}>{labels.referenceKinds[value]}</option>)}</select></label>
    </div>
    {result === undefined ? <p role="status">{labels.loading}</p> : result === null ? <p role="alert" className="error">{labels.referenceError}</p> :
      result.references.length ? <ul>{result.references.map(reference => <li key={reference}><code className="order-id">{reference}</code></li>)}</ul>
        : <p>{labels.noReferences}</p>}
    {result && (offset > 0 || result.hasMore) && <div className="operation-actions">
      {offset > 0 && <button type="button" className="quiet" onClick={() => {
        setResult(undefined); setOffset(value => value - privacyReviewPageSize);
      }}>{labels.previous}</button>}
      {result.hasMore && <button type="button" className="quiet" onClick={() => {
        setResult(undefined); setOffset(value => value + privacyReviewPageSize);
      }}>{labels.more}</button>}
    </div>}
  </section>;
}

export function PilotDeletionReview({ client, hubSlug, language, access, onAccessLost }: {
  client: SupabaseClient; hubSlug: string; language: Language; access: PrivacyReviewAccess; onAccessLost: () => void;
}) {
  const [queue, setQueue] = useState<Queue>({ kind: "loading" });
  const [editor, setEditor] = useState<Editor>();
  const [unknownAttempt, setUnknownAttempt] = useState<Attempt>();
  const [notice, setNotice] = useState<PrivacyReviewFailure | "saved">();
  const [busy, setBusy] = useState(false);
  const reading = useRef<AbortController>(null);
  const mounted = useRef(false);
  const sending = useRef(false);
  const cursor = useRef<Cursor | null>(null);
  const labels = privacyReviewCopy[language];
  const dates = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    dateStyle: "medium", timeStyle: "short", timeZone: "Asia/Kolkata"
  });

  const load = useCallback(async (selection?: Selection, before = cursor.current) => {
    reading.current?.abort();
    const controller = new AbortController();
    reading.current = controller;
    cursor.current = before;
    setEditor(undefined);
    setQueue({ kind: "loading" });
    try {
      const { data, error } = await client.rpc("hub_pilot_account_deletion_reviews_v1", {
        p_hub_slug: hubSlug, p_before_requested_at: before?.requestedAt ?? null, p_before_request_id: before?.requestId ?? null
      })
        .abortSignal(AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]));
      if (controller.signal.aborted) return;
      if (error) {
        const code = privacyReviewFailure(error);
        if (code === "forbidden" || code === "mfa_required") onAccessLost();
        else setQueue({ kind: "error", code });
        return;
      }
      const rows = parsePrivacyReviewList(data);
      if (!rows) { setQueue({ kind: "error", code: "unknown" }); return; }
      setQueue({ kind: "ready", rows });
      if (selection) {
        const row = rows.find(item => item.requestId === selection.requestId);
        if (row && (!selection.action || privacyReviewActions(row, { finance: access.finance, operations: access.operations }).includes(selection.action))) {
          setEditor({ row, action: selection.action });
        } else setNotice(row ? "stale_review" : "request_not_found");
      }
    } catch {
      if (!controller.signal.aborted) setQueue({ kind: "error", code: "unknown" });
    }
  }, [access.finance, access.operations, client, hubSlug, onAccessLost]);

  useEffect(() => {
    mounted.current = true;
    void load();
    return () => {
      mounted.current = false;
      reading.current?.abort();
    };
  }, [load]);

  async function save(attempt: Attempt) {
    if (sending.current) return;
    sending.current = true;
    setBusy(true);
    setNotice(undefined);
    let refresh = false;
    try {
      const { data, error } = await client.rpc("review_pilot_account_deletion_v1", {
        p_request_id: attempt.row.requestId, p_action: attempt.action, p_operation_id: attempt.operationId,
        p_expected_updated_at: attempt.row.updatedAt, p_expected_snapshot_revision: attempt.row.snapshotRevision,
        p_evidence_reference: attempt.evidenceReference, p_dispute_status: attempt.disputeStatus,
        p_settlement_status: attempt.settlementStatus, p_evidence_verified_at: attempt.evidenceVerifiedAt,
        p_recall_followup_status: attempt.recallFollowupStatus
      }).abortSignal(AbortSignal.timeout(20_000));
      if (!mounted.current) return;
      if (error) {
        const code = privacyReviewFailure(error);
        if (code === "forbidden" || code === "mfa_required") { onAccessLost(); return; }
        if (code === "unknown") setUnknownAttempt(attempt);
        else {
          setUnknownAttempt(undefined);
          refresh = code !== "invalid_request";
        }
        setNotice(code);
        return;
      }
      const row = Array.isArray(data) && data.length === 1 ? parsePrivacyReviewRow(data[0]) : null;
      if (!row || row.requestId !== attempt.row.requestId || row.status === "requested" ||
          (attempt.action === "record_finance" && !row.financeReviewedAt) ||
          (attempt.action === "record_operations" && !row.operationsReviewedAt)) {
        setUnknownAttempt(attempt);
        setNotice("unknown");
        return;
      }
      setNotice("saved");
      setUnknownAttempt(undefined);
      refresh = true;
    } catch {
      if (mounted.current) {
        setUnknownAttempt(attempt);
        setNotice("unknown");
      }
    } finally {
      sending.current = false;
      if (mounted.current) {
        setBusy(false);
        if (refresh) void load();
      }
    }
  }

  function confirm(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!editor?.action || unknownAttempt || sending.current) return;
    const fields = new FormData(event.currentTarget);
    const evidenceReference = editor.action === "record_finance" || editor.action === "record_operations"
      ? String(fields.get("reference") ?? "").replace(/^ +| +$/g, "") : null;
    const disputeStatus = (["clear", "open", "unknown"] as const).find(status => status === fields.get("dispute")) ?? null;
    const settlementStatus = (["clear", "open", "unknown"] as const).find(status => status === fields.get("settlement")) ?? null;
    const recallFollowupStatus = (["clear", "open", "unknown"] as const).find(status => status === fields.get("recallFollowup")) ?? null;
    const evidenceVerifiedAt = editor.action === "record_finance" ? financeVerificationInIst(String(fields.get("verifiedAt") ?? "")) : null;
    if ((evidenceReference !== null && !isInventoryLotDateReference(evidenceReference)) ||
        (editor.action === "record_finance" && (!disputeStatus || !settlementStatus || !evidenceVerifiedAt)) ||
        (editor.action === "record_operations" && !recallFollowupStatus)) {
      setNotice("invalid_request");
      return;
    }
    void save({ row: editor.row, action: editor.action, operationId: crypto.randomUUID(), evidenceReference,
      disputeStatus, settlementStatus, evidenceVerifiedAt, recallFollowupStatus });
  }

  return <section className="operation-queue" aria-label={labels.title} aria-busy={busy || queue.kind === "loading"}>
    <h2>{labels.title}</h2>
    <p>{labels.intro}</p>
    {notice && (notice === "saved" ? <p role="status">{labels.saved}</p> : <p role="alert" className="error">{labels.errors[notice]}</p>)}
    {editor ? <div className="operation-card">
      <div className="operation-card-heading">
        <h3>{editor.action ? labels.actions[editor.action] : labels.states[editor.row.status]}</h3>
        <span className="order-id">{editor.row.requestId}</span>
      </div>
      <ReviewSummary row={editor.row} labels={labels} dates={dates} />
      <ReviewReferences client={client} hubSlug={hubSlug} requestId={editor.row.requestId} finance={access.finance}
        labels={labels} onAccessLost={onAccessLost} />
      {editor.action && <p>{labels.actionDetails[editor.action]}</p>}
      {unknownAttempt ? <button type="button" className="primary" disabled={busy} onClick={() => void save(unknownAttempt)}>
        {busy ? labels.busy : labels.retry}
      </button> : <>
        {editor.action && <form className="operation-form" onSubmit={confirm}>
          {editor.action === "record_finance" && <>
            {(["dispute", "settlement"] as const).map(check => <label key={check}>{labels[check]}
              <select name={check} aria-label={labels[check]} required defaultValue="" disabled={busy}>
                <option value="" disabled>{labels.choose}</option>
                {(["clear", "open", "unknown"] as const).map(status => <option key={status} value={status}>{labels.disputeStatuses[status]}</option>)}
              </select>
            </label>)}
            <label>{labels.evidenceTime}<input name="verifiedAt" type="datetime-local" step="1" required disabled={busy} /></label>
          </>}
          {editor.action === "record_operations" && <label>{labels.recallFollowup}<select name="recallFollowup"
            aria-label={labels.recallFollowup} required defaultValue="" disabled={busy}>
            <option value="" disabled>{labels.choose}</option>
            {(["clear", "open", "unknown"] as const).map(status => <option key={status} value={status}>{labels.disputeStatuses[status]}</option>)}
          </select></label>}
          {(editor.action === "record_finance" || editor.action === "record_operations") && <>
            <label>{labels.reference}<input name="reference" required autoComplete="off" spellCheck={false} disabled={busy} /></label>
            <p>{labels.referenceHelp}</p>
          </>}
          <button type="submit" className="primary" disabled={busy}>{busy ? labels.busy : labels.submit}</button>
        </form>}
        <div className="operation-actions">
          <button type="button" className="quiet" disabled={busy} onClick={() => {
            setNotice(undefined);
            void load({ requestId: editor.row.requestId, action: editor.action });
          }}>{labels.refreshSnapshot}</button>
          <button type="button" className="quiet" disabled={busy} onClick={() => { setEditor(undefined); setNotice(undefined); }}>{labels.back}</button>
        </div>
      </>}
    </div> : <>
      <button type="button" className="quiet" disabled={queue.kind === "loading"} onClick={() => {
        setNotice(undefined);
        void load();
      }}>{labels.refresh}</button>
      {cursor.current && <button type="button" className="quiet" disabled={queue.kind === "loading"} onClick={() => {
        setNotice(undefined);
        void load(undefined, null);
      }}>{labels.first}</button>}
      {queue.kind === "loading" && <p role="status">{labels.loading}</p>}
      {queue.kind === "error" && <p role="alert" className="error">{queue.code === "unknown" ? labels.loadError : labels.errors[queue.code]}</p>}
      {queue.kind === "ready" && (queue.rows.length ? <ul className="operation-list">
        {queue.rows.map(row => <li key={row.requestId} className="operation-card">
          <div className="operation-card-heading"><h3>{labels.states[row.status]}</h3><span className="order-id">{row.requestId}</span></div>
          <ReviewSummary row={row} labels={labels} dates={dates} />
          <div className="operation-actions">
            <button type="button" className="quiet" onClick={() => { setNotice(undefined); void load({ requestId: row.requestId }); }}>{labels.references}</button>
            {privacyReviewActions(row, access).map(action => <button key={action} type="button"
              className="quiet" onClick={() => { setNotice(undefined); void load({ requestId: row.requestId, action }); }}>{labels.actions[action]}</button>)}
          </div>
        </li>)}
      </ul> : <p>{labels.empty}</p>)}
      {queue.kind === "ready" && queue.rows.length === privacyReviewPageSize && <button type="button" className="quiet" onClick={() => {
        setNotice(undefined);
        void load(undefined, queue.rows[queue.rows.length - 1]);
      }}>{labels.next}</button>}
    </>}
  </section>;
}
