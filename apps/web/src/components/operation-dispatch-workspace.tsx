"use client";

import { useEffect, useRef, useState } from "react";
import type { HubFulfillment, Language } from "@zooget/core";
import type { SupabaseClient } from "@supabase/supabase-js";
import {
  canResolve, dispatchAccessLost, parseDispatchSnapshot, resolutionAccepted, type DispatchSnapshot, type Resolution
} from "./dispatch-workspace-model";

const text = {
  en: {
    title: "Delivery partners", hint: "Partners report their availability. Confirm each handoff before dispatch.",
    loading: "Checking delivery partners…", available: "Available", paused: "Paused", unknown: "No update",
    empty: "No active delivery partners at this hub.", open: "Open issues", pickups: "Picked up", waiting: "Awaiting pickup",
    held: "On hold", close: "Resolve issue", confirm: "Confirm resolution", cancel: "Cancel",
    explain: "Confirm that the hub has handled this issue. This only closes the report.",
    saving: "Saving resolution…", saved: "Resolution recorded.", lost: "Couldn’t confirm this update. Retry the same request.",
    retry: "Retry update", stale: "Delivery activity changed or is unavailable. Refresh orders to check the current assignments.",
    issues: { pickup_delay: "Pickup delayed", address_issue: "Address issue", customer_unreachable: "Customer unreachable",
      safety_concern: "Safety concern", vehicle_issue: "Vehicle issue" }
  },
  ta: {
    title: "விநியோகப் பணியாளர்கள்", hint: "பணியாளர்கள் தங்கள் இருப்பைத் தெரிவிப்பார்கள். அனுப்பும் முன் பொதி ஒப்படைக்கப்பட்டதை உறுதிசெய்யுங்கள்.",
    loading: "பணியாளர் விவரங்கள் ஏற்றப்படுகின்றன…", available: "தயார்", paused: "இடைவேளை", unknown: "தகவல் இல்லை",
    empty: "இந்த மையத்தில் செயலில் உள்ள பணியாளர்கள் இல்லை.", open: "நிலுவையில் உள்ள சிக்கல்கள்",
    pickups: "பெற்ற பொதிகள்", waiting: "பெறக் காத்திருக்கிறது", held: "நிறுத்தப்பட்டுள்ளது",
    close: "சிக்கலைத் தீர்க்கவும்", confirm: "தீர்வை உறுதிசெய்", cancel: "ரத்து செய்",
    explain: "மையம் சிக்கலைத் தீர்த்ததை உறுதிசெய்யுங்கள். இந்தப் புகார் மட்டும் மூடப்படும்.",
    saving: "தீர்வு சேமிக்கப்படுகிறது…", saved: "தீர்வு பதிவானது.", lost: "பதிவை உறுதிசெய்ய முடியவில்லை. அதே கோரிக்கையை மீண்டும் முயலுங்கள்.",
    retry: "மீண்டும் முயலவும்", stale: "பணி விவரங்கள் மாறியுள்ளன அல்லது கிடைக்கவில்லை. ஆர்டர்களைப் புதுப்பிக்கவும்.",
    issues: { pickup_delay: "பொதி பெறுவதில் தாமதம்", address_issue: "முகவரிச் சிக்கல்",
      customer_unreachable: "வாடிக்கையாளரைத் தொடர்புகொள்ள முடியவில்லை", safety_concern: "பாதுகாப்புச் சிக்கல்", vehicle_issue: "வாகனச் சிக்கல்" }
  }
};

type Review = { request: Resolution; state: "confirm" | "saving" | "retry" };

export function DispatchWorkspace({ client, language, queue, blocked, onAccessLost }: {
  client: SupabaseClient; language: Language; queue: HubFulfillment; blocked: boolean; onAccessLost: () => void;
}) {
  const labels = text[language];
  const [snapshot, setSnapshot] = useState<DispatchSnapshot | null>();
  const [review, setReview] = useState<Review>();
  const [saved, setSaved] = useState(false);
  const [revision, setRevision] = useState(0);
  const writing = useRef(false);
  const lifetime = useRef<AbortController | null>(null);

  useEffect(() => {
    const controller = new AbortController();
    lifetime.current = controller;
    setSnapshot(undefined);
    void (async () => {
      try {
        const { data, error } = await client.rpc("staging_dispatch_workspace_v1").abortSignal(controller.signal);
        if (controller.signal.aborted) return;
        if (dispatchAccessLost(error)) return onAccessLost();
        setSnapshot(error ? null : parseDispatchSnapshot(data, queue));
      } catch {
        if (!controller.signal.aborted) setSnapshot(null);
      }
    })();
    return () => controller.abort();
  }, [client, queue, revision, onAccessLost]);

  async function resolve(request: Resolution) {
    const signal = lifetime.current?.signal;
    if (!signal || signal.aborted || blocked || writing.current || !snapshot || !canResolve(snapshot, request)) return;
    writing.current = true;
    setReview({ request, state: "saving" });
    try {
      const { data, error } = await client.rpc("staging_resolve_delivery_issue_v1", request).abortSignal(signal);
      if (signal.aborted) return;
      if (dispatchAccessLost(error)) return onAccessLost();
      if (error?.code === "P0001") {
        setReview(undefined);
        setSnapshot(null);
        return;
      }
      if (error || !resolutionAccepted(data)) throw new Error("unconfirmed");
      setSnapshot(undefined);
      setReview(undefined);
      setSaved(true);
      setRevision(value => value + 1);
    } catch {
      if (!signal.aborted) setReview({ request, state: "retry" });
    } finally {
      writing.current = false;
    }
  }

  const format = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN",
    { timeZone: "Asia/Kolkata", day: "numeric", month: "short", hour: "numeric", minute: "2-digit" });
  const stamp = (at: string) => <time dateTime={at}>{format.format(new Date(at))} IST</time>;
  const completed = snapshot?.assignments.filter(row => row.picked_up_at).length;
  const open = snapshot?.assignments.reduce((sum, row) => sum + row.issues.length, 0);
  return <section className="dispatch-workspace" aria-labelledby="dispatch-heading" aria-busy={snapshot === undefined || review?.state === "saving"}>
    <div className="operation-card-heading">
      <h2 id="dispatch-heading">{labels.title}</h2>
      {snapshot && <div className="dispatch-totals">
        <span>{labels.pickups} <b>{completed}/{snapshot.assignments.length}</b></span>
        <span>{labels.open} <b>{open}</b></span>
      </div>}
    </div>
    {saved && <p role="status">{labels.saved}</p>}
    {snapshot === undefined && <p role="status">{labels.loading}</p>}
    {snapshot === null && <p className="error" role="alert">{labels.stale}</p>}
    {snapshot && <>
      <p>{snapshot.riders.length ? labels.hint : labels.empty}</p>
      <ul className="dispatch-roster">
        {snapshot.riders.map(rider => <li key={rider.rider_id}>
          <strong>{rider.name}</strong>
          <span className={rider.available ? "dispatch-ready" : ""}>{rider.available ? labels.available :
            rider.availability_updated_at ? labels.paused : labels.unknown}</span>
          {rider.availability_updated_at && stamp(rider.availability_updated_at)}
        </li>)}
      </ul>
      {snapshot.assignments.map(row => <article key={row.order_id} className="dispatch-parcel">
        <div className="operation-card-heading">
          <strong>#{row.order_id.slice(0, 8).toUpperCase()} · {snapshot.riders.find(r => r.rider_id === row.rider_id)?.name}</strong>
          <span>{row.on_hold && <b>{labels.held} · </b>}
            {row.picked_up_at ? <>{labels.pickups} · {stamp(row.picked_up_at)}</> : labels.waiting}</span>
        </div>
        {row.issues.map(issue => <div className="dispatch-issue" key={issue.issue_id}>
          <div><strong>{labels.issues[issue.category]}</strong> · {stamp(issue.reported_at)}</div>
          {review?.request.p_issue_id === issue.issue_id ? <>
            <p role="status">{review.state === "retry" ? labels.lost : review.state === "saving" ? labels.saving : labels.explain}</p>
            <div className="operation-actions">
              <button type="button" className="primary" disabled={blocked || review.state === "saving"}
                onClick={() => void resolve(review.request)}>{review.state === "retry" ? labels.retry : labels.confirm}</button>
              {review.state === "confirm" && <button type="button" className="quiet" onClick={() => setReview(undefined)}>{labels.cancel}</button>}
            </div>
          </> : <button type="button" className="quiet" disabled={blocked || Boolean(review)} onClick={() => {
            setSaved(false);
            setReview({ state: "confirm", request: { p_issue_id: issue.issue_id, p_revision: row.revision, p_request_id: crypto.randomUUID() } });
          }}>{labels.close}</button>}
        </div>)}
      </article>)}
    </>}
  </section>;
}
