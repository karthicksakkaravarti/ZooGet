import { useCallback, useEffect, useRef, useState } from "react";
import { formatPrice, PilotOrderCancellationError, type AftercareOrder, type Language,
  type PilotCancellationOrderWithAddress, type PilotOrderCancellation } from "@zooget/core";
import { copy } from "./copy";
import { OrderAftercare, orderAftercareCopy, type OrderAftercareActions } from "./order-aftercare";
import { pilotCancellationCopy } from "./pilot-cancellation-copy";

type PilotCancellationActions = {
  cancel: (orderId: string) => Promise<PilotOrderCancellation>;
  status: (orderId: string) => Promise<PilotOrderCancellation>;
};
type CancellationOffer = { orderId: string; amountPaise: number };
type CancellationAction = "cancel" | "status";
type CancellationNotice = { orderId: string; action: CancellationAction; unavailable: boolean };

function isPilotCancellationOrder(order: AftercareOrder): order is PilotCancellationOrderWithAddress {
  return "canCancel" in order;
}

function DeliveryPin({ orderId, getDeliveryPin, language }: {
  orderId: string;
  getDeliveryPin: (orderId: string) => Promise<string | null>;
  language: Language;
}) {
  const labels = copy[language];
  const [pin, setPin] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [failed, setFailed] = useState(false);
  const pending = useRef(false);

  async function showPin() {
    if (pending.current) return;
    pending.current = true;
    setLoading(true);
    setFailed(false);
    try {
      const result = await getDeliveryPin(orderId);
      setPin(result);
      setFailed(result === null);
    } catch {
      setFailed(true);
    } finally {
      pending.current = false;
      setLoading(false);
    }
  }

  return <div className="delivery-pin">
    {pin ? <>
      <p role="status">{labels.deliveryPin} <strong>{pin}</strong></p>
      <button className="quiet" onClick={() => setPin(null)}>{labels.hideDeliveryPin}</button>
    </> : <button className="quiet" onClick={showPin} disabled={loading}>{loading ? labels.working : labels.showDeliveryPin}</button>}
    {failed && <p className="error" role="alert">{labels.pinUnavailable}</p>}
  </div>;
}

export function OrderHistory({ language, getOrders, getDeliveryPin, orderRevision, aftercare, pilotCancellation }: {
  language: Language;
  getOrders: () => Promise<AftercareOrder[]>;
  getDeliveryPin: (orderId: string) => Promise<string | null>;
  orderRevision: number;
  aftercare?: OrderAftercareActions;
  pilotCancellation?: PilotCancellationActions;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const requests = useRef(0);
  const [orders, setOrders] = useState<AftercareOrder[]>([]);
  const [status, setStatus] = useState<"idle" | "loading" | "ready" | "error">("idle");
  const [open, setOpen] = useState(false);
  const [receiptOrderId, setReceiptOrderId] = useState<string>();
  const [cancellationOffer, setCancellationOffer] = useState<CancellationOffer>();
  const [activeCancellation, setActiveCancellation] = useState<string>();
  const [cancellationNotice, setCancellationNotice] = useState<CancellationNotice>();
  const cancellationInFlight = useRef(false);
  const labels = copy[language];
  const receiptLabels = orderAftercareCopy[language];
  const cancellationLabels = pilotCancellationCopy[language];

  const refresh = useCallback(async () => {
    const request = ++requests.current;
    setStatus("loading");
    try {
      const result = await getOrders();
      if (request !== requests.current) return;
      setOrders(result);
      setStatus("ready");
    } catch {
      if (request !== requests.current) return;
      setOrders([]);
      setStatus("error");
    }
  }, [getOrders]);

  useEffect(() => {
    if (dialog.current?.open) void refresh();
  }, [orderRevision, refresh]);

  async function runCancellation(order: PilotCancellationOrderWithAddress, action: CancellationAction) {
    if (!pilotCancellation || cancellationInFlight.current || status !== "ready") return;
    const amount = order.status === "cancelled" ? order.refundAmountPaise : order.fullRefundAmountPaise;
    if (amount === null) return;
    if (order.status !== "cancelled" && (action !== "cancel" || !order.canCancel ||
        cancellationOffer?.orderId !== order.id || cancellationOffer.amountPaise !== amount)) return;
    if (order.status === "cancelled" && order.refundStatus !== "pending" &&
        (action !== "status" || order.refundStatus !== "needs_review")) return;

    cancellationInFlight.current = true;
    setActiveCancellation(order.id);
    setCancellationOffer(undefined);
    setCancellationNotice(undefined);
    try {
      const result = await pilotCancellation[action](order.id);
      if (result.orderId !== order.id || result.refundAmountPaise !== amount) throw new PilotOrderCancellationError("unknown");
      requests.current++;
      setOrders(current => current.map(existing => {
        if (!isPilotCancellationOrder(existing) || existing.id !== order.id ||
            existing.refundStatus === "processed" || existing.refundStatus === "failed") return existing;
        return { ...existing, status: "cancelled", canCancel: false, fullRefundAmountPaise: null,
          refundStatus: result.refundStatus, refundAmountPaise: result.refundAmountPaise };
      }));
      setStatus("ready");
    } catch (error) {
      setCancellationNotice({ orderId: order.id, action, unavailable: error instanceof PilotOrderCancellationError &&
        ["not_cancellable", "cancellation_disabled", "forbidden", "order_not_found"].includes(error.code) });
      await refresh();
    } finally {
      cancellationInFlight.current = false;
      setActiveCancellation(undefined);
    }
  }

  const dates = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  return <>
    <button className="quiet" onClick={() => { dialog.current?.showModal(); setOpen(true); void refresh(); }}>{labels.orders}</button>
    <dialog ref={dialog} aria-labelledby="orders-heading" onClose={() => {
      setOpen(false);
      setReceiptOrderId(undefined);
      setCancellationOffer(undefined);
    }}>
      <div className="dialog-head">
        <h2 id="orders-heading">{receiptOrderId ? receiptLabels.receipt : labels.orders}</h2>
        <button className="quiet" onClick={() => dialog.current?.close()}>{labels.close}</button>
      </div>
      {receiptOrderId && aftercare && <>
        <button className="quiet order-refresh" onClick={() => setReceiptOrderId(undefined)}>{receiptLabels.back}</button>
        <OrderAftercare key={receiptOrderId} orderId={receiptOrderId} actions={aftercare} language={language} />
      </>}
      {!receiptOrderId && <>
      {status === "loading" && <p role="status">{labels.working}</p>}
      {status === "error" && <p className="error" role="alert">{labels.ordersError}</p>}
      {status === "error" && cancellationNotice && <p role="alert" className="error">{cancellationLabels.retry}</p>}
      {status === "ready" && orders.length === 0 && <p role="status">{labels.noOrders}</p>}
      {status === "ready" && orders.length > 0 && <ol className="order-list">
        {orders.map((order) => <li key={order.id}>
          <h3>{order.status === "cancelled" ? receiptLabels.cancelled : labels.orderStatus[order.status]} <span className="order-id">{order.id}</span></h3>
          <time dateTime={order.createdAt}>{dates.format(new Date(order.createdAt))}</time>
          <ul>
            {order.items.map((item) => <li key={item.productId}>
              <span>{language === "ta" ? item.nameTa : item.nameEn} × {item.quantity}</span>
              <span>{formatPrice(item.unitPricePaise * item.quantity, language)}</span>
            </li>)}
          </ul>
          <div className="order-total"><strong>{labels.subtotal}</strong><strong>{formatPrice(order.subtotalPaise, language)}</strong></div>
          {aftercare && <button className="quiet" onClick={() => setReceiptOrderId(order.id)}>{receiptLabels.open}</button>}
          {pilotCancellation && isPilotCancellationOrder(order) && <div className="pilot-cancellation">
            {activeCancellation === order.id && <p role="status">{cancellationLabels.working}</p>}
            {cancellationNotice?.orderId === order.id &&
              (cancellationNotice.action === "status" || order.status !== "cancelled") &&
              <p role="alert" className="error">{cancellationNotice.unavailable ? cancellationLabels.unavailable : cancellationLabels.retry}</p>}
            {order.canCancel && order.fullRefundAmountPaise !== null && <>
              <button type="button" className="quiet" disabled={Boolean(activeCancellation)}
                aria-expanded={cancellationOffer?.orderId === order.id && cancellationOffer.amountPaise === order.fullRefundAmountPaise}
                onClick={() => {
                  if (order.fullRefundAmountPaise === null) return;
                  setCancellationNotice(undefined);
                  setCancellationOffer({ orderId: order.id, amountPaise: order.fullRefundAmountPaise });
                }}>{cancellationLabels.open}</button>
              {cancellationOffer?.orderId === order.id && cancellationOffer.amountPaise === order.fullRefundAmountPaise &&
                <div className="pilot-cancellation-confirmation" role="group" aria-label={cancellationLabels.confirm}>
                  <p>{cancellationLabels.fullRefund} <strong>{formatPrice(order.fullRefundAmountPaise, language)}</strong></p>
                  <p>{cancellationLabels.originalMethod}</p>
                  <div className="pilot-cancellation-actions">
                    <button type="button" className="quiet" onClick={() => setCancellationOffer(undefined)}>{cancellationLabels.keep}</button>
                    <button type="button" className="primary" disabled={Boolean(activeCancellation)}
                      onClick={() => void runCancellation(order, "cancel")}>{cancellationLabels.confirm}</button>
                  </div>
                </div>}
            </>}
            {order.status === "cancelled" && order.refundStatus !== null && order.refundAmountPaise !== null && <>
              <p role="status">{cancellationLabels.statuses[order.refundStatus]} · <strong>{formatPrice(order.refundAmountPaise, language)}</strong></p>
              {order.refundStatus === "needs_review" && <p>{cancellationLabels.reviewHelp}</p>}
              {order.refundStatus === "failed" && <p>{cancellationLabels.failedHelp}</p>}
              {(order.refundStatus === "pending" || order.refundStatus === "needs_review") &&
                <div className="pilot-cancellation-actions">
                  <button type="button" className="quiet" disabled={Boolean(activeCancellation)}
                    onClick={() => void runCancellation(order, "status")}>{cancellationLabels.check}</button>
                  {order.refundStatus === "pending" && <button type="button" className="quiet" disabled={Boolean(activeCancellation)}
                    onClick={() => void runCancellation(order, "cancel")}>{cancellationLabels.resume}</button>}
                </div>}
            </>}
          </div>}
          {open && order.status === "out_for_delivery" && <DeliveryPin orderId={order.id} getDeliveryPin={getDeliveryPin} language={language} />}
        </li>)}
      </ol>}
      <button className="quiet order-refresh" onClick={refresh} disabled={status === "loading" || Boolean(activeCancellation)}>{labels.refreshOrders}</button>
      </>}
    </dialog>
  </>;
}
