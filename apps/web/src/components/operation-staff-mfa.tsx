"use client";

import type { Factor, Session, SupabaseClient } from "@supabase/supabase-js";
import type { Language } from "@zooget/core";
import { useCallback, useEffect, useRef, useState, type FormEvent } from "react";
import "./operation-staff-mfa.css";

const copy = {
  en: {
    title: "Verify your staff sign-in",
    loading: "Checking your authenticator setup…",
    loadError: "Could not check your authenticators. Try again.",
    enrollHint: "Add ZooGet to an authenticator app to continue to staff tools.",
    enroll: "Set up authenticator",
    enrollError: "Could not start authenticator setup. Check your setup again before retrying.",
    scanHint: "Scan this QR code with your authenticator app, then enter its six-digit code.",
    qrAlt: "ZooGet authenticator setup QR code",
    manualKey: "Enter the setup key manually",
    closeSetup: "Close setup",
    challengeHint: "Enter the six-digit code from your authenticator app.",
    resumeHint: "If you already added ZooGet to your authenticator app, enter its code to finish setup. Otherwise, reset the incomplete setup.",
    unsupported: "Ask your staff account administrator for help setting up an authenticator app.",
    select: "Authenticator",
    unnamed: (number: number) => `Authenticator ${number}`,
    code: "Authenticator code",
    verify: "Verify and continue",
    verifyError: "Could not verify the code. Enter a fresh code from your authenticator and try again.",
    reset: "Reset incomplete setup",
    resetError: "Could not reset the incomplete setup. Check your setup again before retrying.",
    retry: "Check authenticator setup",
    working: "Working…"
  },
  ta: {
    title: "ஊழியர் உள்நுழைவை உறுதிசெய்யுங்கள்",
    loading: "அங்கீகாரச் செயலியின் அமைப்பு சரிபார்க்கப்படுகிறது…",
    loadError: "அங்கீகாரச் செயலிகளைச் சரிபார்க்க முடியவில்லை. மீண்டும் முயற்சிக்கவும்.",
    enrollHint: "ஊழியர் கருவிகளைப் பயன்படுத்த ZooGet-ஐ அங்கீகாரச் செயலியில் சேர்க்கவும்.",
    enroll: "அங்கீகாரச் செயலியை அமைக்கவும்",
    enrollError: "அமைப்பைத் தொடங்க முடியவில்லை. மீண்டும் முயற்சிக்கும் முன் அமைப்பைச் சரிபார்க்கவும்.",
    scanHint: "அங்கீகாரச் செயலியில் இந்த QR குறியீட்டை ஸ்கேன் செய்து, செயலி காட்டும் ஆறு இலக்கக் குறியீட்டை உள்ளிடவும்.",
    qrAlt: "ZooGet அங்கீகாரச் செயலியை அமைப்பதற்கான QR குறியீடு",
    manualKey: "அமைப்புச் சாவியை கைமுறையாக உள்ளிடவும்",
    closeSetup: "அமைப்பை மூடு",
    challengeHint: "அங்கீகாரச் செயலி காட்டும் ஆறு இலக்கக் குறியீட்டை உள்ளிடவும்.",
    resumeHint: "ZooGet-ஐ ஏற்கெனவே அங்கீகாரச் செயலியில் சேர்த்திருந்தால், அமைப்பை முடிக்க அதன் குறியீட்டை உள்ளிடவும். இல்லையெனில், முடிக்காத அமைப்பை மீட்டமைக்கவும்.",
    unsupported: "அங்கீகாரச் செயலியை அமைக்க உங்கள் ஊழியர் கணக்கு நிர்வாகியிடம் உதவி கேட்கவும்.",
    select: "அங்கீகாரச் செயலி",
    unnamed: (number: number) => `அங்கீகாரச் செயலி ${number}`,
    code: "அங்கீகாரக் குறியீடு",
    verify: "உறுதிசெய்து தொடரவும்",
    verifyError: "குறியீட்டை உறுதிசெய்ய முடியவில்லை. செயலி காட்டும் புதிய குறியீட்டுடன் மீண்டும் முயற்சிக்கவும்.",
    reset: "முடிக்காத அமைப்பை மீட்டமைக்கவும்",
    resetError: "முடிக்காத அமைப்பை மீட்டமைக்க முடியவில்லை. மீண்டும் முயற்சிக்கும் முன் அமைப்பைச் சரிபார்க்கவும்.",
    retry: "அங்கீகாரச் செயலியின் அமைப்பைச் சரிபார்",
    working: "செயல்படுகிறது…"
  }
};

type FactorList = { state: "loading" | "error" } | { state: "ready"; factors: Factor[] };
type Setup = { factorId: string; qrCode: string | null; key: string };
type ActionError = "enrollError" | "verifyError" | "resetError";

const supabaseQrPrefix = "data:image/svg+xml;utf-8,";

function authenticatorQr(raw: string) {
  // Render the SDK's SVG as an image. It must never be inserted as DOM markup.
  return raw.startsWith(supabaseQrPrefix)
    ? `data:image/svg+xml,${encodeURIComponent(raw.slice(supabaseQrPrefix.length))}`
    : null;
}

export function StaffMfa({ client, userId, language, onVerified }: {
  client: SupabaseClient;
  userId: string;
  language: Language;
  onVerified: (session: Session) => void;
}) {
  const labels = copy[language];
  const [result, setResult] = useState<FactorList>({ state: "loading" });
  const [setup, setSetup] = useState<Setup | null>(null);
  const [selected, setSelected] = useState("");
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<ActionError>();
  const active = useRef(false);
  const working = useRef(false);
  const lookup = useRef(0);

  const sessionForUser = useCallback(async () => {
    const { data, error: failure } = await client.auth.getSession();
    if (failure || data.session?.user.id !== userId) throw new Error("Staff session changed");
    return data.session;
  }, [client, userId]);

  const readFactors = useCallback(async () => {
    await sessionForUser();
    const { data, error: failure } = await client.auth.mfa.listFactors();
    if (failure || !data) throw new Error("Could not load staff authenticators");
    return data.all;
  }, [client, sessionForUser]);

  const reload = useCallback(async () => {
    const request = ++lookup.current;
    setResult({ state: "loading" });
    setError(undefined);
    setSetup(null);
    setSelected("");
    setCode("");
    try {
      const factors = await readFactors();
      if (lookup.current === request) setResult({ state: "ready", factors });
    } catch {
      if (lookup.current === request) setResult({ state: "error" });
    }
  }, [readFactors]);

  useEffect(() => {
    active.current = true;
    void reload();
    return () => {
      active.current = false;
      ++lookup.current;
    };
  }, [reload]);

  const factors = result.state === "ready" ? result.factors : [];
  const hasVerifiedFactor = factors.some(factor => factor.status === "verified");
  const totp = factors.filter(factor => factor.factor_type === "totp" &&
    factor.status === (hasVerifiedFactor ? "verified" : "unverified"));
  const factor = totp.find(option => option.id === selected) ?? totp[0];
  const factorId = setup?.factorId ?? factor?.id;

  async function run(action: () => Promise<void>, failure: ActionError) {
    if (working.current) return;
    working.current = true;
    setBusy(true);
    setError(undefined);
    try {
      await sessionForUser();
      if (active.current) await action();
    } catch {
      if (active.current) setError(failure);
    } finally {
      working.current = false;
      if (active.current) setBusy(false);
    }
  }

  function beginSetup() {
    void run(async () => {
      const { data, error: failure } = await client.auth.mfa.enroll({ factorType: "totp", issuer: "ZooGet" });
      if (failure || !data?.totp?.secret) throw new Error("Could not start staff authenticator setup");
      if (active.current) setSetup({ factorId: data.id, qrCode: authenticatorQr(data.totp.qr_code), key: data.totp.secret });
    }, "enrollError");
  }

  function verify(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!factorId || !/^\d{6}$/.test(code)) return;
    const submittedCode = code;
    setCode("");
    void run(async () => {
      const { data, error: failure } = await client.auth.mfa.challengeAndVerify({ factorId, code: submittedCode });
      if (failure || data?.user.id !== userId) throw new Error("Staff authenticator verification failed");
      const session = await sessionForUser();
      const { data: assurance, error: assuranceFailure } = await client.auth.mfa.getAuthenticatorAssuranceLevel(session.access_token);
      if (assuranceFailure || assurance?.currentLevel !== "aal2") throw new Error("Staff session lacks verified assurance");
      if (active.current) {
        setSetup(null);
        onVerified(session);
      }
    }, "verifyError");
  }

  function resetPendingSetup() {
    if (!factor || factor.status !== "unverified") return;
    void run(async () => {
      const current = await readFactors();
      // Only discard an incomplete setup. Never remove a verified factor from this screen.
      if (!current.some(item => item.id === factor.id && item.factor_type === "totp" && item.status === "unverified")) {
        await reload();
        return;
      }
      const { error: failure } = await client.auth.mfa.unenroll({ factorId: factor.id });
      if (failure) throw new Error("Could not reset incomplete staff authenticator setup");
      if (active.current) await reload();
    }, "resetError");
  }

  return <section className="operation-card staff-mfa" aria-labelledby="staff-mfa-heading">
    <h2 id="staff-mfa-heading">{labels.title}</h2>
    {result.state === "loading" && <p role="status">{labels.loading}</p>}
    {result.state === "error" && <p role="alert" className="error">{labels.loadError}</p>}
    {result.state === "ready" && (setup ? <>
      <p>{labels.scanHint}</p>
      {setup.qrCode && <img src={setup.qrCode} alt={labels.qrAlt} width={192} height={192} />}
      <details open={!setup.qrCode || undefined}>
        <summary>{labels.manualKey}</summary>
        <code className="staff-mfa-key">{setup.key}</code>
      </details>
    </> : factor ? <p>{hasVerifiedFactor ? labels.challengeHint : labels.resumeHint}</p>
      : <p>{hasVerifiedFactor ? labels.unsupported : labels.enrollHint}</p>)}
    {result.state === "ready" && factorId && <form className="account-form" onSubmit={verify}>
      {!setup && totp.length > 1 && <label>{labels.select}
        <select value={factor?.id} disabled={busy} onChange={event => {
          setSelected(event.target.value);
          setCode("");
          setError(undefined);
        }}>
          {totp.map((item, index) => <option key={item.id} value={item.id}>{item.friendly_name || labels.unnamed(index + 1)}</option>)}
        </select>
      </label>}
      <label>{labels.code}
        <input autoComplete="one-time-code" inputMode="numeric" minLength={6} maxLength={6} pattern="[0-9]{6}"
          required value={code} disabled={busy} onChange={event => setCode(event.target.value.replace(/[^0-9]/g, ""))} />
      </label>
      <div className="staff-mfa-actions">
        <button className="primary" type="submit" disabled={busy || code.length !== 6}>{busy ? labels.working : labels.verify}</button>
        {setup && <button className="quiet" type="button" disabled={busy} onClick={() => void reload()}>{labels.closeSetup}</button>}
        {!setup && !hasVerifiedFactor && <button className="quiet" type="button" disabled={busy} onClick={resetPendingSetup}>{labels.reset}</button>}
      </div>
    </form>}
    {result.state === "ready" && !hasVerifiedFactor && !factorId && (!error || busy) &&
      <button className="primary" type="button" disabled={busy} onClick={beginSetup}>{busy ? labels.working : labels.enroll}</button>}
    {error && <p className="error" role="alert">{labels[error]}</p>}
    {(result.state === "error" || error === "enrollError" || error === "resetError" ||
      (result.state === "ready" && hasVerifiedFactor && !factorId)) &&
      <button className="quiet" type="button" disabled={busy} onClick={() => void reload()}>{labels.retry}</button>}
  </section>;
}
