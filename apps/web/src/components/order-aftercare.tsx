"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import { formatPrice, OrderAftercareError, orderSupportCategories, pilotCheckoutQuoteCopy, pilotReceiptNoticeCopy, type Language, type OrderReceipt, type OrderSupportCategory,
  type OrderSupportRequest, type OrderSupportTicket } from "@zooget/core";
import { copy } from "./copy";

export const orderAftercareCopy = {
  en: {
    open: "View receipt and support", receipt: "Order receipt", support: "Order support", unavailable: "This receipt is unavailable.",
    back: "Back to orders", refresh: "Refresh receipt", sandbox: "No-charge sandbox", razorpay_test: "Razorpay Test Mode",
    cancelled: "Cancelled", originalTotal: "Original order total", realCharge: "Real charge", processed: "Processed test refunds",
    razorpay_live: "Paid via Razorpay", paidTotal: "Amount paid", paidProcessed: "Processed refunds",
    paidPending: "Pending refunds", paidFailed: "Failed refunds", paidAftercareDisabled: "Order support is unavailable.",
    pending: "Pending test refunds", failed: "Failed test refunds", case: "Support case", order: "Order", reason: "Issue",
    choose: "Choose an issue", submit: "Open support case", retry: "Retry this request", created: "Support case opened.",
    issue: { missing_or_damaged: "Items missing or damaged", delivery: "Delivery issue", payment: "Payment or refund", other: "Other order issue" },
    status: { open: "Open", resolved: "Resolved" },
    errors: {
      forbidden: "Support is unavailable for this order.", invalid_request: "Choose an issue and try again.",
      request_conflict: "Refresh this receipt and review your support cases.",
      ticket_already_open: "A case is already open for this issue. Refresh to view it.",
      aftercare_disabled: "Test order support is unavailable.",
      unknown: "ZooGet couldn’t confirm the support request. Retry the same request."
    }
  },
  ta: {
    open: "ரசீதையும் உதவியையும் பார்", receipt: "ஆர்டர் ரசீது", support: "ஆர்டர் உதவி", unavailable: "இந்த ரசீது கிடைக்கவில்லை.",
    back: "ஆர்டர்களுக்குத் திரும்பு", refresh: "ரசீதைப் புதுப்பி", sandbox: "கட்டணமில்லா சோதனை", razorpay_test: "Razorpay சோதனை",
    cancelled: "ரத்து செய்யப்பட்டது", originalTotal: "ஆர்டரின் அசல் மொத்தம்", realCharge: "உண்மைக் கட்டணம்",
    razorpay_live: "Razorpay மூலம் செலுத்தப்பட்டது", paidTotal: "செலுத்திய தொகை", paidProcessed: "திருப்பிய தொகை",
    paidPending: "நிலுவையிலுள்ள திருப்புத் தொகை", paidFailed: "தோல்வியுற்ற திருப்புத் தொகை",
    paidAftercareDisabled: "ஆர்டருக்கான உதவி கிடைக்கவில்லை.",
    processed: "முடிந்த சோதனைத் திருப்புத் தொகைகள்", pending: "நிலுவையிலுள்ள சோதனைத் திருப்புத் தொகைகள்",
    failed: "தோல்வியுற்ற சோதனைத் திருப்புத் தொகைகள்", case: "உதவிக் கோரிக்கை", order: "ஆர்டர்", reason: "சிக்கல்",
    choose: "சிக்கலைத் தேர்ந்தெடுக்கவும்", submit: "உதவிக் கோரிக்கையைத் தொடங்கு", retry: "இதே கோரிக்கையை மீண்டும் முயல்",
    created: "உதவிக் கோரிக்கை தொடங்கப்பட்டது.",
    issue: { missing_or_damaged: "பொருட்கள் குறைவு அல்லது சேதம்", delivery: "விநியோகச் சிக்கல்", payment: "கட்டணம் அல்லது திருப்புத் தொகை", other: "பிற ஆர்டர் சிக்கல்" },
    status: { open: "திறந்துள்ளது", resolved: "தீர்வு செய்யப்பட்டது" },
    errors: {
      forbidden: "இந்த ஆர்டருக்கு உதவி கிடைக்கவில்லை.", invalid_request: "சிக்கலைத் தேர்ந்தெடுத்து மீண்டும் முயலுங்கள்.",
      request_conflict: "ரசீதைப் புதுப்பித்து உதவிக் கோரிக்கைகளைப் பாருங்கள்.",
      ticket_already_open: "இந்தச் சிக்கலுக்கு ஏற்கனவே கோரிக்கை உள்ளது. புதுப்பித்துப் பாருங்கள்.",
      aftercare_disabled: "சோதனை ஆர்டருக்கான உதவி கிடைக்கவில்லை.",
      unknown: "உதவிக் கோரிக்கையை உறுதிப்படுத்த முடியவில்லை. அதே கோரிக்கையை மீண்டும் முயலுங்கள்."
    }
  }
};

export type OrderAftercareActions = {
  getReceipt: (orderId: string) => Promise<OrderReceipt | null>;
  openSupport: (request: OrderSupportRequest) => Promise<OrderSupportTicket>;
};

type Detail = { state: "loading" | "unavailable" } | { state: "ready"; receipt: OrderReceipt };

export function OrderAftercare({ orderId, actions, language }: {
  orderId: string; actions: OrderAftercareActions; language: Language;
}) {
  const labels = orderAftercareCopy[language];
  const locale = copy[language];
  const [detail, setDetail] = useState<Detail>({ state: "loading" });
  const [refresh, setRefresh] = useState(0);
  const [category, setCategory] = useState<OrderSupportCategory | "">("");
  const [saving, setSaving] = useState(false);
  const [notice, setNotice] = useState<"created" | OrderAftercareError["code"]>();
  const pending = useRef<OrderSupportRequest | undefined>(undefined);
  const working = useRef(false);
  const { getReceipt, openSupport } = actions;

  useEffect(() => {
    let active = true;
    void getReceipt(orderId).then(receipt => {
      if (active) setDetail(receipt ? { state: "ready", receipt } : { state: "unavailable" });
    }, () => {
      if (active) setDetail({ state: "unavailable" });
    });
    return () => { active = false; };
  }, [getReceipt, orderId, refresh]);

  function reload() {
    setDetail({ state: "loading" });
    setNotice(undefined);
    setCategory("");
    setRefresh(value => value + 1);
  }

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (working.current || !category) return;
    working.current = true;
    const request = pending.current ?? { orderId, category, requestId: crypto.randomUUID() };
    pending.current = request;
    setNotice(undefined);
    setSaving(true);
    try {
      const ticket = await openSupport(request);
      setDetail(previous => previous.state === "ready" ? {
        state: "ready",
        receipt: { ...previous.receipt, tickets: [ticket, ...previous.receipt.tickets.filter(row => row.ticketId !== ticket.ticketId)] }
      } : previous);
      pending.current = undefined;
      setCategory("");
      setNotice("created");
    } catch (failure) {
      const code = failure instanceof OrderAftercareError ? failure.code : "unknown";
      if (code !== "unknown") pending.current = undefined;
      setNotice(code);
    } finally {
      working.current = false;
      setSaving(false);
    }
  }

  if (detail.state !== "ready") {
    if (detail.state === "loading") return <p role="status">{locale.working}</p>;
    return <div>
      <p role="alert">{labels.unavailable}</p>
      <button className="quiet" onClick={reload}>{labels.refresh}</button>
    </div>;
  }

  const { receipt } = detail;
  const breakdown = pilotCheckoutQuoteCopy[language];
  const paid = receipt.kind === "razorpay_live";
  const available = orderSupportCategories.filter(issue =>
    !receipt.tickets.some(ticket => ticket.status === "open" && ticket.category === issue));
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });
  const price = (amount: number) => formatPrice(amount, language);

  return <div className="operation-queue" aria-busy={saving}>
    <section aria-label={labels.receipt} className="operation-card">
      <div className="operation-card-heading">
        <h3>{labels.receipt} <span className="order-id">#{orderId.slice(0, 8).toUpperCase()}</span></h3>
        <time dateTime={receipt.createdAt}>{date.format(new Date(receipt.createdAt))}</time>
      </div>
      <p>{labels[receipt.kind]} · {receipt.status === "cancelled" ? labels.cancelled : locale.orderStatus[receipt.status]}</p>
      {paid && receipt.fulfillmentNotice && <p role="status">
        {pilotReceiptNoticeCopy[language][receipt.fulfillmentNotice]}
      </p>}
      <ul className="operation-lines">{receipt.items.map(item => <li key={item.productId}>
        <span>{language === "ta" ? item.nameTa : item.nameEn} × {item.quantity}</span>
        <strong>{price(item.unitPricePaise * item.quantity)}</strong>
      </li>)}</ul>
      <dl className="operation-drop-off">
        {paid ? <>
          <div><dt>{breakdown.merchandise}</dt><dd>{price(receipt.subtotalPaise)}</dd></div>
          <div><dt>{breakdown.deliveryFee}</dt><dd>{price(receipt.deliveryFeePaise)}</dd></div>
          {receipt.includedTaxPaise > 0 && <div><dt>{breakdown.includedTax}</dt><dd>{price(receipt.includedTaxPaise)}</dd></div>}
          <div><dt>{breakdown.additionalTax}</dt><dd>{price(receipt.additionalTaxPaise)}</dd></div>
          <div><dt>{labels.paidTotal}</dt><dd><strong>{price(receipt.paidTotalPaise)}</strong></dd></div>
        </> : <>
          <div><dt>{labels.originalTotal}</dt><dd>{price(receipt.subtotalPaise)}</dd></div>
          <div><dt>{labels.realCharge}</dt><dd>{price(0)}</dd></div>
        </>}
        {receipt.processedRefundPaise > 0 && <div><dt>{paid ? labels.paidProcessed : labels.processed}</dt><dd>{price(receipt.processedRefundPaise)}</dd></div>}
        {receipt.pendingRefundPaise > 0 && <div><dt>{paid ? labels.paidPending : labels.pending}</dt><dd>{price(receipt.pendingRefundPaise)}</dd></div>}
        {paid && (receipt.reviewRefundPaise ?? 0) > 0 && <div>
          <dt>{pilotReceiptNoticeCopy[language].refundReview}</dt><dd>{price(receipt.reviewRefundPaise ?? 0)}</dd>
        </div>}
        {receipt.failedRefundPaise > 0 && <div><dt>{paid ? labels.paidFailed : labels.failed}</dt><dd>{price(receipt.failedRefundPaise)}</dd></div>}
      </dl>
    </section>
    <section aria-label={labels.support} className="operation-card">
      <h3>{labels.support}</h3>
      {receipt.tickets.length > 0 && <ul className="operation-lines">{receipt.tickets.map(ticket => <li key={ticket.ticketId}>
        <span>{labels.case} <strong>#{ticket.ticketId.slice(0, 8).toUpperCase()}</strong></span>
        <span>{labels.issue[ticket.category]} · {labels.status[ticket.status]}</span>
      </li>)}</ul>}
      {notice === "created" && <p role="status">{labels.created}</p>}
      {notice && notice !== "created" && <p className="error" role="alert">
        {notice === "aftercare_disabled" && paid ? labels.paidAftercareDisabled : labels.errors[notice]}
      </p>}
      {(available.length > 0 || pending.current) && <form className="operation-form" onSubmit={submit}>
        <label>{labels.reason}
          <select name="issue" value={category} disabled={saving || Boolean(pending.current)} required onChange={event => {
            const selected = available.find(item => item === event.target.value);
            setCategory(selected ?? "");
          }}>
            <option value="">{labels.choose}</option>
            {available.map(issue => <option value={issue} key={issue}>{labels.issue[issue]}</option>)}
          </select>
        </label>
        <button className="primary" type="submit" disabled={saving || !category}>
          {saving ? locale.working : pending.current ? labels.retry : labels.submit}
        </button>
      </form>}
    </section>
    <button className="quiet" onClick={reload} disabled={saving || Boolean(pending.current)}>{labels.refresh}</button>
  </div>;
}
