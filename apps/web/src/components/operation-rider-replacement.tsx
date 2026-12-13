"use client";

import { useId, useState, type FormEvent } from "react";
import type { HubFulfillment, Language } from "@zooget/core";

export const riderReplacementCopy = {
  en: {
    start: "Replace delivery partner", replacement: "Replacement delivery partner", choose: "Select a replacement",
    reason: "Reason for replacement", hint: "Enter 3–160 characters.", confirm: "Confirm replacement", cancel: "Cancel",
    transfer: "Confirm that the replacement partner has the parcel before saving.",
    confirmed: "Delivery partner replaced. Ask the customer to reopen Delivery PIN in Orders."
  },
  ta: {
    start: "விநியோகப் பணியாளரை மாற்று", replacement: "மாற்று விநியோகப் பணியாளர்",
    choose: "மாற்றுப் பணியாளரைத் தேர்ந்தெடு", reason: "மாற்றத்திற்கான காரணம்", hint: "3–160 எழுத்துகளை உள்ளிடுங்கள்.",
    confirm: "மாற்றத்தை உறுதிப்படுத்து", cancel: "ரத்து செய்",
    transfer: "பதிவு செய்வதற்கு முன் பொதி மாற்று விநியோகப் பணியாளரிடம் ஒப்படைக்கப்பட்டதை உறுதிசெய்யுங்கள்.",
    confirmed: "விநியோகப் பணியாளர் மாற்றப்பட்டார். ஆர்டர்கள் பகுதியில் விநியோக PIN ஐ மீண்டும் திறக்க வாடிக்கையாளரிடம் சொல்லுங்கள்."
  }
};

export function RiderReplacement({ riders, language, blocked, onReplace }: {
  riders: HubFulfillment["riders"];
  language: Language;
  blocked: boolean;
  onReplace: (riderId: string, reason: string) => void;
}) {
  const labels = riderReplacementCopy[language];
  const [editing, setEditing] = useState(false);
  const [riderId, setRiderId] = useState("");
  const [reason, setReason] = useState("");
  const hintId = useId();
  const trimmed = reason.trim();
  const length = [...trimmed].length;
  const valid = riders.some(rider => rider.id === riderId) && length >= 3 && length <= 160;

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!blocked && valid) onReplace(riderId, trimmed);
  }

  return editing ? <form className="operation-form" onSubmit={submit}>
    <p>{labels.transfer}</p>
    <label>{labels.replacement}
      <select required value={riderId} onChange={event => setRiderId(event.target.value)} disabled={blocked}>
        <option value="">{labels.choose}</option>
        {riders.map(rider => <option value={rider.id} key={rider.id}>{rider.name}</option>)}
      </select>
    </label>
    <div className="operation-field">
      <label>{labels.reason}
        <input required aria-describedby={hintId} value={reason}
          onChange={event => setReason(event.target.value)} disabled={blocked} />
      </label>
      <small id={hintId}>{labels.hint}</small>
    </div>
    <div className="operation-actions">
      <button type="submit" className="primary" disabled={blocked || !valid}>{labels.confirm}</button>
      <button type="button" className="quiet" disabled={blocked} onClick={() => {
        setEditing(false);
        setRiderId("");
        setReason("");
      }}>{labels.cancel}</button>
    </div>
  </form> : <div className="operation-actions">
    <button type="button" className="quiet" onClick={() => setEditing(true)} disabled={blocked}>{labels.start}</button>
  </div>;
}
