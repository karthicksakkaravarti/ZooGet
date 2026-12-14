"use client";

import { useEffect, useState, type FormEvent } from "react";
import { formatIstServiceDate, type createStorefrontClient, type HubDeliveryDeadlines, type Language } from "@zooget/core";
import { copy } from "./copy";

const deadlineCopy = {
  en: {
    title: "Delivery deadlines",
    target: "Staging rehearsal for the pilot target of 90% delivered within 20 minutes of verified payment. No-charge orders use the sandbox receipt.",
    date: "Accepted date (IST)",
    refresh: "Refresh delivery deadlines",
    loading: "Loading delivery deadlines…",
    loadError: "Delivery deadlines could not be loaded. Refresh to try again.",
    observed: "Snapshot as of",
    acceptedOn: "Orders accepted on",
    rate: "On time / accepted",
    rateNote: "All accepted orders in each sample count toward the rate. Cancellations count as misses.",
    noSample: "No accepted orders",
    mode: { razorpay_test: "Razorpay Test Mode", sandbox: "No-charge sandbox" },
    counts: {
      late: "Delivered late", cancelled: "Cancelled", openOverdue: "Open and overdue",
      openWithinWindow: "Open within deadline", unverified: "Delivery time unverified"
    },
    missingClock: (count: string) => `${count} accepted orders lack a verified test payment or sandbox receipt and are outside these samples.`,
    overdue: "Currently overdue across all acceptance dates",
    overdueCount: "Open past deadline",
    oldest: "Oldest deadline",
    deadline: "Deadline (IST)",
    noneOverdue: "No open orders past their deadline.",
    showing: (shown: string, total: string) => `Showing ${shown} of ${total} overdue orders, oldest first.`
  },
  ta: {
    title: "விநியோகக் காலக்கெடு",
    target: "கட்டணம் உறுதியானதிலிருந்து 20 நிமிடங்களுக்குள் 90% விநியோகிக்கும் முன்னோட்ட இலக்குக்கான சோதனை. கட்டணமில்லா ஆர்டர்களுக்கு சோதனை ரசீட்டின் நேரம் பயன்படுத்தப்படுகிறது.",
    date: "ஆர்டர் ஏற்கப்பட்ட தேதி (IST)",
    refresh: "விநியோகக் காலக்கெடுவைப் புதுப்பி",
    loading: "விநியோகக் காலக்கெடு ஏற்றப்படுகிறது…",
    loadError: "விநியோகக் காலக்கெடுவை ஏற்ற முடியவில்லை. புதுப்பித்து மீண்டும் முயலுங்கள்.",
    observed: "நிலை பதிவான நேரம்",
    acceptedOn: "ஆர்டர்கள் ஏற்கப்பட்ட தேதி",
    rate: "உரிய நேரத்தில் விநியோகித்தவை / ஏற்கப்பட்டவை",
    rateNote: "ஒவ்வொரு மாதிரியிலும் ஏற்கப்பட்ட அனைத்து ஆர்டர்களும் விகிதத்தில் சேரும். ரத்து செய்யப்பட்டவை இலக்கை எட்டாத ஆர்டர்களாகக் கணக்கிடப்படும்.",
    noSample: "ஏற்கப்பட்ட ஆர்டர்கள் இல்லை",
    mode: { razorpay_test: "Razorpay சோதனை முறை", sandbox: "கட்டணமில்லா சோதனை" },
    counts: {
      late: "தாமதமாக விநியோகித்தவை", cancelled: "ரத்து செய்யப்பட்டவை", openOverdue: "காலக்கெடு கடந்த நிலுவை",
      openWithinWindow: "காலக்கெடுவுக்குள் நிலுவை", unverified: "விநியோக நேரம் உறுதியாகவில்லை"
    },
    missingClock: (count: string) => `${count} ஏற்கப்பட்ட ஆர்டர்களுக்கு உறுதிப்படுத்தப்பட்ட சோதனைக் கட்டணமோ கட்டணமில்லா சோதனை ரசீதோ இல்லாததால் இந்த மாதிரிகளில் சேர்க்கப்படவில்லை.`,
    overdue: "ஏற்கப்பட்ட தேதியைப் பொருட்படுத்தாத தற்போதைய தாமதங்கள்",
    overdueCount: "காலக்கெடு கடந்த நிலுவை ஆர்டர்கள்",
    oldest: "முதலில் கடந்த காலக்கெடு",
    deadline: "காலக்கெடு (IST)",
    noneOverdue: "காலக்கெடு கடந்த நிலுவை ஆர்டர்கள் இல்லை.",
    showing: (shown: string, total: string) => `${total} தாமதமான ஆர்டர்களில் பழைய ${shown} காட்டப்படுகின்றன.`
  }
};
const countKeys = ["late", "cancelled", "openOverdue", "openWithinWindow", "unverified"] as const;
type Report = { state: "loading" | "failed" } | { state: "ready"; data: HubDeliveryDeadlines };

export function DeliveryDeadlines({ storefront, accessToken, language }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
}) {
  const [selection, setSelection] = useState<{ day: string | null }>({ day: null });
  const [draftDay, setDraftDay] = useState<string | null>(null);
  const [report, setReport] = useState<Report>({ state: "loading" });
  const labels = deadlineCopy[language];
  const locale = language === "ta" ? "ta-IN" : "en-IN";
  const today = formatIstServiceDate(new Date());
  const time = new Intl.DateTimeFormat(locale, { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" });
  const day = new Intl.DateTimeFormat(locale, { timeZone: "Asia/Kolkata", dateStyle: "medium" });
  const number = new Intl.NumberFormat(locale);
  const percentage = new Intl.NumberFormat(locale, { style: "percent", maximumFractionDigits: 1 });

  useEffect(() => {
    let active = true;
    setReport({ state: "loading" });
    void storefront.getHubDeliveryDeadlines(selection.day, accessToken).then(data => {
      if (active) setReport({ state: "ready", data });
    }, () => {
      if (active) setReport({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, selection]);

  function refresh(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (report.state === "loading" || draftDay === "") return;
    setReport({ state: "loading" });
    setSelection({ day: draftDay });
  }

  function indiaTime(value: string) {
    return <time dateTime={value}>{time.format(new Date(value))} IST</time>;
  }

  const data = report.state === "ready" ? report.data : undefined;
  return <section className="operation-card operation-delivery-deadlines" aria-labelledby="operation-delivery-deadlines"
    aria-busy={report.state === "loading"}>
    <h3 id="operation-delivery-deadlines">{labels.title}</h3>
    <p className="operation-overview-observed">{labels.target}</p>
    <form className="operation-form" onSubmit={refresh}>
      <label>{labels.date}
        <input type="date" value={draftDay ?? data?.serviceDate ?? today} max={today} required
          onChange={event => setDraftDay(event.target.value)} />
      </label>
      <button className="quiet" type="submit" disabled={report.state === "loading"}>{labels.refresh}</button>
    </form>
    {report.state === "loading" && <p role="status">{labels.loading}</p>}
    {report.state === "failed" && <p className="error" role="alert">{labels.loadError}</p>}
    {data && <>
      <p className="operation-overview-observed">
        {labels.acceptedOn} <time dateTime={data.serviceDate}>{day.format(new Date(`${data.serviceDate}T00:00:00+05:30`))}</time>
        {" · "}{labels.observed} {indiaTime(data.observedAt)}
      </p>
      <div className="operation-deadline-samples">
        {data.samples.map(sample => <section className="operation-overview-queue operation-deadline-sample"
          key={sample.mode} aria-labelledby={`delivery-deadline-${sample.mode}`}>
          <h4 id={`delivery-deadline-${sample.mode}`}>{labels.mode[sample.mode]}</h4>
          <dl>
            <div className="operation-deadline-rate">
              <dt>{labels.rate}</dt>
              <dd className="operation-overview-count">{sample.accepted === 0 ? labels.noSample : <>
                {number.format(sample.onTime)} / {number.format(sample.accepted)}{" "}
                <span>({percentage.format(sample.onTime / sample.accepted)})</span>
              </>}</dd>
            </div>
            {countKeys.map(key => <div key={key}><dt>{labels.counts[key]}</dt><dd>{number.format(sample[key])}</dd></div>)}
          </dl>
        </section>)}
      </div>
      <p className="operation-overview-observed">{labels.rateNote}</p>
      {data.unmeasuredAccepted > 0 && <p className="operation-deadline-warning" role="status">
        {labels.missingClock(number.format(data.unmeasuredAccepted))}
      </p>}
      <section className="operation-deadline-backlog" aria-labelledby="operation-deadline-backlog">
        <h4 id="operation-deadline-backlog">{labels.overdue}</h4>
        {data.overdue.count === 0 ? <p>{labels.noneOverdue}</p> : <>
          <p>{labels.overdueCount} <strong>{number.format(data.overdue.count)}</strong>
            {data.overdue.oldestDeadlineAt && <> · {labels.oldest} {indiaTime(data.overdue.oldestDeadlineAt)}</>}
          </p>
          <ul>
            {data.overdue.orders.map((order, index) =>
              <li key={`${order.orderReference}-${index}`}>
                <strong>#{order.orderReference}</strong>
                <span>{labels.mode[order.mode]}</span>
                <span>{copy[language].orderStatus[order.status]}</span>
                <span>{labels.deadline} {indiaTime(order.deadlineAt)}</span>
              </li>
            )}
          </ul>
          {data.overdue.count > data.overdue.orders.length &&
            <p>{labels.showing(number.format(data.overdue.orders.length), number.format(data.overdue.count))}</p>}
        </>}
      </section>
    </>}
  </section>;
}
