"use client";

import { useEffect, useRef, useState } from "react";
import { type createStorefrontClient, type HubOrderSupport, type Language, type OrderSupportTicket } from "@zooget/core";
import { orderAftercareCopy } from "./order-aftercare";

const supportCopy = {
  en: { refresh: "Refresh", loading: "Loading support cases…", loadError: "Support cases could not be loaded.",
    empty: "No support cases to show.", resolve: "Mark resolved", saving: "Saving support resolution…",
    error: "ZooGet couldn’t confirm the resolution. Retry the same case.", previous: "Previous", next: "Next",
    showing: (from: number, to: number, total: number) => `Showing ${from}–${to} of ${total} cases` },
  ta: { refresh: "புதுப்பிக்கவும்", loading: "உதவிக் கோரிக்கைகள் ஏற்றப்படுகின்றன…", loadError: "உதவிக் கோரிக்கைகளை ஏற்ற முடியவில்லை.",
    empty: "காட்ட உதவிக் கோரிக்கைகள் இல்லை.", resolve: "தீர்வு செய்யப்பட்டது எனக் குறி", saving: "தீர்வு சேமிக்கப்படுகிறது…",
    error: "தீர்வை உறுதிப்படுத்த முடியவில்லை. அதே கோரிக்கையை மீண்டும் முயலுங்கள்.", previous: "முந்தையவை", next: "அடுத்தவை",
    showing: (from: number, to: number, total: number) => `${total} கோரிக்கைகளில் ${from} முதல் ${to} வரை காட்டப்படுகின்றன` }
};

type Queue = { state: "loading" | "failed" } | { state: "ready"; data: HubOrderSupport };
const pageSize = 25;

export function OrderSupportQueue({ storefront, accessToken, language }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
}) {
  const labels = supportCopy[language];
  const orders = orderAftercareCopy[language];
  const [page, setPage] = useState({ offset: 0 });
  const [queue, setQueue] = useState<Queue>({ state: "loading" });
  const [busy, setBusy] = useState<string>();
  const [error, setError] = useState<string>();
  const sending = useRef(false);
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  useEffect(() => {
    let active = true;
    void storefront.getHubOrderSupport(page.offset, accessToken).then(data => {
      if (active) setQueue({ state: "ready", data });
    }, () => {
      if (active) setQueue({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, page, accessToken]);

  function changePage(offset: number) {
    if (sending.current) return;
    setQueue({ state: "loading" });
    setError(undefined);
    setPage({ offset });
  }

  async function resolve(ticket: OrderSupportTicket) {
    if (sending.current || ticket.status !== "open") return;
    sending.current = true;
    setBusy(ticket.ticketId);
    setError(undefined);
    try {
      const result = await storefront.resolveOrderSupport(ticket.ticketId, accessToken);
      setQueue(previous => previous.state === "ready" ? { state: "ready", data: {
        ...previous.data, tickets: previous.data.tickets.map(row => row.ticketId === result.ticketId ? result : row)
      } } : previous);
    } catch {
      setError(ticket.ticketId);
    } finally {
      sending.current = false;
      setBusy(undefined);
    }
  }

  return <section className="operation-queue" aria-label={orders.support} aria-busy={queue.state === "loading" || Boolean(busy)}>
    <button type="button" className="quiet" onClick={() => changePage(0)} disabled={queue.state === "loading" || Boolean(busy)}>
      {labels.refresh}
    </button>
    {queue.state === "loading" && <p role="status">{labels.loading}</p>}
    {queue.state === "failed" && <p className="error" role="alert">{labels.loadError}</p>}
    {queue.state === "ready" && <>
      {queue.data.tickets.length ? <>
        <p>{labels.showing(page.offset + 1, page.offset + queue.data.tickets.length, queue.data.totalCount)}</p>
        <ul className="operation-list">{queue.data.tickets.map(ticket => <li key={ticket.ticketId} className="operation-card">
          <div className="operation-card-heading">
            <h2>{orders.case} <span className="order-id">#{ticket.ticketId.slice(0, 8).toUpperCase()}</span></h2>
            <time dateTime={ticket.createdAt}>{date.format(new Date(ticket.createdAt))}</time>
          </div>
          <p>{orders.order} <strong>#{ticket.orderId.slice(0, 8).toUpperCase()}</strong></p>
          <p>{orders.issue[ticket.category]} · <strong>{orders.status[ticket.status]}</strong></p>
          {busy === ticket.ticketId && <p role="status">{labels.saving}</p>}
          {error === ticket.ticketId && <p role="alert" className="error">{labels.error}</p>}
          {ticket.status === "open" && <div className="operation-actions">
            <button type="button" className="quiet" disabled={Boolean(busy)} onClick={() => void resolve(ticket)}>{labels.resolve}</button>
          </div>}
        </li>)}</ul>
      </> : <p>{labels.empty}</p>}
      {(page.offset > 0 || queue.data.totalCount > pageSize) && <div className="operation-actions">
        <button type="button" className="quiet" disabled={Boolean(busy) || page.offset === 0}
          onClick={() => changePage(Math.max(0, page.offset - pageSize))}>{labels.previous}</button>
        <button type="button" className="quiet" disabled={Boolean(busy) || page.offset + pageSize >= queue.data.totalCount}
          onClick={() => changePage(page.offset + pageSize)}>{labels.next}</button>
      </div>}
    </>}
  </section>;
}
