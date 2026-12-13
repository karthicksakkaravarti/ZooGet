import { useCallback, useEffect, useRef, useState } from "react";
import { formatPrice, type AftercareOrder, type Language } from "@zooget/core";
import { copy } from "./copy";
import { OrderAftercare, orderAftercareCopy, type OrderAftercareActions } from "./order-aftercare";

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

export function OrderHistory({ language, getOrders, getDeliveryPin, orderRevision, aftercare }: {
  language: Language;
  getOrders: () => Promise<AftercareOrder[]>;
  getDeliveryPin: (orderId: string) => Promise<string | null>;
  orderRevision: number;
  aftercare?: OrderAftercareActions;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const requests = useRef(0);
  const [orders, setOrders] = useState<AftercareOrder[]>([]);
  const [status, setStatus] = useState<"idle" | "loading" | "ready" | "error">("idle");
  const [open, setOpen] = useState(false);
  const [receiptOrderId, setReceiptOrderId] = useState<string>();
  const labels = copy[language];
  const receiptLabels = orderAftercareCopy[language];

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

  const dates = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  return <>
    <button className="quiet" onClick={() => { dialog.current?.showModal(); setOpen(true); void refresh(); }}>{labels.orders}</button>
    <dialog ref={dialog} aria-labelledby="orders-heading" onClose={() => {
      setOpen(false);
      setReceiptOrderId(undefined);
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
          {open && order.status === "out_for_delivery" && <DeliveryPin orderId={order.id} getDeliveryPin={getDeliveryPin} language={language} />}
        </li>)}
      </ol>}
      <button className="quiet order-refresh" onClick={refresh} disabled={status === "loading"}>{labels.refreshOrders}</button>
      </>}
    </dialog>
  </>;
}
