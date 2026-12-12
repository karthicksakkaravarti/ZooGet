"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import {
  formatPrice, ItemRefundError, type createStorefrontClient, type ItemRefundErrorCode,
  type ItemRefundOrder, type ItemRefundReason, type ItemRefundRequest, type Language
} from "@zooget/core";

export const itemRefundCopy = {
  en: {
    title: "Item refunds", refresh: "Refresh", loading: "Loading delivered test orders…",
    empty: "No delivered Razorpay test orders yet.", error: "Item refund orders could not be loaded.",
    find: "Find an order", noMatch: "No matching orders in this list.", total: "Order total",
    item: "Item", quantity: "Quantity", reason: "Reason", amount: "Test refund amount",
    review: "Review test refund", submit: "Submit test refund", back: "Back",
    checking: "Checking refund…", check: "Check refund status", retry: "Retry same refund",
    noUnits: "There are no items available for a partial refund.",
    uncertain: "The refund response was interrupted. Retry the same request to check its result.",
    refused: "This refund request is no longer available. Refresh the order and check its remaining items.",
    disabled: "Staging item refunds are unavailable.",
    reasons: { missing: "Missing item", damaged: "Damaged item" },
    statuses: { pending: "Test refund pending", processed: "Test refund processed", failed: "Test refund failed" }
  },
  ta: {
    title: "பொருள் திருப்புத் தொகை", refresh: "புதுப்பிக்கவும்", loading: "வழங்கப்பட்ட சோதனை ஆர்டர்கள் ஏற்றப்படுகின்றன…",
    empty: "Razorpay சோதனை ஆர்டர்கள் இன்னும் வழங்கப்படவில்லை.", error: "திருப்புத் தொகைக்கான ஆர்டர்களை ஏற்ற முடியவில்லை.",
    find: "ஆர்டரைத் தேடு", noMatch: "இந்தப் பட்டியலில் பொருந்தும் ஆர்டர்கள் இல்லை.", total: "ஆர்டர் மொத்தம்",
    item: "பொருள்", quantity: "எண்ணிக்கை", reason: "காரணம்", amount: "சோதனைத் திருப்புத் தொகை",
    review: "சோதனைத் திருப்புத் தொகையைச் சரிபார்", submit: "சோதனைத் திருப்புத் தொகையை அனுப்பு", back: "பின்செல்",
    checking: "திருப்புத் தொகை சரிபார்க்கப்படுகிறது…", check: "திருப்புத் தொகையின் நிலையைப் பார்",
    retry: "அதே திருப்புத் தொகையை மீண்டும் முயற்சி செய்",
    noUnits: "பகுதி திருப்புத் தொகைக்குத் தகுதியான பொருட்கள் இல்லை.",
    uncertain: "பதில் கிடைக்கவில்லை. அதே கோரிக்கையை மீண்டும் முயன்று அதன் நிலையைச் சரிபார்க்கவும்.",
    refused: "இந்தக் கோரிக்கையைச் செயல்படுத்த முடியாது. ஆர்டரைப் புதுப்பித்து மீதமுள்ள பொருட்களைப் பாருங்கள்.",
    disabled: "சோதனைப் பொருள் திருப்புத் தொகை தற்போது கிடைக்கவில்லை.",
    reasons: { missing: "கிடைக்காத பொருள்", damaged: "சேதமடைந்த பொருள்" },
    statuses: { pending: "சோதனைத் திருப்புத் தொகை நிலுவையில் உள்ளது", processed: "சோதனைத் திருப்புத் தொகை வழங்கப்பட்டது",
      failed: "சோதனைத் திருப்புத் தொகை தோல்வியுற்றது" }
  }
};

type Storefront = ReturnType<typeof createStorefrontClient>;
type Ledger = { state: "loading" | "failed" } | { state: "ready"; orders: ItemRefundOrder[] };
type Draft = Pick<ItemRefundRequest, "productId" | "quantity" | "reason">;

function savedRequest(key: string, orderId: string): ItemRefundRequest | null {
  try {
    const item = JSON.parse(sessionStorage.getItem(key) ?? "null") as Partial<ItemRefundRequest> | null;
    if (item?.orderId !== orderId || typeof item.requestId !== "string" || typeof item.productId !== "string" ||
        typeof item.quantity !== "number" || !Number.isInteger(item.quantity) || item.quantity < 1 || item.quantity > 99 ||
        (item.reason !== "missing" && item.reason !== "damaged")) return null;
    return { orderId, requestId: item.requestId, productId: item.productId, quantity: item.quantity, reason: item.reason };
  } catch {
    return null;
  }
}

export function ItemRefundWorkspace({ storefront, accessToken, actorId, language }: {
  storefront: Storefront; accessToken: string; actorId: string; language: Language;
}) {
  const copy = itemRefundCopy[language];
  const [ledger, setLedger] = useState<Ledger>({ state: "loading" });
  const [revision, setRevision] = useState(0);
  const [filter, setFilter] = useState("");
  const [working, setWorking] = useState(0);

  function refresh() {
    setLedger({ state: "loading" });
    setRevision(value => value + 1);
  }

  useEffect(() => {
    let active = true;
    void storefront.getHubItemRefundOrders(accessToken).then(orders => {
      if (active) setLedger({ state: "ready", orders });
    }, () => {
      if (active) setLedger({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, revision]);

  const query = filter.replace(/^\s*#/, "").trim().toLowerCase();
  const matches = ledger.state === "ready" ? ledger.orders.filter(o => o.orderId.startsWith(query)) : [];
  return <section className="operation-queue" aria-label={copy.title} aria-busy={ledger.state === "loading"}>
    <div className="operation-actions">
      <button type="button" className="quiet" disabled={ledger.state === "loading" || working > 0} onClick={refresh}>
        {copy.refresh}
      </button>
      {ledger.state === "ready" && ledger.orders.length > 0 && <label className="operation-field">{copy.find}
        <input type="search" value={filter} onChange={event => setFilter(event.target.value)} placeholder="#ABC12345" />
      </label>}
    </div>
    {ledger.state === "loading" && <p role="status">{copy.loading}</p>}
    {ledger.state === "failed" && <p className="error" role="alert">{copy.error}</p>}
    {ledger.state === "ready" && (matches.length === 0 ?
      <p>{ledger.orders.length === 0 ? copy.empty : copy.noMatch}</p> :
      <ul className="operation-list">{matches.map(order => <ItemRefundCard key={order.orderId} order={order}
        storefront={storefront} accessToken={accessToken} actorId={actorId} language={language} refresh={refresh}
        workspaceBusy={working > 0}
        onWorking={change => setWorking(value => value + change)} />)}</ul>)}
  </section>;
}

function ItemRefundCard({ order, storefront, accessToken, actorId, language, refresh, workspaceBusy, onWorking }: {
  order: ItemRefundOrder; storefront: Storefront; accessToken: string; actorId: string; language: Language;
  refresh: () => void; workspaceBusy: boolean; onWorking: (change: 1 | -1) => void;
}) {
  const copy = itemRefundCopy[language];
  const storageKey = `zooget-item-refund.${actorId}.${order.orderId}`;
  const [recovery, setRecovery] = useState(() => savedRequest(storageKey, order.orderId));
  const [productId, setProduct] = useState("");
  const [reason, setReason] = useState<ItemRefundReason>("missing");
  const [quantity, setQuantity] = useState(1);
  const [review, setReview] = useState<Draft>();
  const [error, setError] = useState<ItemRefundErrorCode>();
  const [isWorking, setIsWorking] = useState(false);
  const sending = useRef(false);
  const present = useRef(true);
  useEffect(() => {
    present.current = true;
    return () => { present.current = false; };
  }, []);

  const activeRefunds = order.refunds.filter(refund => refund.status !== "failed");
  const pending = activeRefunds.find(refund => refund.status === "pending");
  const committedPaise = activeRefunds.reduce((sum, refund) => sum + refund.amountPaise, 0);
  const products = order.items.map(item => {
    const used = activeRefunds.filter(refund => refund.productId === item.productId).reduce((sum, r) => sum + r.quantity, 0);
    return {
      ...item,
      name: language === "ta" ? item.nameTa : item.nameEn,
      min: Math.ceil(100 / item.unitPricePaise),
      max: Math.min(item.quantity - used, Math.floor(
        Math.min(order.subtotalPaise - committedPaise, order.subtotalPaise - 1) / item.unitPricePaise
      ))
    };
  });
  const available = products.filter(item => item.max >= item.min);
  const item = available.find(candidate => candidate.productId === productId) ?? available[0];
  const selectedQuantity = item ? Math.min(item.max, Math.max(item.min, quantity)) : 0;
  const recorded = recovery && order.refunds.find(row => row.requestId === recovery.requestId);
  const unresolved = recorded ? null : recovery;
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });
  const reference = "#" + order.orderId.slice(0, 8).toUpperCase();
  const savedProduct = review && products.find(candidate => candidate.productId === review.productId);

  function remember(request: ItemRefundRequest | null) {
    try {
      if (request) sessionStorage.setItem(storageKey, JSON.stringify(request));
      else sessionStorage.removeItem(storageKey);
    } catch {
      // The persisted order ledger remains the source of truth when browser storage is unavailable.
    }
    if (present.current) setRecovery(request);
  }

  async function send(request: ItemRefundRequest | { statusRequestId: string }) {
    if (sending.current || workspaceBusy) return;
    sending.current = true;
    setIsWorking(true);
    setError(undefined);
    onWorking(1);
    const checking = "statusRequestId" in request;
    if (!checking) remember(request);
    try {
      if (checking) await storefront.checkItemRefund(order.orderId, request.statusRequestId, accessToken);
      else await storefront.refundOrderItem(request, accessToken);
      if (!checking || recovery?.requestId === request.statusRequestId) remember(null);
      if (present.current) refresh();
    } catch (failure) {
      const code = failure instanceof ItemRefundError ? failure.code : "unknown";
      if (!checking && code !== "unknown" && code !== "unauthorized" && code !== "item_refund_disabled") remember(null);
      if (present.current) {
        setReview(undefined);
        setError(code);
      }
    } finally {
      sending.current = false;
      if (present.current) setIsWorking(false);
      onWorking(-1);
    }
  }

  function selectForReview(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (item) setReview({ productId: item.productId, quantity: selectedQuantity, reason });
  }

  return <li className="operation-card">
    <div className="operation-card-heading">
      <h2><span className="order-id">{reference}</span></h2>
      <time dateTime={order.createdAt}>{date.format(new Date(order.createdAt))}</time>
    </div>
    <div className="order-total"><span>{copy.total}</span><strong>{formatPrice(order.subtotalPaise, language)}</strong></div>
    {order.refunds.length > 0 && <ul className="operation-refund-history">
      {order.refunds.map(refund => <li key={refund.refundId}>
        <strong>{copy.statuses[refund.status]}</strong>
        <span>{products.find(p => p.productId === refund.productId)?.name} × {refund.quantity} · {copy.reasons[refund.reason]}</span>
        <span>{formatPrice(refund.amountPaise, language)}</span>
      </li>)}
    </ul>}
    {isWorking && <p role="status">{copy.checking}</p>}
    {error && <p className="error" role="alert">
      {error === "unknown" || error === "unauthorized" ? copy.uncertain :
        error === "item_refund_disabled" ? copy.disabled : copy.refused}
    </p>}
    {pending ? <div className="operation-actions">
      <button type="button" className="quiet" disabled={workspaceBusy}
        onClick={() => void send({ statusRequestId: pending.requestId })}>{copy.check}</button>
    </div> : unresolved ? <div className="operation-actions">
      {!error && <p role="status">{copy.uncertain}</p>}
      <button type="button" className="quiet" disabled={workspaceBusy}
        onClick={() => void send(unresolved)}>{copy.retry}</button>
    </div> : review && savedProduct ? <div className="operation-refund-review">
      <p>{savedProduct.name} × {review.quantity} · {copy.reasons[review.reason]}</p>
      <div className="order-total">
        <span>{copy.amount}</span><strong>{formatPrice(review.quantity * savedProduct.unitPricePaise, language)}</strong>
      </div>
      <div className="operation-actions">
        <button type="button" className="primary" disabled={workspaceBusy}
          onClick={() => void send({ orderId: order.orderId, requestId: crypto.randomUUID(), ...review })}>{copy.submit}</button>
        <button type="button" className="quiet" disabled={isWorking} onClick={() => setReview(undefined)}>{copy.back}</button>
      </div>
    </div> : item ? <form className="operation-form" onSubmit={selectForReview}>
      <label>{copy.item}
        <select value={item.productId} onChange={event => { setProduct(event.target.value); setQuantity(1); }}>
          {available.map(product => <option key={product.productId} value={product.productId}>{product.name}</option>)}
        </select>
      </label>
      <label>{copy.quantity}
        <select value={selectedQuantity} onChange={event => setQuantity(Number(event.target.value))}>
          {Array.from({ length: item.max - item.min + 1 }, (_, index) => index + item.min).map(units =>
            <option key={units} value={units}>{units}</option>)}
        </select>
      </label>
      <label>{copy.reason}
        <select value={reason} onChange={event => setReason(event.target.value === "damaged" ? "damaged" : "missing")}>
          <option value="missing">{copy.reasons.missing}</option>
          <option value="damaged">{copy.reasons.damaged}</option>
        </select>
      </label>
      <button className="primary" type="submit" disabled={workspaceBusy}>{copy.review}</button>
    </form> : <p>{copy.noUnits}</p>}
  </li>;
}
