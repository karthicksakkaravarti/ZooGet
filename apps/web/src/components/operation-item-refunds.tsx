"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import {
  formatPrice, ItemRefundError, type createStorefrontClient, type ItemRefundErrorCode,
  type ItemRefundOrder, type Language, type PilotItemRefundOrder, type PilotItemRefundReason, type PilotItemRefundRequest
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
    reasons: { missing: "Missing item", damaged: "Damaged item", recalled: "Recalled item" },
    statuses: { pending: "Test refund pending", processed: "Test refund processed", failed: "Test refund failed",
      needs_review: "Refund needs review" }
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
    reasons: { missing: "கிடைக்காத பொருள்", damaged: "சேதமடைந்த பொருள்", recalled: "திரும்பப் பெறப்பட்ட பொருள்" },
    statuses: { pending: "சோதனைத் திருப்புத் தொகை நிலுவையில் உள்ளது", processed: "சோதனைத் திருப்புத் தொகை வழங்கப்பட்டது",
      failed: "சோதனைத் திருப்புத் தொகை தோல்வியுற்றது", needs_review: "திருப்புத் தொகையை ஆய்வு செய்ய வேண்டும்" }
  }
};

export const paidItemRefundCopy = {
  en: {
    ...itemRefundCopy.en,
    title: "Paid item refunds", loading: "Loading eligible delivered orders…",
    empty: "No delivered paid orders are eligible for an item refund.", total: "Amount paid",
    amount: "Paid refund amount", review: "Review paid refund", submit: "Submit paid refund", retry: "Retry same paid refund",
    confirmation: "This sends the displayed amount back through the original Razorpay payment.",
    uncertain: "Check the refund status. You can retry the same request if it is still pending.",
    noAttempt: "No refund was recorded for this request. You can retry the same request.",
    disabled: "Paid item refunds are unavailable for this deployment.",
    statuses: { pending: "Paid refund pending", processed: "Paid refund processed",
      failed: "Paid refund failed", needs_review: "Paid refund needs review" }
  },
  ta: {
    ...itemRefundCopy.ta,
    title: "கட்டணம் செலுத்திய பொருட்களுக்கான திருப்புத் தொகை", loading: "தகுதியான வழங்கப்பட்ட ஆர்டர்கள் ஏற்றப்படுகின்றன…",
    empty: "பொருள் திருப்புத் தொகைக்குத் தகுதியான, கட்டணம் செலுத்தி வழங்கப்பட்ட ஆர்டர்கள் இல்லை.", total: "செலுத்திய தொகை",
    amount: "திருப்பி அனுப்பும் தொகை", review: "கட்டணத் திருப்புத் தொகையைச் சரிபார்",
    submit: "கட்டணத் திருப்புத் தொகையை அனுப்பு", retry: "அதே கட்டணத் திருப்புத் தொகையை மீண்டும் முயல்",
    confirmation: "காட்டப்பட்ட தொகை அசல் Razorpay கட்டணம் வழியாகத் திருப்பி அனுப்பப்படும்.",
    uncertain: "திருப்புத் தொகையின் நிலையைப் பாருங்கள். நிலுவையில் இருந்தால் அதே கோரிக்கையை மீண்டும் முயலலாம்.",
    noAttempt: "இந்தக் கோரிக்கைக்குத் திருப்புத் தொகை பதிவாகவில்லை. அதே கோரிக்கையை மீண்டும் முயலலாம்.",
    disabled: "இந்தச் சூழலில் கட்டணம் செலுத்திய பொருட்களுக்கான திருப்புத் தொகை கிடைக்கவில்லை.",
    statuses: { pending: "கட்டணத் திருப்புத் தொகை நிலுவையில் உள்ளது", processed: "கட்டணத் திருப்புத் தொகை வழங்கப்பட்டது",
      failed: "கட்டணத் திருப்புத் தொகையை வழங்க முடியவில்லை", needs_review: "கட்டணத் திருப்புத் தொகையை ஆய்வு செய்ய வேண்டும்" }
  }
};

type Storefront = ReturnType<typeof createStorefrontClient>;
type RefundOrder = ItemRefundOrder | PilotItemRefundOrder;
type Ledger = { state: "loading" | "failed" | "disabled" } | { state: "ready"; orders: RefundOrder[] };
type Draft = Pick<PilotItemRefundRequest, "productId" | "quantity" | "reason">;

function savedRequest(key: string, orderId: string, paid: boolean): PilotItemRefundRequest | null {
  try {
    const item = JSON.parse(sessionStorage.getItem(key) ?? "null") as Partial<PilotItemRefundRequest> | null;
    if (item?.orderId !== orderId || typeof item.requestId !== "string" || typeof item.productId !== "string" ||
        typeof item.quantity !== "number" || !Number.isInteger(item.quantity) || item.quantity < 1 || item.quantity > 99 ||
        (item.reason !== "missing" && item.reason !== "damaged" && (!paid || item.reason !== "recalled"))) return null;
    return { orderId, requestId: item.requestId, productId: item.productId, quantity: item.quantity, reason: item.reason };
  } catch {
    return null;
  }
}

export function ItemRefundWorkspace({ storefront, accessToken, actorId, language, paid = false }: {
  storefront: Storefront; accessToken: string; actorId: string; language: Language; paid?: boolean;
}) {
  const copy = (paid ? paidItemRefundCopy : itemRefundCopy)[language];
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
    const request = paid ? storefront.getHubPilotItemRefundOrders(accessToken) : storefront.getHubItemRefundOrders(accessToken);
    void request.then(orders => {
      if (active) setLedger({ state: "ready", orders });
    }, failure => {
      if (active) setLedger({ state: paid && failure instanceof ItemRefundError && failure.code === "item_refund_disabled"
        ? "disabled" : "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, paid, revision]);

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
    {ledger.state === "disabled" && <p className="error" role="alert">{copy.disabled}</p>}
    {ledger.state === "ready" && (matches.length === 0 ?
      <p>{ledger.orders.length === 0 ? copy.empty : copy.noMatch}</p> :
      <ul className="operation-list">{matches.map(order => <ItemRefundCard key={order.orderId} order={order}
        storefront={storefront} accessToken={accessToken} actorId={actorId} language={language} refresh={refresh}
        workspaceBusy={working > 0}
        onWorking={change => setWorking(value => value + change)} />)}</ul>)}
  </section>;
}

function ItemRefundCard({ order, storefront, accessToken, actorId, language, refresh, workspaceBusy, onWorking }: {
  order: RefundOrder; storefront: Storefront; accessToken: string; actorId: string; language: Language;
  refresh: () => void; workspaceBusy: boolean; onWorking: (change: 1 | -1) => void;
}) {
  const paid = "paidTotalPaise" in order;
  const copy = (paid ? paidItemRefundCopy : itemRefundCopy)[language];
  const totalPaise = paid ? order.paidTotalPaise : order.subtotalPaise;
  const storageKey = `zooget-${paid ? "paid-" : ""}item-refund.${actorId}.${order.orderId}`;
  const [recovery, setRecovery] = useState(() => savedRequest(storageKey, order.orderId, paid));
  const [productId, setProduct] = useState("");
  const [reason, setReason] = useState<PilotItemRefundReason>("missing");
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
  const openRefund = activeRefunds.find(refund => refund.status === "pending" || refund.status === "needs_review");
  const committedPaise = activeRefunds.reduce((sum, refund) => sum + refund.amountPaise, 0);
  const products = order.items.map(item => {
    const used = activeRefunds.filter(refund => refund.productId === item.productId).reduce((sum, r) => sum + r.quantity, 0);
    const refundUnitPaise = "refundUnitPricePaise" in item ? item.refundUnitPricePaise : item.unitPricePaise;
    const reasons: PilotItemRefundReason[] = "refundReasons" in item ? item.refundReasons : ["missing", "damaged"];
    const remainingPaise = paid ? totalPaise - committedPaise :
      Math.min(order.subtotalPaise - committedPaise, order.subtotalPaise - 1);
    return {
      ...item,
      name: language === "ta" ? item.nameTa : item.nameEn,
      refundUnitPaise, reasons,
      min: Math.ceil(100 / refundUnitPaise),
      max: Math.min(item.quantity - used, Math.floor(remainingPaise / refundUnitPaise))
    };
  });
  const available = products.filter(item => item.max >= item.min && item.reasons.length > 0);
  const item = available.find(candidate => candidate.productId === productId) ?? available[0];
  const selectedReason = item?.reasons.find(allowed => allowed === reason) ?? item?.reasons[0];
  const selectedQuantity = item ? Math.min(item.max, Math.max(item.min, quantity)) : 0;
  const recorded = recovery && order.refunds.find(row => row.requestId === recovery.requestId);
  const unresolved = recorded ? null : recovery;
  const retryUnrecorded = unresolved && available.some(product => product.productId === unresolved.productId &&
    product.reasons.includes(unresolved.reason) && unresolved.quantity >= product.min && unresolved.quantity <= product.max);
  const retryPending = paid && openRefund?.status === "pending" && products.some(product =>
    product.productId === openRefund.productId && product.reasons.includes(openRefund.reason)) ? openRefund : null;
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });
  const reference = "#" + order.orderId.slice(0, 8).toUpperCase();
  const savedProduct = review && products.find(candidate => candidate.productId === review.productId);

  function remember(request: PilotItemRefundRequest | null) {
    try {
      if (request) sessionStorage.setItem(storageKey, JSON.stringify(request));
      else sessionStorage.removeItem(storageKey);
    } catch {
      // The persisted order ledger remains the source of truth when browser storage is unavailable.
    }
    if (present.current) setRecovery(request);
  }

  async function send(request: PilotItemRefundRequest | { statusRequestId: string }) {
    if (sending.current || workspaceBusy) return;
    sending.current = true;
    setIsWorking(true);
    setError(undefined);
    onWorking(1);
    const checking = "statusRequestId" in request;
    if (!checking) remember(request);
    try {
      if (checking) {
        if (paid) await storefront.checkPilotItemRefund(order.orderId, request.statusRequestId, accessToken);
        else await storefront.checkItemRefund(order.orderId, request.statusRequestId, accessToken);
      } else if (paid) {
        await storefront.refundPilotOrderItem(request, accessToken);
      } else if (request.reason !== "recalled") {
        await storefront.refundOrderItem({ ...request, reason: request.reason }, accessToken);
      } else {
        throw new ItemRefundError("invalid_request");
      }
      if (!checking || recovery?.requestId === request.statusRequestId) remember(null);
      if (present.current) refresh();
    } catch (failure) {
      const code = failure instanceof ItemRefundError ? failure.code : "unknown";
      const uncertain = code === "unknown" || code === "unauthorized" || (paid && code === "refund_pending");
      if (!checking && !uncertain && code !== "item_refund_disabled") remember(null);
      if (present.current) {
        setReview(undefined);
        setError(code);
        if (paid && !checking && (code === "unknown" || code === "refund_pending" || code === "refund_in_progress")) refresh();
      }
    } finally {
      sending.current = false;
      if (present.current) setIsWorking(false);
      onWorking(-1);
    }
  }

  function selectForReview(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (item && selectedReason) setReview({ productId: item.productId, quantity: selectedQuantity, reason: selectedReason });
  }

  return <li className="operation-card">
    <div className="operation-card-heading">
      <h2><span className="order-id">{reference}</span></h2>
      <time dateTime={order.createdAt}>{date.format(new Date(order.createdAt))}</time>
    </div>
    <div className="order-total"><span>{copy.total}</span><strong>{formatPrice(totalPaise, language)}</strong></div>
    {order.refunds.length > 0 && <ul className="operation-refund-history">
      {order.refunds.map(refund => <li key={refund.refundId}>
        <strong>{copy.statuses[refund.status]}</strong>
        <span>{products.find(p => p.productId === refund.productId)?.name} × {refund.quantity} · {copy.reasons[refund.reason]}</span>
        <span>{formatPrice(refund.amountPaise, language)}</span>
      </li>)}
    </ul>}
    {isWorking && <p role="status">{copy.checking}</p>}
    {error && <p className="error" role="alert">
      {error === "unknown" || error === "unauthorized" || (paid && error === "refund_pending") ? copy.uncertain :
        paid && error === "refund_not_found" && retryUnrecorded ? paidItemRefundCopy[language].noAttempt :
        error === "item_refund_disabled" ? copy.disabled : copy.refused}
    </p>}
    {openRefund ? <div className="operation-actions">
      <button type="button" className="quiet" disabled={workspaceBusy}
        onClick={() => void send({ statusRequestId: openRefund.requestId })}>{copy.check}</button>
      {retryPending && <button type="button" className="quiet" disabled={workspaceBusy}
        onClick={() => void send({ orderId: order.orderId, requestId: retryPending.requestId,
          productId: retryPending.productId, quantity: retryPending.quantity, reason: retryPending.reason })}>{copy.retry}</button>}
    </div> : unresolved ? <div className="operation-actions">
      {!error && <p role="status">{copy.uncertain}</p>}
      {paid && <button type="button" className="quiet" disabled={workspaceBusy}
        onClick={() => void send({ statusRequestId: unresolved.requestId })}>{copy.check}</button>}
      {(!paid || (error === "refund_not_found" && retryUnrecorded)) && <button type="button" className="quiet" disabled={workspaceBusy}
        onClick={() => void send(unresolved)}>{copy.retry}</button>}
    </div> : review && savedProduct ? <div className="operation-refund-review">
      <p>{savedProduct.name} × {review.quantity} · {copy.reasons[review.reason]}</p>
      <div className="order-total">
        <span>{copy.amount}</span><strong>{formatPrice(review.quantity * savedProduct.refundUnitPaise, language)}</strong>
      </div>
      {paid && <p>{paidItemRefundCopy[language].confirmation}</p>}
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
        <select value={selectedReason} onChange={event => {
          const allowed = item.reasons.find(value => value === event.target.value);
          if (allowed) setReason(allowed);
        }}>
          {item.reasons.map(value => <option key={value} value={value}>{copy.reasons[value]}</option>)}
        </select>
      </label>
      <button className="primary" type="submit" disabled={workspaceBusy}>{copy.review}</button>
    </form> : <p>{copy.noUnits}</p>}
  </li>;
}
