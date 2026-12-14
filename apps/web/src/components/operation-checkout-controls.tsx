"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import {
  CheckoutControlError, type CheckoutControlRequest, type createStorefrontClient, type HubCheckoutControl, type Language
} from "@zooget/core";
import { CheckoutWindows } from "./operation-checkout-windows";

export const checkoutControlCopy = {
  en: {
    title: "Checkout controls",
    open: "Manual checkout enabled", paused: "Checkout is paused", areaUnavailable: "Delivery area unavailable",
    unknownState: "Waiting for checkout status", reviewPause: "Pause new checkout", reviewReopen: "Reopen checkout",
    confirmPause: "Confirm pause", confirmReopen: "Confirm reopen", cancel: "Cancel", reason: "Reason",
    reasonHint: "Enter 3–160 characters for the audit history.",
    pauseEffect: "Customers can release unpaid holds, or the holds will expire at the original time. Existing Razorpay payment sessions and accepted orders can continue. New holds and payment starts will be blocked.",
    reopenEffect: "New checkout will follow delivery coverage and any enforced ordering windows.",
    reopenUnavailable: "Enable the hub and an active delivery area before reopening checkout.",
    loading: "Loading checkout status…", saving: "Saving checkout change…", updated: "Checkout change confirmed.",
    refresh: "Refresh checkout status", retry: "Retry update", loadError: "Checkout status could not be loaded.",
    history: "Recent checkout changes", empty: "No checkout changes recorded.",
    pausedEvent: "Checkout paused", reopenedEvent: "Checkout reopened",
    errors: {
      forbidden: "This account cannot update checkout controls.",
      invalid_request: "Check the reason and try again.",
      request_conflict: "The request details differ from the saved change. Review the latest status.",
      stale_checkout_control: "Checkout settings changed. Review the latest status before confirming another change.",
      service_area_unavailable: "Enable the hub and an active delivery area before reopening checkout.",
      checkout_state_unchanged: "Checkout is already in the requested state.",
      wrong_environment: "Checkout controls are available in ZooGet staging.",
      unknown: "ZooGet couldn’t confirm the change. Retry the same update to check its result."
    }
  },
  ta: {
    title: "ஆர்டர் கட்டுப்பாடுகள்",
    open: "கைமுறை ஆர்டர் அனுமதி உள்ளது", paused: "ஆர்டர்கள் தற்காலிகமாக நிறுத்தப்பட்டுள்ளன", areaUnavailable: "விநியோகப் பகுதி கிடைக்கவில்லை",
    unknownState: "ஆர்டர் நிலைக்காகக் காத்திருக்கிறது", reviewPause: "புதிய ஆர்டர்களை நிறுத்து", reviewReopen: "ஆர்டர்களை மீண்டும் அனுமதி",
    confirmPause: "நிறுத்தத்தை உறுதிசெய்", confirmReopen: "மீண்டும் திறப்பதை உறுதிசெய்", cancel: "ரத்து செய்", reason: "காரணம்",
    reasonHint: "தணிக்கைப் பதிவிற்கு 3–160 எழுத்துகளை உள்ளிடவும்.",
    pauseEffect: "பணம் செலுத்தாத இருப்பு ஒதுக்கீடுகளை வாடிக்கையாளர்கள் விடுவிக்கலாம். இல்லையெனில் அவை முதலில் நிர்ணயிக்கப்பட்ட நேரத்தில் காலாவதியாகும். ஏற்கனவே தொடங்கிய Razorpay கட்டணங்களும் ஏற்றுக்கொண்ட ஆர்டர்களும் தொடரலாம். புதிய இருப்பு ஒதுக்கீடுகளும் கட்டணத் தொடக்கங்களும் தடுக்கப்படும்.",
    reopenEffect: "புதிய ஆர்டர்கள் விநியோகப் பகுதியையும் அமலில் உள்ள ஆர்டர் நேரங்களையும் பின்பற்றும்.",
    reopenUnavailable: "ஆர்டர்களை மீண்டும் அனுமதிப்பதற்கு முன் மையத்தையும் ஒரு விநியோகப் பகுதியையும் செயல்படுத்தவும்.",
    loading: "ஆர்டர் நிலை ஏற்றப்படுகிறது…", saving: "ஆர்டர் நிலை மாற்றம் சேமிக்கப்படுகிறது…", updated: "ஆர்டர் நிலை மாற்றம் உறுதிசெய்யப்பட்டது.",
    refresh: "ஆர்டர் நிலையைப் புதுப்பி", retry: "மாற்றத்தை மீண்டும் முயல்", loadError: "ஆர்டர் நிலையை ஏற்ற முடியவில்லை.",
    history: "சமீபத்திய ஆர்டர் நிலை மாற்றங்கள்", empty: "ஆர்டர் நிலை மாற்றங்கள் எதுவும் பதிவாகவில்லை.",
    pausedEvent: "ஆர்டர்கள் நிறுத்தப்பட்டன", reopenedEvent: "ஆர்டர்கள் மீண்டும் அனுமதிக்கப்பட்டன",
    errors: {
      forbidden: "இந்தக் கணக்கிற்கு ஆர்டர் நிலையை மாற்ற அனுமதியில்லை.",
      invalid_request: "காரணத்தைச் சரிபார்த்து மீண்டும் முயலவும்.",
      request_conflict: "கோரிக்கை விவரங்கள் சேமிக்கப்பட்ட மாற்றத்துடன் பொருந்தவில்லை. சமீபத்திய நிலையைப் பார்க்கவும்.",
      stale_checkout_control: "ஆர்டர் அமைப்புகள் மாறிவிட்டன. மற்றொரு மாற்றத்தை உறுதிப்படுத்தும் முன் சமீபத்திய நிலையைப் பார்க்கவும்.",
      service_area_unavailable: "ஆர்டர்களை மீண்டும் அனுமதிப்பதற்கு முன் மையத்தையும் ஒரு விநியோகப் பகுதியையும் செயல்படுத்தவும்.",
      checkout_state_unchanged: "ஆர்டர் நிலை ஏற்கனவே கோரியபடி உள்ளது.",
      wrong_environment: "ஆர்டர் கட்டுப்பாடுகள் ZooGet சோதனைச் சூழலில் கிடைக்கும்.",
      unknown: "மாற்றத்தை ZooGet உறுதிசெய்ய முடியவில்லை. முடிவை அறிய அதே மாற்றத்தை மீண்டும் முயலவும்."
    }
  }
};

export const pilotCheckoutControlCopy = {
  en: {
    ...checkoutControlCopy.en,
    title: "Pilot checkout controls",
    open: "Manual pilot checkout enabled",
    paused: "Pilot checkout is paused",
    eligibility: "Invited customers with a verified phone can start checkout inside the approved delivery area when an approved window has capacity.",
    reviewPause: "Pause new pilot checkout",
    reviewReopen: "Reopen pilot checkout",
    pauseEffect: "New holds and payment starts will stop. Customers can release unpaid holds. Payments already linked to a hold can settle, and accepted orders, support and refunds can continue.",
    reopenEffect: "This enables the manual checkout switch. Approved delivery area and checkout-window revisions, operating hours and order limits still apply.",
    reopenUnavailable: "Pilot intake requires an enabled hub and current approvals for the delivery area and checkout-window policy.",
    pausedEvent: "Pilot checkout paused",
    reopenedEvent: "Pilot checkout reopened",
    errors: {
      ...checkoutControlCopy.en.errors,
      service_area_unavailable: "Pilot intake requires an enabled hub and current approvals for the delivery area and checkout-window policy.",
      wrong_environment: "Pilot checkout controls require the approved pilot project."
    }
  },
  ta: {
    ...checkoutControlCopy.ta,
    title: "முன்னோட்ட ஆர்டர் கட்டுப்பாடுகள்",
    open: "முன்னோட்ட ஆர்டர்களுக்கான கைமுறை அனுமதி உள்ளது",
    paused: "முன்னோட்ட ஆர்டர்கள் தற்காலிகமாக நிறுத்தப்பட்டுள்ளன",
    eligibility: "கைபேசி எண்ணை உறுதிசெய்த அழைக்கப்பட்ட வாடிக்கையாளர்கள், அங்கீகரிக்கப்பட்ட விநியோகப் பகுதியில், அங்கீகரிக்கப்பட்ட ஆர்டர் நேரத்திற்குள் இடம் இருந்தால் ஆர்டரைத் தொடங்கலாம்.",
    reviewPause: "புதிய முன்னோட்ட ஆர்டர்களை நிறுத்து",
    reviewReopen: "முன்னோட்ட ஆர்டர்களை மீண்டும் அனுமதி",
    pauseEffect: "புதிய இருப்பு ஒதுக்கீடுகளும் கட்டணத் தொடக்கங்களும் நிறுத்தப்படும். பணம் செலுத்தாத ஒதுக்கீடுகளை வாடிக்கையாளர்கள் விடுவிக்கலாம். ஒதுக்கீட்டுடன் ஏற்கெனவே இணைக்கப்பட்ட கட்டணங்கள், ஏற்றுக்கொண்ட ஆர்டர்கள், உதவி மற்றும் பணத் திருப்பங்கள் தொடரலாம்.",
    reopenEffect: "இது கைமுறை ஆர்டர் அனுமதியைச் செயல்படுத்தும். அங்கீகரிக்கப்பட்ட விநியோகப் பகுதி மற்றும் ஆர்டர் நேரக் கொள்கையின் பதிப்புகள், செயல்பாட்டு நேரங்கள் மற்றும் ஆர்டர் வரம்புகள் தொடர்ந்து பொருந்தும்.",
    reopenUnavailable: "முன்னோட்ட ஆர்டர்களை ஏற்க மையம் செயல்பட வேண்டும். விநியோகப் பகுதிக்கும் ஆர்டர் நேரக் கொள்கைக்கும் தற்போதைய ஒப்புதல் தேவை.",
    pausedEvent: "முன்னோட்ட ஆர்டர்கள் நிறுத்தப்பட்டன",
    reopenedEvent: "முன்னோட்ட ஆர்டர்கள் மீண்டும் அனுமதிக்கப்பட்டன",
    errors: {
      ...checkoutControlCopy.ta.errors,
      service_area_unavailable: "முன்னோட்ட ஆர்டர்களை ஏற்க மையம் செயல்பட வேண்டும். விநியோகப் பகுதிக்கும் ஆர்டர் நேரக் கொள்கைக்கும் தற்போதைய ஒப்புதல் தேவை.",
      wrong_environment: "முன்னோட்ட ஆர்டர் கட்டுப்பாடுகளுக்கு அங்கீகரிக்கப்பட்ட முன்னோட்டத் திட்டம் தேவை."
    }
  }
};

type Storefront = ReturnType<typeof createStorefrontClient>;
type Snapshot = { state: "loading" | "failed" } | { state: "ready"; control: HubCheckoutControl };
type Notice = "updated" | CheckoutControlError["code"];

export function CheckoutControls({ storefront, accessToken, language, paidPilot = false }: {
  storefront: Storefront;
  accessToken: string;
  language: Language;
  paidPilot?: boolean;
}) {
  const pilotLabels = paidPilot ? pilotCheckoutControlCopy[language] : null;
  const labels = pilotLabels ?? checkoutControlCopy[language];
  const [snapshot, setSnapshot] = useState<Snapshot>({ state: "loading" });
  const [attempt, setAttempt] = useState(0);
  const [reviewing, setReviewing] = useState(false);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState<CheckoutControlRequest>();
  const [saving, setSaving] = useState(false);
  const [notice, setNotice] = useState<Notice>();
  const working = useRef(false);
  const reads = useRef(0);
  const dates = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  useEffect(() => {
    let active = true;
    const read = ++reads.current;
    void storefront.getHubCheckoutControl(accessToken).then(control => {
      if (active && read === reads.current && !working.current) setSnapshot({ state: "ready", control });
    }, () => {
      if (active && read === reads.current && !working.current) setSnapshot({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, attempt]);

  function loadLatest() {
    reads.current += 1;
    setSnapshot({ state: "loading" });
    setReviewing(false);
    setReason("");
    setAttempt(value => value + 1);
  }

  async function save(request: CheckoutControlRequest) {
    if (working.current) return;
    working.current = true;
    setSaving(true);
    setPending(request);
    setNotice(undefined);
    try {
      const control = await storefront.setHubCheckoutControl(request, accessToken);
      setSnapshot({ state: "ready", control });
      setPending(undefined);
      setReviewing(false);
      setReason("");
      setNotice("updated");
    } catch (failure) {
      const code = failure instanceof CheckoutControlError ? failure.code : "unknown";
      setNotice(code);
      if (code !== "unknown") {
        setPending(undefined);
        if (code !== "invalid_request") loadLatest();
      }
    } finally {
      reads.current += 1;
      working.current = false;
      setSaving(false);
    }
  }

  const control = snapshot.state === "ready" ? snapshot.control : undefined;
  const canChange = Boolean(control && (control.checkoutEnabled || control.canReopen));
  const trimmedReason = reason.trim();
  const reasonLength = [...trimmedReason].length;
  const reasonValid = reasonLength >= 3 && reasonLength <= 160;

  function confirm(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!control || !canChange || !reasonValid || pending || working.current) return;
    void save({ checkoutEnabled: !control.checkoutEnabled, expectedRevision: control.revision,
      requestId: crypto.randomUUID(), reason: trimmedReason });
  }

  return <section className="operation-queue" aria-label={labels.title} aria-busy={saving || snapshot.state === "loading"}>
    <button type="button" className="quiet" disabled={snapshot.state === "loading" || Boolean(pending)}
      onClick={() => { setNotice(undefined); loadLatest(); }}>{labels.refresh}</button>
    {snapshot.state === "loading" && <p role="status">{labels.loading}</p>}
    {snapshot.state === "failed" && <p className="error" role="alert">{labels.loadError}</p>}
    {notice === "updated" && <p role="status">{labels.updated}</p>}
    {notice && notice !== "updated" && <p className="error" role="alert">{labels.errors[notice]}</p>}
    {control && <div className="operation-list">
        <section className="operation-card">
          <div className="operation-card-heading">
            <h2>{pending ? labels.unknownState : control.checkoutEnabled ?
              (paidPilot || control.canReopen ? labels.open : labels.areaUnavailable) : labels.paused}</h2>
          </div>
          {pilotLabels ? <p>{control.canReopen ? pilotLabels.eligibility : labels.reopenUnavailable}</p>
            : !control.checkoutEnabled && !control.canReopen && <p>{labels.reopenUnavailable}</p>}
          {!reviewing && <div className="operation-actions">
            <button type="button" className="primary" disabled={!canChange || Boolean(pending)}
              onClick={() => { setNotice(undefined); setReviewing(true); }}>
              {control.checkoutEnabled ? labels.reviewPause : labels.reviewReopen}
            </button>
          </div>}
          {reviewing && <>
            <p>{control.checkoutEnabled ? labels.pauseEffect : labels.reopenEffect}</p>
            <form className="operation-form" onSubmit={confirm}>
              <div className="operation-field">
                <label htmlFor="checkout-control-reason">{labels.reason}</label>
                <input id="checkout-control-reason" name="reason" required value={reason}
                  aria-describedby="checkout-control-reason-hint"
                  onChange={event => setReason(event.target.value)} disabled={Boolean(pending)} />
                <small id="checkout-control-reason-hint">{labels.reasonHint}</small>
              </div>
              <div className="operation-actions">
                {pending ? <button type="button" className="primary" disabled={saving} onClick={() => void save(pending)}>
                  {saving ? labels.saving : labels.retry}
                </button> : <button type="submit" className="primary" disabled={!reasonValid || !canChange}>
                  {control.checkoutEnabled ? labels.confirmPause : labels.confirmReopen}
                </button>}
                <button type="button" className="quiet" disabled={Boolean(pending)}
                  onClick={() => { setReviewing(false); setNotice(undefined); setReason(""); }}>{labels.cancel}</button>
              </div>
            </form>
          </>}
        </section>
    </div>}
    {!paidPilot && <CheckoutWindows storefront={storefront} accessToken={accessToken} language={language} manualRevision={control?.revision} />}
    {control && <section className="operation-list" aria-labelledby="checkout-control-history">
        <h2 id="checkout-control-history">{labels.history}</h2>
        {control.history.length ? <ol className="operation-refund-history checkout-control-history">
          {control.history.map(event => <li key={event.eventId}>
            <div className="operation-card-heading">
              <strong>{event.checkoutEnabled ? labels.reopenedEvent : labels.pausedEvent}</strong>
              <time dateTime={event.changedAt}>{dates.format(new Date(event.changedAt))}</time>
            </div>
            <p>{event.reason}</p>
          </li>)}
        </ol> : <p>{labels.empty}</p>}
    </section>}
  </section>;
}
