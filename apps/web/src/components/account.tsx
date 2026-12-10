import { useRef, useState } from "react";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Language } from "@zooget/core";
import { copy } from "./copy";

type Labels = (typeof copy)[Language];

export function Account({ labels, client, signedIn, checkoutLocked = false, allowSignup = true }: {
  labels: Labels; client: SupabaseClient; signedIn: boolean; checkoutLocked?: boolean; allowSignup?: boolean;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [phone, setPhone] = useState("");
  const [code, setCode] = useState("");
  const [submittedPhone, setSubmittedPhone] = useState("");
  const [working, setWorking] = useState(false);
  const [error, setError] = useState<"badPhone" | "authError">();

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (working) return;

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
  }

  return <>
    {signedIn ? <button className="quiet" onClick={signOut} disabled={checkoutLocked}>{labels.signOut}</button>
      : <button className="quiet" onClick={() => dialog.current?.showModal()}>{labels.signIn}</button>}
    <dialog ref={dialog} aria-labelledby="account-heading">
      <div className="dialog-head">
        <h2 id="account-heading">{labels.signIn}</h2>
        <button className="quiet" onClick={() => dialog.current?.close()}>{labels.close}</button>
      </div>
      <form onSubmit={submit} className="account-form">
        {submittedPhone ? <label>{labels.code}
          <input key="code" autoComplete="one-time-code" inputMode="numeric" required minLength={6} maxLength={6}
            value={code} onChange={(event) => setCode(event.target.value.replace(/\D/g, ""))} />
        </label> : <label>{labels.phone}
          <input key="phone" placeholder="+91" autoComplete="tel" inputMode="tel" maxLength={20} required
            value={phone} onChange={(event) => setPhone(event.target.value)} />
        </label>}
        {submittedPhone && <button type="button" className="quiet" disabled={working} onClick={() => {
          setSubmittedPhone("");
          setCode("");
          setError(undefined);
        }}>{labels.changePhone}</button>}
        {error && <p role="alert" className="error">{labels[error]}</p>}
        <button className="primary" disabled={working} type="submit">
          {working ? labels.working : submittedPhone ? labels.verifyCode : labels.sendCode}
        </button>
      </form>
    </dialog>
  </>;
}
