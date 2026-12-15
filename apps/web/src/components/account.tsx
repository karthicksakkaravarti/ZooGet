import { useRef, useState } from "react";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Language } from "@zooget/core";
import { copy } from "./copy";

type Labels = (typeof copy)[Language];

export function Account({ labels, client, signedIn, checkoutLocked = false, allowSignup = true, stagingEmail, settings, inline = false }: {
  labels: Labels; client: SupabaseClient; signedIn: boolean; checkoutLocked?: boolean; allowSignup?: boolean;
  inline?: boolean;
  stagingEmail?: { email: string; password: string; retry: string };
  settings?: { title: string; deleteLabel: string; deleteHref: string; openDeleteInNewTab?: boolean };
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [phone, setPhone] = useState("");
  const [code, setCode] = useState("");
  const [submittedPhone, setSubmittedPhone] = useState("");
  const [working, setWorking] = useState(false);
  const [error, setError] = useState<"badPhone" | "authError">();
  const showSettings = signedIn && settings;

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (working) return;

    if (stagingEmail) {
      const form = event.currentTarget;
      const fields = new FormData(form);
      const email = String(fields.get("email") ?? "").trim();
      const password = String(fields.get("password") ?? "");
      setError(undefined);
      setWorking(true);
      try {
        const { data, error: signInError } = await client.auth.signInWithPassword({ email, password });
        if (signInError || !data.session) throw new Error("Staging email sign-in failed");
        dialog.current?.close();
      } catch {
        setError("authError");
      } finally {
        const passwordField = form.elements.namedItem("password");
        if (passwordField instanceof HTMLInputElement) passwordField.value = "";
        setWorking(false);
      }
      return;
    }

    const nationalPhone = phone.replace(/[\s-]/g, "").replace(/^\+91/, "");
    if (!submittedPhone && !/^[6-9]\d{9}$/.test(nationalPhone)) {
      setError("badPhone");
      return;
    }

    setError(undefined);
    setWorking(true);
    try {
      if (submittedPhone) {
        const result = await client.auth.verifyOtp({ phone: submittedPhone, token: code, type: "sms" });
        if (result.error || !result.data.session) throw new Error("OTP verification failed");
        setSubmittedPhone("");
        setCode("");
        dialog.current?.close();
      } else {
        const e164 = `+91${nationalPhone}`;
        const result = await client.auth.signInWithOtp({ phone: e164, options: { shouldCreateUser: allowSignup } });
        if (result.error) throw new Error("OTP request failed");
        setSubmittedPhone(e164);
      }
    } catch {
      setError("authError");
    } finally {
      setWorking(false);
    }
  }

  async function signOut() {
    if ((await client.auth.signOut({ scope: "local" })).error) {
      setError("authError");
      dialog.current?.showModal();
      return;
    }
    if (showSettings) dialog.current?.close();
  }

  const signInForm = <form onSubmit={submit} className="account-form">
    {stagingEmail ? <>
      <label>{stagingEmail.email}
        <input type="email" name="email" autoComplete="username" required maxLength={254} />
      </label>
      <label>{stagingEmail.password}
        <input type="password" name="password" autoComplete="current-password" required />
      </label>
    </> : submittedPhone ? <label>{labels.code}
      <input key="code" autoComplete="one-time-code" inputMode="numeric" required minLength={6} maxLength={6}
        value={code} onChange={(event) => setCode(event.target.value.replace(/\D/g, ""))} />
    </label> : <label>{labels.phone}
      <input key="phone" placeholder="+91" autoComplete="tel" inputMode="tel" maxLength={20} required
        value={phone} onChange={(event) => setPhone(event.target.value)} />
    </label>}
    {!stagingEmail && submittedPhone && <button type="button" className="quiet" disabled={working} onClick={() => {
      setSubmittedPhone("");
      setCode("");
      setError(undefined);
    }}>{labels.changePhone}</button>}
    {error && <p role="alert" className="error">{stagingEmail?.retry ?? labels[error]}</p>}
    <button className="primary" disabled={working} type="submit">
      {working ? labels.working : stagingEmail ? labels.signIn : submittedPhone ? labels.verifyCode : labels.sendCode}
    </button>
  </form>;
  if (inline && !signedIn) return signInForm;

  return <>
    {showSettings ? <button className="quiet" disabled={checkoutLocked}
      onClick={() => dialog.current?.showModal()}>{showSettings.title}</button>
      : signedIn ? <button className="quiet" onClick={signOut} disabled={checkoutLocked}>{labels.signOut}</button>
      : <button className="quiet" onClick={() => dialog.current?.showModal()}>{labels.signIn}</button>}
    <dialog ref={dialog} aria-labelledby="account-heading" onClose={event => {
      if (stagingEmail) event.currentTarget.querySelector("form")?.reset();
    }}>
      <div className="dialog-head">
        <h2 id="account-heading">{showSettings ? showSettings.title : labels.signIn}</h2>
        <button className="quiet" onClick={() => dialog.current?.close()}>{labels.close}</button>
      </div>
      {showSettings ? <div className="account-actions">
        <a className="quiet" href={showSettings.deleteHref} target={showSettings.openDeleteInNewTab ? "_blank" : undefined}
          rel={showSettings.openDeleteInNewTab ? "noopener noreferrer" : undefined}>{showSettings.deleteLabel}</a>
        <button className="quiet" onClick={signOut} disabled={checkoutLocked}>{labels.signOut}</button>
        {error && <p role="alert" className="error">{labels[error]}</p>}
      </div> : signInForm}
    </dialog>
  </>;
}
