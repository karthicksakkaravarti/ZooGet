"use client";

import { FunctionsHttpError, type SupabaseClient } from "@supabase/supabase-js";
import type { Language } from "@zooget/core";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { pilotPaymentCopy } from "./operation-pilot-payment-copy";
import {
  normalizePilotRefundReason, parsePilotCaseDetail, parsePilotCases, parsePilotRefund, parsePilotReplay, pilotCasePageSize,
  type PilotCase, type PilotCaseDetail, type PilotRefund
} from "./operation-pilot-payment-model";

type Props = { client: SupabaseClient; hubSlug: string; language: Language };
type Labels = (typeof pilotPaymentCopy)[Language];
type Load<T> = { state: "loading" } | { state: "failed" } | { state: "ready"; data: T };

function dateFormatter(language: Language) {
  return new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });
}

function amountText(amountPaise: number, currency: string, language: Language) {
  const locale = language === "ta" ? "ta-IN" : "en-IN";
  return currency === "INR" ? new Intl.NumberFormat(locale, { style: "currency", currency: "INR" }).format(amountPaise / 100) :
    `${amountPaise.toLocaleString(locale)} ${currency} · ${pilotPaymentCopy[language].minorUnits}`;
}

function CaseHeading({ summary, labels, date }: { summary: PilotCase; labels: Labels; date: Intl.DateTimeFormat }) {
  return <div className="operation-card-heading">
    <h3>{labels.statuses[summary.status]} <span className="order-id">#{summary.id.slice(0, 8).toUpperCase()}</span></h3>
    <time dateTime={summary.receivedAt}>{date.format(new Date(summary.receivedAt))}</time>
  </div>;
}

export function PilotPaymentExceptions({ client, hubSlug, language, initialCaseId }: Props & { initialCaseId?: string }) {
  const labels = pilotPaymentCopy[language];
  const date = dateFormatter(language);
  const [filter, setFilter] = useState({ offset: 0, includeResolved: false });
  const [revision, setRevision] = useState(0);
  const [ledger, setLedger] = useState<Load<ReturnType<typeof parsePilotCases>>>({ state: "loading" });
  const [selected, setSelected] = useState(initialCaseId);

  useEffect(() => {
    const active = new AbortController();
    void (async () => {
      try {
        const { data, error } = await client.rpc("hub_pilot_payment_cases_v1", {
          p_hub_slug: hubSlug, p_offset: filter.offset, p_include_resolved: filter.includeResolved
        }).abortSignal(active.signal);
        if (active.signal.aborted) return;
        if (error) throw error;
        setLedger({ state: "ready", data: parsePilotCases(data) });
      } catch {
        if (!active.signal.aborted) setLedger({ state: "failed" });
      }
    })();
    return () => active.abort();
  }, [client, hubSlug, filter, revision]);

  function refresh() {
    setLedger({ state: "loading" });
    setRevision(value => value + 1);
  }

  function page(offset: number, includeResolved: boolean) {
    setLedger({ state: "loading" });
    setFilter({ offset, includeResolved });
  }

  return <section className="operation-queue" aria-label={labels.title}>
    <div><h2>{labels.title}</h2><p className="admin-help">{labels.intro}</p></div>
    {selected ? <>
      <button type="button" className="quiet" onClick={() => setSelected(undefined)}>{labels.back}</button>
      <PilotCaseReview key={selected} id={selected} client={client} hubSlug={hubSlug} language={language} onChanged={refresh} />
    </> : <>
      <div className="operation-actions">
        <button type="button" className="quiet" onClick={refresh} disabled={ledger.state === "loading"}>{labels.refresh}</button>
        <label className="admin-checkbox">
          <input type="checkbox" checked={filter.includeResolved} onChange={event => page(0, event.target.checked)} />
          {labels.includeResolved}
        </label>
      </div>
      {ledger.state === "loading" && <p role="status">{labels.loading}</p>}
      {ledger.state === "failed" && <p className="error" role="alert">{labels.loadError}</p>}
      {ledger.state === "ready" && <>
        {ledger.data.cases.length ? <ul className="operation-list">{ledger.data.cases.map(summary =>
          <li className="operation-card" key={summary.id}>
            <CaseHeading summary={summary} labels={labels} date={date} />
            <p className="operation-assignment">{labels.sources[summary.source]}</p>
            <div className="order-total"><span>{labels.amount}</span><strong>{amountText(summary.amountPaise, summary.currency, language)}</strong></div>
            <div className="operation-actions"><button type="button" className="quiet"
              onClick={() => setSelected(summary.id)}>{labels.view}</button></div>
          </li>
        )}</ul> : <p>{labels.empty}</p>}
        {(filter.offset > 0 || ledger.data.hasMore) && <div className="operation-actions">
          <button type="button" className="quiet" disabled={filter.offset === 0}
            onClick={() => page(Math.max(0, filter.offset - pilotCasePageSize), filter.includeResolved)}>{labels.previous}</button>
          <button type="button" className="quiet" disabled={!ledger.data.hasMore}
            onClick={() => page(filter.offset + pilotCasePageSize, filter.includeResolved)}>{labels.next}</button>
        </div>}
      </>}
    </>}
  </section>;
}

function PilotCaseReview({ client, hubSlug, language, id, onChanged }: Props & { id: string; onChanged: () => void }) {
  const labels = pilotPaymentCopy[language];
  const date = dateFormatter(language);
  const [detail, setDetail] = useState<Load<PilotCaseDetail>>({ state: "loading" });
  const [revision, setRevision] = useState(0);

  useEffect(() => {
    const active = new AbortController();
    void (async () => {
      try {
        const { data, error } = await client.rpc("hub_pilot_payment_case_v1", {
          p_hub_slug: hubSlug, p_case_id: id
        }).abortSignal(active.signal);
        if (active.signal.aborted) return;
        if (error) throw error;
        setDetail({ state: "ready", data: parsePilotCaseDetail(data, id) });
      } catch {
        if (!active.signal.aborted) setDetail({ state: "failed" });
      }
    })();
    return () => active.abort();
  }, [client, hubSlug, id, revision]);

  function updateCase() {
    onChanged();
    setRevision(value => value + 1);
  }

  if (detail.state === "loading") return <p role="status">{labels.loading}</p>;
  if (detail.state === "failed") return <div className="operation-card">
    <p className="error" role="alert">{labels.loadError}</p>
    <div className="operation-actions"><button type="button" className="quiet" onClick={updateCase}>{labels.refresh}</button></div>
  </div>;

  const { summary, receipt, capture, conflicts, hasMoreConflicts, replays } = detail.data;
  const evidence = [
    ...(receipt ? [{ kind: labels.receipt, value: receipt }] : []),
    ...(capture ? [{ kind: labels.capture, value: capture }] : []),
    ...conflicts.map(value => ({ kind: labels.conflict, value }))
  ];
  const mayHaveRefund = summary.canRefund || summary.status === "refund_required" ||
    (summary.status === "resolved" && capture?.state === "refund_required");
  return <div className="operation-list">
    <article className="operation-card" aria-label={labels.case}>
      <CaseHeading summary={summary} labels={labels} date={date} />
      <code className="order-id">{summary.id}</code>
      <dl className="operation-drop-off">
        <div><dt>{labels.amount}</dt><dd>{amountText(summary.amountPaise, summary.currency, language)}</dd></div>
        <div><dt>{labels.source}</dt><dd>{labels.sources[summary.source]}</dd></div>
        {summary.conflictCount > 0 && <div><dt>{labels.conflictCount}</dt><dd>{summary.conflictCount}</dd></div>}
        {summary.resolvedAt && <div><dt>{labels.resolvedAt}</dt><dd><time dateTime={summary.resolvedAt}>{date.format(new Date(summary.resolvedAt))}</time></dd></div>}
        {summary.lastRetryAt && <div><dt>{labels.lastRetry}</dt><dd><time dateTime={summary.lastRetryAt}>{date.format(new Date(summary.lastRetryAt))}</time></dd></div>}
      </dl>
      {evidence.length > 0 && <ul className="operation-refund-history">
        {evidence.map(({ kind, value }, index) => <li key={index}>
          <strong>{kind}</strong>
          <span>{labels.evidenceStates[value.state]} · {amountText(value.amountPaise, value.currency, language)}</span>
          <time dateTime={value.receivedAt}>{date.format(new Date(value.receivedAt))}</time>
        </li>)}
      </ul>}
      {hasMoreConflicts && <p role="status">{labels.moreConflicts}</p>}
      {replays.length > 0 && <div className="operation-refund-review">
        <h4>{labels.history}</h4>
        <ul className="operation-refund-history">{replays.map((attempt, index) => <li key={index}>
          <strong>{labels.statuses[attempt.outcome]}</strong>
          <time dateTime={attempt.attemptedAt}>{date.format(new Date(attempt.attemptedAt))}</time>
        </li>)}</ul>
      </div>}
      <MatchingRetry client={client} hubSlug={hubSlug} summary={summary} labels={labels} onChanged={updateCase} />
    </article>
    {mayHaveRefund && <PilotRefundReview client={client} summary={summary} language={language} onChanged={updateCase} />}
  </div>;
}

function MatchingRetry({ client, hubSlug, summary, labels, onChanged }: {
  client: SupabaseClient; hubSlug: string; summary: PilotCase; labels: Labels; onChanged: () => void;
}) {
  const [review, setReview] = useState(false);
  const [checked, setChecked] = useState(false);
  const [busy, setBusy] = useState(false);
  const [outcome, setOutcome] = useState<ReturnType<typeof parsePilotReplay>["outcome"]>();
  const [error, setError] = useState<"matchUnavailable" | "matchUncertain">();
  const requestId = useRef<string | undefined>(undefined);
  const sending = useRef(false);

  async function retry(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (sending.current || !summary.canRetry || !checked) return;
    sending.current = true;
    setBusy(true);
    setError(undefined);
    try {
      requestId.current ??= crypto.randomUUID();
      const { data, error: failure } = await client.rpc("hub_pilot_retry_payment_case_v1", {
        p_hub_slug: hubSlug, p_case_id: summary.id, p_request_id: requestId.current, p_reason: "binding_checked"
      });
      if (failure?.message === "case_not_retryable" || failure?.message === "forbidden") {
        setError("matchUnavailable");
        setReview(false);
        onChanged();
        return;
      }
      if (failure) throw failure;
      setOutcome(parsePilotReplay(data, summary.id).outcome);
      setChecked(false);
      setReview(false);
      requestId.current = undefined;
      onChanged();
    } catch {
      setError("matchUncertain");
    } finally {
      setBusy(false);
      sending.current = false;
    }
  }

  return <>
    {outcome && <p role="status">{labels.statuses[outcome]}</p>}
    {error && <p className="error" role="alert">{labels[error]}</p>}
    {summary.canRetry && (review ? <form className="operation-refund-review" onSubmit={retry}>
      <label className="admin-checkbox">
        <input type="checkbox" checked={checked} disabled={busy} required onChange={event => setChecked(event.target.checked)} />
        {labels.bindingChecked}
      </label>
      <div className="operation-actions">
        <button type="submit" className="primary" disabled={busy || !checked}>{busy ? labels.matching : labels.submitMatch}</button>
        <button type="button" className="quiet" disabled={busy} onClick={() => { setReview(false); setChecked(false); }}>{labels.cancel}</button>
      </div>
    </form> : <div className="operation-actions">
      <button type="button" className="quiet" onClick={() => setReview(true)}>{labels.retryMatch}</button>
    </div>)}
  </>;
}

type RefundRequest = { action: "preview" | "status" } | { action: "refund"; attemptId: string; reason: string };
type SubmittedRefund = Extract<RefundRequest, { action: "refund" }>;

async function invokeRefund(client: SupabaseClient, summary: PilotCase, request: RefundRequest) {
  const { data, error } = await client.functions.invoke("pilot-capture-refund", {
    body: { ...request, caseId: summary.id }
  });
  if (error instanceof FunctionsHttpError) {
    const failure: unknown = await error.context.json().catch(() => null);
    if (failure && typeof failure === "object" && "code" in failure) {
      if (failure.code === "capture_refund_disabled") return { state: "refundDisabled" } as const;
      if (failure.code === "refund_conflict" || failure.code === "refund_not_found" || failure.code === "forbidden" ||
          failure.code === "invalid_request") return { state: "refundDenied" } as const;
    }
  }
  if (error) throw error;
  const refund = parsePilotRefund(data, summary);
  if (request.action === "refund" && (refund.attemptId !== request.attemptId || refund.reason !== request.reason)) {
    throw new Error("Refund attempt response differs");
  }
  return { state: "ready", refund } as const;
}

function PilotRefundReview({ client, summary, language, onChanged }: {
  client: SupabaseClient; summary: PilotCase; language: Language; onChanged: () => void;
}) {
  const labels = pilotPaymentCopy[language];
  const date = dateFormatter(language);
  const [opened, setOpened] = useState(false);
  const [refund, setRefund] = useState<PilotRefund>();
  const [submitted, setSubmitted] = useState<SubmittedRefund>();
  const [reason, setReason] = useState("");
  const [approved, setApproved] = useState(false);
  const [checkedAfterFailure, setCheckedAfterFailure] = useState(false);
  const [busy, setBusy] = useState<RefundRequest["action"]>();
  const [error, setError] = useState<"refundDisabled" | "refundDenied" | "refundUncertain">();
  const sending = useRef(false);
  const alreadyProcessed = useRef(false);
  const safeReason = normalizePilotRefundReason(reason);
  const eligible = summary.canRefund && summary.status === "refund_required" &&
    summary.conflictCount === 0 && summary.currency === "INR" && summary.amountPaise >= 100;
  const canStart = eligible && refund?.status === "not_started" && !submitted;
  const retained = refund?.status === "pending" && refund.attemptId && refund.reason ?
    { action: "refund" as const, attemptId: refund.attemptId, reason: refund.reason } : submitted;
  const checkable = refund?.attemptId || submitted || error;

  async function requestRefund(request: RefundRequest) {
    if (sending.current || (request.action === "refund" && !eligible)) return;
    sending.current = true;
    setBusy(request.action);
    setError(undefined);
    if (request.action === "refund") {
      setSubmitted(request);
      setCheckedAfterFailure(false);
    }
    try {
      const result = await invokeRefund(client, summary, request);
      if (result.state !== "ready") {
        setError(result.state);
        return;
      }
      setRefund(result.refund);
      if (result.refund.attemptId) setSubmitted(undefined);
      if (request.action === "status") setCheckedAfterFailure(true);
      if (result.refund.status === "processed" && !alreadyProcessed.current) {
        alreadyProcessed.current = true;
        onChanged();
      }
    } catch {
      setError("refundUncertain");
    } finally {
      setBusy(undefined);
      sending.current = false;
    }
  }

  function submitRefund(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!canStart || !approved || !safeReason || sending.current) return;
    void requestRefund({ action: "refund", attemptId: crypto.randomUUID(), reason: safeReason });
  }

  return <section className="operation-card pilot-refund" aria-label={labels.refundTitle} aria-busy={Boolean(busy)}>
    {!opened ? <div className="operation-actions"><button type="button" className="quiet" onClick={() => {
      setOpened(true);
      void requestRefund({ action: "preview" });
    }}>{eligible ? labels.refund : labels.refundDetails}</button></div> : <>
      <h3>{labels.refundTitle}</h3>
      {refund && <>
        <p role="status"><strong>{labels.refundStates[refund.status]}</strong></p>
        <div className="order-total"><span>{labels.refundAmount}</span><strong>{amountText(refund.amountPaise, "INR", language)}</strong></div>
        {refund.attemptId && <dl className="operation-drop-off">
          <div><dt>{labels.refundReceipt}</dt><dd><code>{refund.attemptId}</code></dd></div>
          <div><dt>{labels.refundReason}</dt><dd>{refund.reason}</dd></div>
          {refund.updatedAt && <div><dt>{labels.refundUpdated}</dt><dd><time dateTime={refund.updatedAt}>{date.format(new Date(refund.updatedAt))}</time></dd></div>}
        </dl>}
      </>}
      {submitted && !refund?.attemptId && <p className="operation-assignment">{labels.refundReceipt} <code>{submitted.attemptId}</code></p>}
      {busy && <p role="status">{busy === "refund" ? labels.working : labels.checkingRefund}</p>}
      {error && <p className="error" role="alert">{labels[error]}</p>}
      {submitted && checkedAfterFailure && refund?.status === "not_started" && <p role="status">{labels.refundNotRecorded}</p>}
      {canStart && <form className="operation-refund-review" onSubmit={submitRefund}>
        <label className="admin-field">{labels.refundReason}
          <textarea value={reason} required rows={3} maxLength={480} disabled={Boolean(busy)}
            aria-describedby="pilot-refund-reason-length" onChange={event => setReason(event.target.value)} />
          <span id="pilot-refund-reason-length" className="admin-help">{labels.reasonLength}</span>
        </label>
        <label className="admin-checkbox">
          <input type="checkbox" checked={approved} required disabled={Boolean(busy)}
            onChange={event => setApproved(event.target.checked)} />
          {labels.refundConfirm}
        </label>
        <div className="operation-actions"><button type="submit" className="primary"
          disabled={Boolean(busy) || !approved || !safeReason}>{labels.refundSubmit}</button></div>
      </form>}
      {(checkable || retained) && <div className="operation-actions">
        {checkable && <button type="button" className="quiet" disabled={Boolean(busy)}
          onClick={() => void requestRefund({ action: "status" })}>{labels.checkRefund}</button>}
        {retained && eligible && checkedAfterFailure && <button type="button" className="quiet" disabled={Boolean(busy)}
          onClick={() => void requestRefund(retained)}>{labels.refundRetry}</button>}
      </div>}
    </>}
  </section>;
}
