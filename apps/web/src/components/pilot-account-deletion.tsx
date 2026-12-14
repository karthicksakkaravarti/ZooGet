"use client";

import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import type { Language } from "@zooget/core";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { Brand } from "./brand";
import {
  createPilotDeletionReceipt, normalizePilotDeletionPhone, PilotDeletionError, readPilotDeletionReceipt,
  requestPilotAccountDeletion, savePilotDeletionReceipt, type PilotDeletionAcknowledgement, type PilotDeletionConfig,
  type PilotDeletionFailure, type PilotDeletionReceipt, type PilotDeletionStatus
} from "./pilot-account-deletion-model";

type Notice = PilotDeletionFailure | "badPhone" | "smsFailed";

const deleteCopy = {
  en: {
    title: "Request account deletion",
    intro: "Verify the phone number on your ZooGet account to send an account deletion request for review.",
    review: "Submitting a request stops new checkout. You can still sign in to track existing orders, get support, and check refunds while ZooGet reviews your request.",
    disabled: "Account deletion requests are unavailable on this site.",
    phone: "Phone number on your account", code: "Code from SMS", sendCode: "Send verification code",
    codeSent: "Enter the six-digit verification code sent by SMS.", changePhone: "Change number or request a new code",
    confirm: "I want ZooGet to review my request to delete my account", sendRequest: "Send deletion request",
    check: "Check request status", recover: "Verify phone and retry the same request", submittedAt: "Received",
    receiptStatus: {
      requested: { title: "Deletion request received", detail: "Your request is awaiting review." },
      under_review: { title: "Account deletion under review", detail: "ZooGet is reviewing your request." },
      ready_for_erasure: { title: "Approved for the next step", detail: "ZooGet approved your request for the next step of account deletion. Erasure is still pending." }
    },
    receiptAccess: "New checkout is paused for this account. Existing orders, support, and refunds are still available.",
    receiptHelp: "Keep this tab available to check the receipt, including after signing out or reloading.",
    restored: "Check the receipt saved in this tab. You can check it while signed out.",
    retryHelp: "Use the same account phone number to retry with a new verification code.",
    working: "Working…", back: "Back to ZooGet",
    notices: {
      badPhone: "Enter a valid Indian mobile number.",
      smsFailed: "We couldn’t send a code. Check the number on your account and try again later.",
      invalid_request: "We couldn’t process the request. Check your details and try again.",
      verification_failed: "We couldn’t verify this code. Check it or request a new SMS.",
      verification_rate_limited: "Too many verification attempts. Wait before trying again.",
      deletion_unavailable: "Account deletion requests are temporarily unavailable.",
      account_unavailable: "We couldn’t accept a deletion request for this account.",
      recent_sign_in_required: "Request a new verification code and try again.",
      request_conflict: "This receipt conflicts with another request. Check the receipt before trying again.",
      already_requested: "ZooGet already has a deletion request for this account. Check the receipt in the tab used to send it.",
      receipt_unavailable: "We couldn’t find a request with this receipt.",
      unavailable: "The request result is unavailable. Check the receipt after reconnecting.",
      unknown: "We couldn’t confirm the result. Check this receipt before retrying."
    }
  },
  ta: {
    title: "கணக்கை நீக்கக் கோரவும்",
    intro: "கணக்கு நீக்கக் கோரிக்கையை ஆய்வுக்கு அனுப்ப, உங்கள் ZooGet கணக்கின் கைபேசி எண்ணைச் சரிபார்க்கவும்.",
    review: "கோரிக்கையை அனுப்பியதும் புதிய ஆர்டர்களைப் பதிவு செய்ய முடியாது. ZooGet கோரிக்கையை ஆய்வு செய்யும்போது உள்நுழைந்து ஏற்கெனவே உள்ள ஆர்டர்களைக் கண்காணிக்கவும், உதவி பெறவும், பணத்திருப்பல்களைச் சரிபார்க்கவும் முடியும்.",
    disabled: "இந்தத் தளத்தில் கணக்கு நீக்கக் கோரிக்கைகளை அனுப்ப முடியாது.",
    phone: "உங்கள் கணக்கின் கைபேசி எண்", code: "குறுஞ்செய்தியில் வந்த குறியீடு", sendCode: "சரிபார்ப்புக் குறியீட்டை அனுப்பு",
    codeSent: "குறுஞ்செய்தியில் வந்த ஆறு இலக்கச் சரிபார்ப்புக் குறியீட்டை உள்ளிடவும்.", changePhone: "எண்ணை மாற்றவும் அல்லது புதிய குறியீட்டைக் கோரவும்",
    confirm: "என் கணக்கை நீக்கும் கோரிக்கையை ZooGet ஆய்வு செய்ய விரும்புகிறேன்", sendRequest: "கணக்கு நீக்கக் கோரிக்கையை அனுப்பு",
    check: "கோரிக்கையின் நிலையைச் சரிபார்", recover: "எண்ணைச் சரிபார்த்து அதே கோரிக்கையை மீண்டும் முயல்",
    submittedAt: "பெறப்பட்ட நேரம்",
    receiptStatus: {
      requested: { title: "கணக்கு நீக்கக் கோரிக்கை பெறப்பட்டது", detail: "உங்கள் கோரிக்கை ஆய்வுக்காகக் காத்திருக்கிறது." },
      under_review: { title: "கணக்கு நீக்கக் கோரிக்கை ஆய்வில் உள்ளது", detail: "ZooGet உங்கள் கோரிக்கையை ஆய்வு செய்கிறது." },
      ready_for_erasure: { title: "அடுத்த கட்டத்திற்கு ஒப்புதல் கிடைத்துள்ளது", detail: "கணக்கு நீக்கத்தின் அடுத்த கட்டத்திற்கு ZooGet ஒப்புதல் அளித்துள்ளது. தரவு நீக்கம் இன்னும் நிலுவையில் உள்ளது." }
    },
    receiptAccess: "இந்தக் கணக்கில் புதிய ஆர்டர்களைப் பதிவு செய்ய முடியாது. ஏற்கெனவே உள்ள ஆர்டர்கள், உதவி மற்றும் பணத்திருப்பல் வசதிகள் தொடரும்.",
    receiptHelp: "வெளியேறிய அல்லது பக்கத்தை மீண்டும் ஏற்றிய பிறகும் இந்தத் தாவலில் கோரிக்கைப் பதிவைச் சரிபார்க்கலாம்.",
    restored: "இந்தத் தாவலில் சேமித்த கோரிக்கைப் பதிவைச் சரிபார்க்கவும். கணக்கில் உள்நுழையாமலும் சரிபார்க்கலாம்.",
    retryHelp: "புதிய குறியீட்டுடன் மீண்டும் முயல அதே கணக்கின் கைபேசி எண்ணைப் பயன்படுத்தவும்.",
    working: "செயலாக்கப்படுகிறது…", back: "ZooGet-க்குத் திரும்பவும்",
    notices: {
      badPhone: "செல்லுபடியான இந்தியக் கைபேசி எண்ணை உள்ளிடவும்.",
      smsFailed: "குறியீட்டை அனுப்ப முடியவில்லை. உங்கள் கணக்கின் எண்ணைச் சரிபார்த்துப் பிறகு மீண்டும் முயலவும்.",
      invalid_request: "கோரிக்கையைச் செயலாக்க முடியவில்லை. விவரங்களைச் சரிபார்த்து மீண்டும் முயலவும்.",
      verification_failed: "குறியீட்டைச் சரிபார்க்க முடியவில்லை. அதைச் சரிபார்க்கவும் அல்லது புதிய குறுஞ்செய்தியைக் கோரவும்.",
      verification_rate_limited: "பல முறை சரிபார்க்க முயன்றுள்ளீர்கள். சிறிது நேரம் கழித்து மீண்டும் முயலவும்.",
      deletion_unavailable: "கணக்கு நீக்கக் கோரிக்கைகளைத் தற்காலிகமாக அனுப்ப முடியாது.",
      account_unavailable: "இந்தக் கணக்கிற்கு நீக்கக் கோரிக்கையை ஏற்க முடியவில்லை.",
      recent_sign_in_required: "புதிய சரிபார்ப்புக் குறியீட்டைக் கோரி மீண்டும் முயலவும்.",
      request_conflict: "இந்தக் கோரிக்கைப் பதிவு வேறொரு கோரிக்கையுடன் முரண்படுகிறது. மீண்டும் முயல்வதற்கு முன் பதிவைச் சரிபார்க்கவும்.",
      already_requested: "இந்தக் கணக்கிற்கு ZooGet ஏற்கெனவே நீக்கக் கோரிக்கையைப் பெற்றுள்ளது. அதை அனுப்பிய தாவலில் பதிவைச் சரிபார்க்கவும்.",
      receipt_unavailable: "இந்தப் பதிவுக்கான கோரிக்கையைக் கண்டறிய முடியவில்லை.",
      unavailable: "கோரிக்கையின் முடிவு கிடைக்கவில்லை. இணையம் இணைந்தபின் பதிவைச் சரிபார்க்கவும்.",
      unknown: "முடிவை உறுதிசெய்ய முடியவில்லை. மீண்டும் முயல்வதற்கு முன் இந்தப் பதிவைச் சரிபார்க்கவும்."
    }
  }
} satisfies Record<Language, {
  notices: Record<Notice, string>; receiptStatus: Record<PilotDeletionStatus, { title: string; detail: string }>
} & Record<string, unknown>>;

type Flow = { kind: "loading" } | { kind: "disabled" } |
  { kind: "phone"; phone?: string; receipt?: PilotDeletionReceipt } |
  { kind: "code"; phone: string; receipt?: PilotDeletionReceipt } |
  { kind: "receipt"; receipt: PilotDeletionReceipt; acknowledgement?: PilotDeletionAcknowledgement; mayRetry?: boolean };

export function PilotAccountDeletion({ config }: { config: PilotDeletionConfig }) {
  const [language, setLanguage] = useState<Language>("en");
  const [flow, setFlow] = useState<Flow>({ kind: "loading" });
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<Notice>();
  const working = useRef(false);
  const auth = useRef<SupabaseClient>(null);
  const codeInput = useRef<HTMLInputElement>(null);
  const labels = deleteCopy[language];
  const acknowledgement = flow.kind === "receipt" ? flow.acknowledgement : undefined;

  useEffect(() => {
    if (window.location.hash === "#ta") setLanguage("ta");
    if (window.location.origin !== config.webOrigin) {
      setFlow({ kind: "disabled" });
      return;
    }
    const receipt = readPilotDeletionReceipt();
    setFlow(receipt ? { kind: "receipt", receipt } : { kind: "phone" });
  }, [config.webOrigin]);
  useEffect(() => { document.documentElement.lang = language; }, [language]);
  useEffect(() => { if (flow.kind === "code") codeInput.current?.focus(); }, [flow.kind]);

  async function sendCode(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (flow.kind !== "phone" || working.current) return;
    const data = new FormData(event.currentTarget);
    const phone = normalizePilotDeletionPhone(String(data.get("phone") ?? ""));
    if (!phone) { setNotice("badPhone"); return; }
    working.current = true;
    setBusy(true);
    setNotice(undefined);
    try {
      auth.current ??= createClient(config.databaseUrl, config.publishableKey, {
        auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false, storageKey: "zooget-pilot-deletion-otp" },
        global: { fetch: (input, init) => fetch(input, {
          ...init, credentials: "omit", signal: init?.signal
            ? AbortSignal.any([init.signal, AbortSignal.timeout(20_000)]) : AbortSignal.timeout(20_000)
        }) }
      });
      const { error } = await auth.current.auth.signInWithOtp({ phone, options: { shouldCreateUser: false, channel: "sms" } });
      if (error) setNotice("smsFailed");
      else setFlow({ kind: "code", phone, receipt: flow.receipt });
    } catch {
      setNotice("smsFailed");
    } finally {
      working.current = false;
      setBusy(false);
    }
  }

  async function submitRequest(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (flow.kind !== "code" || working.current) return;
    const form = event.currentTarget;
    const data = new FormData(form);
    const code = String(data.get("code") ?? "");
    if (code.length !== 6 || !/^[0-9]{6}$/.test(code) || data.get("confirmed") !== "on") return;
    const receipt = flow.receipt ?? createPilotDeletionReceipt();
    savePilotDeletionReceipt(receipt);
    form.reset();
    working.current = true;
    setBusy(true);
    setNotice(undefined);
    try {
      const result = await requestPilotAccountDeletion(config, receipt, { phone: flow.phone, code });
      setFlow({ kind: "receipt", receipt, acknowledgement: result });
    } catch (error) {
      const failure = error instanceof PilotDeletionError ? error.code : "unknown";
      setNotice(failure);
      if (failure === "verification_failed" || failure === "verification_rate_limited" || failure === "invalid_request") {
        setFlow({ ...flow, receipt });
      } else if (failure === "recent_sign_in_required") {
        setFlow({ kind: "phone", phone: flow.phone, receipt });
      } else {
        setFlow({ kind: "receipt", receipt });
      }
    } finally {
      working.current = false;
      setBusy(false);
    }
  }

  async function checkReceipt() {
    if (flow.kind !== "receipt" || working.current) return;
    working.current = true;
    setBusy(true);
    setNotice(undefined);
    try {
      const result = await requestPilotAccountDeletion(config, flow.receipt);
      setFlow({ kind: "receipt", receipt: flow.receipt, acknowledgement: result });
    } catch (error) {
      const failure = error instanceof PilotDeletionError ? error.code : "unknown";
      setNotice(failure);
      setFlow({ ...flow, mayRetry: !flow.acknowledgement && failure === "receipt_unavailable" });
    } finally {
      working.current = false;
      setBusy(false);
    }
  }

  return <>
    <header className="topbar">
      <div className="shell nav-inner">
        <Brand />
        <button className="quiet language" lang={language === "en" ? "ta" : "en"} onClick={() => {
          const next = language === "en" ? "ta" : "en";
          setLanguage(next);
          window.history.replaceState(window.history.state, "", `/account/delete${next === "ta" ? "#ta" : ""}`);
        }}>{language === "en" ? "தமிழ்" : "English"}</button>
      </div>
    </header>
    <main className="operations account-deletion">
      <h1>{labels.title}</h1>
      {flow.kind === "loading" ? <p role="status">{labels.working}</p> : flow.kind === "disabled" ? <p>{labels.disabled}</p> : <>
        <p>{labels.intro}</p>
        <p>{labels.review}</p>
        <div className="operation-card account-deletion-card" aria-busy={busy}>
          {flow.kind === "phone" && <form className="account-form" onSubmit={sendCode}>
            {flow.receipt && <p>{labels.retryHelp}</p>}
            <label>{labels.phone}<input name="phone" type="tel" autoComplete="tel" placeholder="+91" defaultValue={flow.phone}
              maxLength={20} required disabled={busy} /></label>
            <button className="primary" type="submit" disabled={busy}>{busy ? labels.working : labels.sendCode}</button>
          </form>}
          {flow.kind === "code" && <form className="account-form" onSubmit={submitRequest}>
            <p role="status">{labels.codeSent}</p>
            <label>{labels.code}<input ref={codeInput} name="code" autoComplete="one-time-code" inputMode="numeric"
              pattern="[0-9]{6}" minLength={6} maxLength={6} required disabled={busy} /></label>
            <label className="account-deletion-confirm">
              <input name="confirmed" type="checkbox" required disabled={busy} />{labels.confirm}
            </label>
            <button className="primary" type="submit" disabled={busy}>{busy ? labels.working : labels.sendRequest}</button>
            <button className="quiet" type="button" disabled={busy} onClick={() => {
              setFlow({ kind: "phone", phone: flow.phone, receipt: flow.receipt });
              setNotice(undefined);
            }}>{labels.changePhone}</button>
          </form>}
          {flow.kind === "receipt" && <>
            {acknowledgement ? <div role="status">
              <h2 className="account-deletion-success">{labels.receiptStatus[acknowledgement.status].title}</h2>
              <p>{labels.receiptStatus[acknowledgement.status].detail}</p>
              <p>{labels.receiptAccess}</p>
              <p>{labels.submittedAt} <time dateTime={acknowledgement.requestedAt}>{new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
                dateStyle: "medium", timeStyle: "short", timeZone: "Asia/Kolkata"
              }).format(new Date(acknowledgement.requestedAt))}</time></p>
            </div> : <p>{labels.restored}</p>}
            <button className="quiet" type="button" onClick={checkReceipt} disabled={busy}>{busy ? labels.working : labels.check}</button>
            {flow.mayRetry && <button className="quiet" type="button" disabled={busy} onClick={() => {
              setFlow({ kind: "phone", receipt: flow.receipt });
              setNotice(undefined);
            }}>{labels.recover}</button>}
            <p className="account-deletion-note">{labels.receiptHelp}</p>
          </>}
          {notice && <p role="alert" className="error">{labels.notices[notice]}</p>}
        </div>
      </>}
      <a className="account-deletion-back" href="/">{labels.back}</a>
    </main>
  </>;
}
