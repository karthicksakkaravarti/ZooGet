"use client";

import { useEffect, useId, useRef, useState, type FormEvent } from "react";
import {
  CheckoutWindowError, type CheckoutWindow, type CheckoutWindowRequest,
  type createStorefrontClient, type HubCheckoutWindows, type Language
} from "@zooget/core";

const windowsCopy = {
  en: {
    title: "Rehearsal ordering windows", refresh: "Refresh ordering windows", loading: "Loading ordering windows…",
    loadError: "Ordering windows could not be loaded.",
    enabled: "Capacity enforcement enabled", disabled: "Capacity enforcement disabled",
    asOf: "Snapshot as of", ready: "Available to order", paused: "Checkout paused",
    scheduled: "Ordering opens", atCapacity: "At capacity", closed: "Ordering window closed",
    unavailable: "Delivery area unavailable",
    actions: { schedule: "Schedule window", cancel: "Cancel window", enable: "Enable enforcement", disable: "Disable enforcement" },
    confirmations: { schedule: "Confirm schedule", cancel: "Confirm cancellation", enable: "Confirm enable", disable: "Confirm disable" },
    events: { schedule: "Window scheduled", cancel: "Window cancelled", enable: "Enforcement enabled", disable: "Enforcement disabled" },
    saved: "Ordering window change confirmed.", saving: "Saving ordering window change…", retry: "Retry this change", back: "Back",
    start: "Start (IST)", end: "End (IST)", cap: "Order limit", reason: "Reason", hint: "Enter 3–160 characters for the audit history.",
    interval: "Choose future times in India Standard Time. The start is included and new checkout closes at the end.",
    invalidWindow: "Choose a future start, a later end, and a whole-number order limit.",
    enableEffect: "Capacity enforcement applies immediately. New checkout follows the scheduled windows and the manual checkout switch.",
    disableEffect: "New checkout follows the manual checkout switch and delivery coverage.",
    cancelEffect: "Remove this future window from the schedule.",
    windowList: "Current and upcoming windows", empty: "No current or upcoming windows.",
    accepted: "Accepted", held: "Held", history: "Recent window changes", emptyHistory: "No window changes recorded.",
    errors: {
      forbidden: "This account cannot manage ordering windows.",
      invalid_request: "Check the times, limit, and reason before trying again.",
      request_conflict: "This request differs from the saved change. Review the latest settings.",
      stale_capacity_policy: "Ordering window settings changed. Review the latest settings.",
      window_overlap: "This window overlaps an existing window.",
      window_started: "This window has already started or the start time has passed.",
      window_not_found: "This ordering window is unavailable.",
      capacity_unchanged: "Capacity enforcement is already in the requested state.",
      window_required: "Schedule a current or future window before enabling enforcement.",
      legacy_holds_active: "Wait for earlier stock holds to clear before enabling enforcement.",
      unknown: "ZooGet couldn’t confirm the change. Retry the same update to check its result."
    }
  },
  ta: {
    title: "ஒத்திகை ஆர்டர் நேரங்கள்", refresh: "ஆர்டர் நேரங்களைப் புதுப்பி", loading: "ஆர்டர் நேரங்கள் ஏற்றப்படுகின்றன…",
    loadError: "ஆர்டர் நேரங்களை ஏற்ற முடியவில்லை.",
    enabled: "ஆர்டர் வரம்பு அமலில் உள்ளது", disabled: "ஆர்டர் வரம்பு அமலில் இல்லை",
    asOf: "நிலை பதிவான நேரம்", ready: "ஆர்டர்கள் ஏற்கப்படுகின்றன", paused: "ஆர்டர்கள் நிறுத்தப்பட்டுள்ளன",
    scheduled: "ஆர்டர்கள் தொடங்கும் நேரம்", atCapacity: "ஆர்டர் வரம்பு எட்டப்பட்டது", closed: "ஆர்டர் நேரம் முடிந்தது",
    unavailable: "விநியோகப் பகுதி கிடைக்கவில்லை",
    actions: {
      schedule: "ஆர்டர் நேரத்தைத் திட்டமிடு", cancel: "ஆர்டர் நேரத்தை ரத்து செய்",
      enable: "ஆர்டர் வரம்பை அமல்படுத்து", disable: "ஆர்டர் வரம்பை நீக்கு"
    },
    confirmations: {
      schedule: "திட்டத்தை உறுதிசெய்", cancel: "ரத்து செய்வதை உறுதிசெய்",
      enable: "வரம்பை உறுதிசெய்", disable: "வரம்பை நீக்குவதை உறுதிசெய்"
    },
    events: {
      schedule: "ஆர்டர் நேரம் திட்டமிடப்பட்டது", cancel: "ஆர்டர் நேரம் ரத்து செய்யப்பட்டது",
      enable: "ஆர்டர் வரம்பு அமல்படுத்தப்பட்டது", disable: "ஆர்டர் வரம்பு நீக்கப்பட்டது"
    },
    saved: "ஆர்டர் நேர மாற்றம் உறுதிசெய்யப்பட்டது.", saving: "ஆர்டர் நேர மாற்றம் சேமிக்கப்படுகிறது…",
    retry: "இதே மாற்றத்தை மீண்டும் முயல்", back: "பின்செல்",
    start: "தொடக்கம் (IST)", end: "முடிவு (IST)", cap: "ஆர்டர் வரம்பு", reason: "காரணம்",
    hint: "தணிக்கைப் பதிவிற்கு 3–160 எழுத்துகளை உள்ளிடவும்.",
    interval: "இந்திய நேரத்தில் வரவிருக்கும் நேரங்களைத் தேர்ந்தெடுக்கவும். தொடக்கத்தில் ஆர்டர்கள் ஏற்கப்படும். முடிவில் புதிய ஆர்டர்கள் நிறுத்தப்படும்.",
    invalidWindow: "வரவிருக்கும் தொடக்க நேரம், அதற்குப் பிந்தைய முடிவு நேரம், முழு எண்ணாக ஆர்டர் வரம்பு ஆகியவற்றைத் தேர்ந்தெடுக்கவும்.",
    enableEffect: "ஆர்டர் வரம்பு உடனடியாக அமலுக்கு வரும். புதிய ஆர்டர்கள் திட்டமிட்ட நேரங்களையும் கைமுறை ஆர்டர் நிலையையும் பின்பற்றும்.",
    disableEffect: "புதிய ஆர்டர்கள் கைமுறை ஆர்டர் நிலையையும் விநியோகப் பகுதியையும் பின்பற்றும்.",
    cancelEffect: "இந்த எதிர்கால ஆர்டர் நேரத்தை அட்டவணையிலிருந்து நீக்கவும்.",
    windowList: "இப்போதைய மற்றும் வரவிருக்கும் ஆர்டர் நேரங்கள்", empty: "ஆர்டர் நேரங்கள் எதுவும் இல்லை.",
    accepted: "ஏற்றவை", held: "ஒதுக்கப்பட்டவை", history: "சமீபத்திய ஆர்டர் நேர மாற்றங்கள்", emptyHistory: "மாற்றங்கள் எதுவும் பதிவாகவில்லை.",
    errors: {
      forbidden: "இந்தக் கணக்கிற்கு ஆர்டர் நேரங்களை நிர்வகிக்க அனுமதியில்லை.",
      invalid_request: "நேரங்கள், வரம்பு, காரணம் ஆகியவற்றைச் சரிபார்த்து மீண்டும் முயலவும்.",
      request_conflict: "இந்தக் கோரிக்கை சேமிக்கப்பட்ட மாற்றத்துடன் பொருந்தவில்லை. சமீபத்திய அமைப்புகளைப் பார்க்கவும்.",
      stale_capacity_policy: "ஆர்டர் நேர அமைப்புகள் மாறிவிட்டன. சமீபத்திய அமைப்புகளைப் பார்க்கவும்.",
      window_overlap: "இந்த நேரம் ஏற்கனவே உள்ள ஆர்டர் நேரத்துடன் ஒட்டுகிறது.",
      window_started: "இந்த ஆர்டர் நேரம் ஏற்கனவே தொடங்கிவிட்டது அல்லது தொடக்க நேரம் கடந்துவிட்டது.",
      window_not_found: "இந்த ஆர்டர் நேரம் கிடைக்கவில்லை.",
      capacity_unchanged: "ஆர்டர் வரம்பு ஏற்கனவே கோரியபடி உள்ளது.",
      window_required: "வரம்பை அமல்படுத்துவதற்கு முன் ஓர் ஆர்டர் நேரத்தைத் திட்டமிடவும்.",
      legacy_holds_active: "வரம்பை அமல்படுத்துவதற்கு முன் முந்தைய இருப்பு ஒதுக்கீடுகள் முடியும் வரை காத்திருக்கவும்.",
      unknown: "ZooGet மாற்றத்தை உறுதிசெய்ய முடியவில்லை. முடிவை அறிய அதே மாற்றத்தை மீண்டும் முயலவும்."
    }
  }
};

type Review = { action: "schedule" | "enable" | "disable" } | { action: "cancel"; window: CheckoutWindow };
type Snapshot = { state: "loading" | "failed" } | { state: "ready"; policy: HubCheckoutWindows };

function toUtcFromIst(value: string) {
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/.test(value)) return undefined;
  const instant = Date.parse(`${value}:00+05:30`);
  if (!Number.isFinite(instant) || new Date(instant + 330 * 60_000).toISOString().slice(0, 16) !== value) return undefined;
  return new Date(instant).toISOString();
}

export function CheckoutWindows({ storefront, accessToken, language, manualRevision }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  manualRevision?: string;
}) {
  const labels = windowsCopy[language];
  const heading = useId();
  const [snapshot, setSnapshot] = useState<Snapshot>({ state: "loading" });
  const [attempt, setAttempt] = useState(0);
  const [review, setReview] = useState<Review>();
  const [start, setStart] = useState("");
  const [end, setEnd] = useState("");
  const [cap, setCap] = useState("");
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState<CheckoutWindowRequest>();
  const [notice, setNotice] = useState<CheckoutWindowError["code"] | "saved">();
  const [saving, setSaving] = useState(false);
  const working = useRef(false);
  const reads = useRef(0);
  const locale = language === "ta" ? "ta-IN" : "en-IN";
  const dates = new Intl.DateTimeFormat(locale, { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" });
  const numbers = new Intl.NumberFormat(locale);

  useEffect(() => {
    if (pending) return;
    let active = true;
    const read = ++reads.current;
    void storefront.getHubCheckoutWindows(accessToken).then(policy => {
      if (active && read === reads.current && !working.current) setSnapshot({ state: "ready", policy });
    }, () => {
      if (active && read === reads.current && !working.current) setSnapshot({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, attempt, manualRevision, pending]);

  function resetForm() {
    setReview(undefined);
    setStart("");
    setEnd("");
    setCap("");
    setReason("");
  }

  function reload() {
    reads.current++;
    setSnapshot({ state: "loading" });
    resetForm();
    setAttempt(value => value + 1);
  }

  async function save(request: CheckoutWindowRequest) {
    if (working.current) return;
    working.current = true;
    reads.current++;
    setSaving(true);
    setPending(request);
    setNotice(undefined);
    try {
      const policy = await storefront.updateHubCheckoutWindows(request, accessToken);
      setSnapshot({ state: "ready", policy });
      setPending(undefined);
      resetForm();
      setNotice("saved");
    } catch (error) {
      const code = error instanceof CheckoutWindowError ? error.code : "unknown";
      setNotice(code);
      if (code !== "unknown") {
        setPending(undefined);
        if (code !== "invalid_request" && code !== "window_overlap" &&
            code !== "window_required" && code !== "legacy_holds_active") reload();
      }
    } finally {
      working.current = false;
      setSaving(false);
    }
  }

  const policy = snapshot.state === "ready" ? snapshot.policy : undefined;
  const startsAt = toUtcFromIst(start);
  const endsAt = toUtcFromIst(end);
  const orderLimit = Number(cap);
  const trimmedReason = reason.trim();
  const length = [...trimmedReason].length;
  const reasonValid = length >= 3 && length <= 160;
  const scheduleValid = Boolean(startsAt && endsAt && policy && Date.parse(startsAt) > Date.parse(policy.observedAt) &&
    startsAt < endsAt && /^\d+$/.test(cap) && orderLimit >= 1 && orderLimit <= 2147483647);
  const availabilityLabels = {
    open: labels.ready, paused: labels.paused, scheduled: labels.scheduled, at_capacity: labels.atCapacity,
    closed: labels.closed, delivery_unavailable: labels.unavailable
  };

  function confirm(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!policy || !review || !reasonValid || pending || working.current) return;
    const request = { expectedRevision: policy.revision, requestId: crypto.randomUUID(), reason: trimmedReason };
    if (review.action === "schedule") {
      if (scheduleValid && startsAt && endsAt) void save({ ...request, action: "schedule", startsAt, endsAt, orderLimit });
    } else if (review.action === "cancel") {
      if (policy.windows.some(window => window.windowId === review.window.windowId && window.canCancel)) {
        void save({ ...request, action: "cancel", windowId: review.window.windowId });
      }
    } else {
      void save({ ...request, action: review.action });
    }
  }

  function startReview(next: Review) {
    resetForm();
    setNotice(undefined);
    setReview(next);
  }

  function indiaTime(value: string) {
    return <time dateTime={value}>{dates.format(new Date(value))} IST</time>;
  }

  return <section className="operation-card checkout-windows" aria-labelledby={heading}
    aria-busy={saving || snapshot.state === "loading"}>
    <div className="operation-card-heading">
      <h2 id={heading}>{labels.title}</h2>
      <button type="button" className="quiet" disabled={snapshot.state === "loading" || Boolean(pending)}
        onClick={() => { setNotice(undefined); reload(); }}>{labels.refresh}</button>
    </div>
    {snapshot.state === "loading" && <p role="status">{labels.loading}</p>}
    {snapshot.state === "failed" && <p className="error" role="alert">{labels.loadError}</p>}
    {saving && <p role="status">{labels.saving}</p>}
    {notice === "saved" && <p role="status">{labels.saved}</p>}
    {notice && notice !== "saved" && <p className="error" role="alert">{labels.errors[notice]}</p>}
    {policy && <>
      <div>
        <p><strong>{policy.enforcementEnabled ? labels.enabled : labels.disabled}</strong></p>
        <p>{availabilityLabels[policy.availability.status]} {policy.availability.opensAt && indiaTime(policy.availability.opensAt)}</p>
        <p className="operation-overview-observed">{labels.asOf} {indiaTime(policy.observedAt)}</p>
      </div>
      {!review && <div className="operation-actions">
        <button type="button" className="quiet" disabled={Boolean(pending)} onClick={() => startReview({ action: "schedule" })}>
          {labels.actions.schedule}
        </button>
        <button type="button" className="quiet" disabled={Boolean(pending)}
          onClick={() => startReview({ action: policy.enforcementEnabled ? "disable" : "enable" })}>
          {policy.enforcementEnabled ? labels.actions.disable : labels.actions.enable}
        </button>
      </div>}
      {review && <form className="operation-form checkout-window-form" onSubmit={confirm}>
        <h3>{labels.actions[review.action]}</h3>
        {review.action === "schedule" ? <>
          <p>{labels.interval}</p>
          <div className="checkout-window-fields">
            <label>{labels.start}<input type="datetime-local" value={start} required disabled={Boolean(pending)}
              onChange={event => setStart(event.target.value)} /></label>
            <label>{labels.end}<input type="datetime-local" value={end} required disabled={Boolean(pending)}
              onChange={event => setEnd(event.target.value)} /></label>
            <label>{labels.cap}<input type="number" min={1} max={2147483647} step={1} value={cap} required
              disabled={Boolean(pending)} onChange={event => setCap(event.target.value)} /></label>
          </div>
          {start && end && cap && !scheduleValid && <p className="error">{labels.invalidWindow}</p>}
        </> : review.action === "cancel" ? <>
          <p>{labels.cancelEffect}</p>
          <p>{indiaTime(review.window.startsAt)} – {indiaTime(review.window.endsAt)}</p>
        </> : <p>{review.action === "enable" ? labels.enableEffect : labels.disableEffect}</p>}
        <div className="operation-field">
          <label htmlFor={`${heading}-reason`}>{labels.reason}</label>
          <input id={`${heading}-reason`} required value={reason} disabled={Boolean(pending)}
            aria-describedby={`${heading}-hint`} onChange={event => setReason(event.target.value)} />
          <small id={`${heading}-hint`}>{labels.hint}</small>
        </div>
        <div className="operation-actions">
          {pending ? <button type="button" className="primary" disabled={saving} onClick={() => void save(pending)}>
            {labels.retry}
          </button> : <button type="submit" className="primary"
            disabled={!reasonValid || (review.action === "schedule" && !scheduleValid)}>{labels.confirmations[review.action]}</button>}
          <button type="button" className="quiet" disabled={Boolean(pending)}
            onClick={() => { resetForm(); setNotice(undefined); }}>{labels.back}</button>
        </div>
      </form>}
      <h3>{labels.windowList}</h3>
      {policy.windows.length ? <ol className="operation-refund-history">
        {policy.windows.map(window => <li key={window.windowId}>
          <div className="operation-card-heading">
            <strong>{indiaTime(window.startsAt)} – {indiaTime(window.endsAt)}</strong>
            {window.canCancel && !review && <button type="button" className="quiet" disabled={Boolean(pending)}
              onClick={() => startReview({ action: "cancel", window })}>{labels.actions.cancel}</button>}
          </div>
          <dl className="checkout-window-counts">
            <div><dt>{labels.cap}</dt><dd>{numbers.format(window.orderLimit)}</dd></div>
            <div><dt>{labels.accepted}</dt><dd>{numbers.format(window.acceptedCount)}</dd></div>
            <div><dt>{labels.held}</dt><dd>{numbers.format(window.heldCount)}</dd></div>
          </dl>
        </li>)}
      </ol> : <p>{labels.empty}</p>}
      <h3>{labels.history}</h3>
      {policy.history.length ? <ol className="operation-refund-history">
        {policy.history.map(event => <li key={event.eventId}>
          <div className="operation-card-heading"><strong>{labels.events[event.action]}</strong>{indiaTime(event.changedAt)}</div>
          <p>{event.reason}</p>
        </li>)}
      </ol> : <p>{labels.emptyHistory}</p>}
    </>}
  </section>;
}
