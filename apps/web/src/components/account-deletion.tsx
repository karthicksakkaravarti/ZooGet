"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import { createClient } from "@supabase/supabase-js";
import {
  AccountDeletionError, createStorefrontClient,
  type AccountDeletionErrorCode, type Language, type StagingAccountDeletionReceipt
} from "@zooget/core";
import { Brand } from "./brand";
import {
  markStagingStorefrontReset, readStagingDeletionReceipt, saveStagingDeletionReceipt,
  stagingAccountDeletionConfig as config
} from "./staging-account-deletion";

type Notice = AccountDeletionErrorCode | "signInFailed" | "sameAccount" | "receiptMissing" | "restoredReceiptMissing";
const copy = {
  en: {
    title: "Delete account",
    intro: "For approved disposable ZooGet staging accounts only. Deletion permanently removes access to this test account.",
    disabled: "Account deletion is unavailable on this site.",
    email: "Staging customer email",
    password: "Password",
    verify: "Verify sign-in",
    verified: "Sign-in verified.",
    confirm: "I confirm I want to delete this disposable staging account",
    delete: "Delete account",
    retry: "Retry deletion",
    check: "Check deletion status",
    keepOpen: "Keep this page open to check or retry the same request.",
    restored: "Check the status of your previous deletion request.",
    working: "Working…",
    deleted: "Account deleted.",
    back: "Back to ZooGet",
    notices: {
      signInFailed: "Sign-in failed. Check your staging account email and password.",
      sameAccount: "Sign in with the same account to retry this request.",
      receiptMissing: "There is no deletion receipt yet. Check again or retry.",
      restoredReceiptMissing: "There is no deletion receipt yet. Check again from this tab.",
      account_unavailable: "Deletion is available for approved disposable staging accounts only.",
      recent_sign_in_required: "Verify your sign-in again to retry deletion.",
      account_in_use: "Linked activity or access prevents deletion of this test account.",
      request_conflict: "This request conflicts with an existing deletion request.",
      invalid_request: "We couldn’t process this deletion request.",
      unauthorized: "Verify your sign-in again to retry deletion.",
      unavailable: "Account deletion is unavailable right now. Check the request again from this page.",
      unknown: "We couldn’t confirm the result. Check the request again from this page."
    }
  },
  ta: {
    title: "கணக்கை நீக்கவும்",
    intro: "அனுமதிக்கப்பட்ட ZooGet சோதனைக் கணக்குகளுக்கு மட்டும். நீக்கிய பிறகு இந்தச் சோதனைக் கணக்கை மீண்டும் அணுக முடியாது.",
    disabled: "இந்தத் தளத்தில் கணக்கை நீக்கும் வசதி கிடைக்கவில்லை.",
    email: "சோதனை வாடிக்கையாளர் மின்னஞ்சல்",
    password: "கடவுச்சொல்",
    verify: "உள்நுழைவை உறுதிப்படுத்தவும்",
    verified: "உள்நுழைவு உறுதிப்படுத்தப்பட்டது.",
    confirm: "இந்தச் சோதனைக் கணக்கை நீக்க விரும்புவதை உறுதிப்படுத்துகிறேன்",
    delete: "கணக்கை நீக்கவும்",
    retry: "மீண்டும் நீக்க முயலவும்",
    check: "நீக்கத்தின் நிலையைச் சரிபார்க்கவும்",
    keepOpen: "இதே கோரிக்கையைச் சரிபார்க்க அல்லது மீண்டும் முயல இந்தப் பக்கத்தைத் திறந்து வைக்கவும்.",
    restored: "முந்தைய நீக்கக் கோரிக்கையின் நிலையைச் சரிபார்க்கவும்.",
    working: "செயலாக்கப்படுகிறது…",
    deleted: "கணக்கு நீக்கப்பட்டது.",
    back: "ZooGet-க்குத் திரும்பவும்",
    notices: {
      signInFailed: "உள்நுழைய முடியவில்லை. சோதனைக் கணக்கின் மின்னஞ்சலையும் கடவுச்சொல்லையும் சரிபார்க்கவும்.",
      sameAccount: "இந்தக் கோரிக்கையை மீண்டும் முயல அதே கணக்கில் உள்நுழையவும்.",
      receiptMissing: "நீக்கத்திற்கான உறுதிப்பதிவு இன்னும் கிடைக்கவில்லை. மீண்டும் சரிபார்க்கவும் அல்லது முயலவும்.",
      restoredReceiptMissing: "நீக்கத்திற்கான உறுதிப்பதிவு இன்னும் கிடைக்கவில்லை. இதே தாவலில் மீண்டும் சரிபார்க்கவும்.",
      account_unavailable: "அனுமதிக்கப்பட்ட சோதனைக் கணக்குகளை மட்டுமே நீக்க முடியும்.",
      recent_sign_in_required: "மீண்டும் முயலும் முன் உள்நுழைவை உறுதிப்படுத்தவும்.",
      account_in_use: "தொடர்புடைய செயல்பாடு அல்லது அணுகல் உரிமை இருப்பதால் இந்தச் சோதனைக் கணக்கை நீக்க முடியவில்லை.",
      request_conflict: "இந்தக் கோரிக்கை ஏற்கெனவே உள்ள நீக்கக் கோரிக்கையுடன் முரண்படுகிறது.",
      invalid_request: "இந்த நீக்கக் கோரிக்கையைச் செயலாக்க முடியவில்லை.",
      unauthorized: "மீண்டும் முயலும் முன் உள்நுழைவை உறுதிப்படுத்தவும்.",
      unavailable: "கணக்கை நீக்கும் வசதி தற்போது கிடைக்கவில்லை. இந்தப் பக்கத்திலிருந்து கோரிக்கையை மீண்டும் சரிபார்க்கவும்.",
      unknown: "முடிவை உறுதிப்படுத்த முடியவில்லை. இந்தப் பக்கத்திலிருந்து கோரிக்கையை மீண்டும் சரிபார்க்கவும்."
    }
  }
} satisfies Record<Language, { notices: Record<Notice, string> } & Record<string, unknown>>;

const storefront = config ? createStorefrontClient(config) : null;

export function AccountDeletion() {
  const [language, setLanguage] = useState<Language>("en");
  const [verified, setVerified] = useState(false);
  const [confirmed, setConfirmed] = useState(false);
  const [receiptState, setReceiptState] = useState<"loading" | "new" | "retry" | "status-only">("loading");
  const [deleted, setDeleted] = useState(false);
  const [busy, setBusy] = useState<"verify" | "delete" | "status">();
  const [notice, setNotice] = useState<Notice>();
  const working = useRef(false);
  const credentials = useRef<{ userId: string; accessToken: string }>(null);
  const pending = useRef<{ userId?: string; receipt: StagingAccountDeletionReceipt; uncertain?: boolean }>(null);
  const labels = copy[language];
  const hasReceipt = receiptState === "retry" || receiptState === "status-only";

  useEffect(() => {
    if (window.location.hash === "#ta") setLanguage("ta");
    if (!config) return;
    const receipt = readStagingDeletionReceipt();
    if (receipt) pending.current = { receipt };
    setReceiptState(receipt ? "status-only" : "new");
  }, []);
  useEffect(() => { document.documentElement.lang = language; }, [language]);

  async function verify(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!config || working.current || receiptState === "loading" || receiptState === "status-only") return;
    const form = event.currentTarget;
    const fields = new FormData(form);
    const email = String(fields.get("email") ?? "").trim();
    const password = String(fields.get("password") ?? "");
    const passwordField = form.elements.namedItem("password");
    if (passwordField instanceof HTMLInputElement) passwordField.value = "";
    working.current = true;
    setBusy("verify");
    setNotice(undefined);
    try {
      const { url, publishableKey } = config;
      const auth = createClient(url, publishableKey, {
        auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false, storageKey: "zooget-staging-account-deletion" }
      });
      const { data, error } = await auth.auth.signInWithPassword({ email, password });
      if (error || !data.session || !data.user) {
        setNotice("signInFailed");
        return;
      }
      if (pending.current && pending.current.userId !== data.user.id) {
        setNotice("sameAccount");
        return;
      }
      credentials.current = { userId: data.user.id, accessToken: data.session.access_token };
      setVerified(true);
    } catch {
      setNotice("signInFailed");
    } finally {
      working.current = false;
      setBusy(undefined);
    }
  }

  function clearReceipt() {
    pending.current = null;
    setConfirmed(false);
    setReceiptState("new");
    saveStagingDeletionReceipt(null);
  }

  function showDeleted() {
    credentials.current = null;
    setVerified(false);
    clearReceipt();
    setDeleted(true);
    markStagingStorefrontReset();
  }

  async function remove(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const verifiedAccount = credentials.current;
    if (!storefront || !verifiedAccount || working.current || receiptState === "status-only" ||
        (!confirmed && !pending.current)) return;
    working.current = true;
    setBusy("delete");
    setNotice(undefined);
    try {
      if (!pending.current) {
        const secret = crypto.getRandomValues(new Uint8Array(32));
        pending.current = {
          userId: verifiedAccount.userId,
          receipt: {
            requestId: crypto.randomUUID(),
            receiptSecret: Array.from(secret, byte => byte.toString(16).padStart(2, "0")).join("")
          }
        };
        setReceiptState("retry");
      }
      saveStagingDeletionReceipt(pending.current.receipt);
      await storefront.deleteStagingAccount(pending.current.receipt, verifiedAccount.accessToken);
      showDeleted();
    } catch (error) {
      const code = error instanceof AccountDeletionError ? error.code : "unknown";
      if (code === "recent_sign_in_required" || code === "unauthorized") {
        credentials.current = null;
        setVerified(false);
        if (!pending.current?.uncertain) saveStagingDeletionReceipt(null);
      }
      if (code === "account_unavailable" || code === "account_in_use" ||
          code === "request_conflict" || code === "invalid_request") clearReceipt();
      if (pending.current && (code === "unknown" || code === "unavailable")) pending.current.uncertain = true;
      setNotice(code);
    } finally {
      working.current = false;
      setBusy(undefined);
    }
  }

  async function checkStatus() {
    const request = pending.current;
    if (!storefront || !request || working.current) return;
    working.current = true;
    setBusy("status");
    setNotice(undefined);
    try {
      if (await storefront.getStagingAccountDeletionStatus(request.receipt) === "deleted") showDeleted();
      else setNotice(receiptState === "status-only" ? "restoredReceiptMissing" : "receiptMissing");
    } catch (error) {
      setNotice(error instanceof AccountDeletionError ? error.code : "unknown");
    } finally {
      working.current = false;
      setBusy(undefined);
    }
  }

  return <>
    <header className="topbar">
      <div className="shell nav-inner">
        <Brand />
        <button className="quiet language" lang={language === "en" ? "ta" : "en"}
          onClick={() => setLanguage(language === "en" ? "ta" : "en")}>{language === "en" ? "தமிழ்" : "English"}</button>
      </div>
    </header>
    <main className="operations account-deletion">
      <h1>{labels.title}</h1>
      {deleted ? <p className="account-deletion-success" role="status">{labels.deleted}</p>
        : !config ? <p>{labels.disabled}</p>
        : <>
          <p>{labels.intro}</p>
          <div className="operation-card account-deletion-card" aria-busy={Boolean(busy)}>
            {receiptState === "loading" ? <p role="status">{labels.working}</p>
              : receiptState === "status-only" ? <p>{labels.restored}</p>
              : verified ? <form className="account-form" onSubmit={remove}>
              <p role="status">{labels.verified}</p>
              {!hasReceipt && <label className="account-deletion-confirm">
                <input type="checkbox" required checked={confirmed} onChange={event => setConfirmed(event.target.checked)} />
                {labels.confirm}
              </label>}
              <button className="primary" type="submit" disabled={Boolean(busy) || (!hasReceipt && !confirmed)}>
                {busy === "delete" ? labels.working : hasReceipt ? labels.retry : labels.delete}
              </button>
            </form> : <form className="account-form" onSubmit={verify}>
              <label>{labels.email}<input type="email" name="email" autoComplete="username" maxLength={254} required /></label>
              <label>{labels.password}<input type="password" name="password" autoComplete="current-password" required /></label>
              <button className="primary" type="submit" disabled={Boolean(busy)}>{busy === "verify" ? labels.working : labels.verify}</button>
            </form>}
            {hasReceipt && <>
              <button className="quiet" type="button" onClick={checkStatus} disabled={Boolean(busy)}>
                {busy === "status" ? labels.working : labels.check}
              </button>
              {receiptState === "retry" && <p className="account-deletion-note">{labels.keepOpen}</p>}
            </>}
            {notice && <p role="alert" className="error">{labels.notices[notice]}</p>}
          </div>
        </>}
      <a className="account-deletion-back" href="/">{labels.back}</a>
    </main>
  </>;
}
