import { useCallback, useEffect, useRef, useState } from "react";
import { formatPrice, type CustomerOrder, type Language } from "@zooget/core";
import { copy } from "./copy";

export function OrderHistory({ language, getOrders, orderRevision }: {
  language: Language;
  getOrders: () => Promise<CustomerOrder[]>;
  orderRevision: number;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const requests = useRef(0);
  const [orders, setOrders] = useState<CustomerOrder[]>([]);
  const [status, setStatus] = useState<"idle" | "loading" | "ready" | "error">("idle");
  const labels = copy[language];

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
    <button className="quiet" onClick={() => { dialog.current?.showModal(); void refresh(); }}>{labels.orders}</button>
    <dialog ref={dialog} aria-labelledby="orders-heading">
      <div className="dialog-head">
        <h2 id="orders-heading">{labels.orders}</h2>
        <button className="quiet" onClick={() => dialog.current?.close()}>{labels.close}</button>
      </div>
      {status === "loading" && <p role="status">{labels.working}</p>}
      {status === "error" && <p className="error" role="alert">{labels.ordersError}</p>}
      {status === "ready" && orders.length === 0 && <p role="status">{labels.noOrders}</p>}
      {status === "ready" && orders.length > 0 && <ol className="order-list">
        {orders.map((order) => <li key={order.id}>
          <h3>{labels.confirmed} <span className="order-id">{order.id}</span></h3>
          <time dateTime={order.createdAt}>{dates.format(new Date(order.createdAt))}</time>
          <ul>
            {order.items.map((item) => <li key={item.productId}>
              <span>{language === "ta" ? item.nameTa : item.nameEn} × {item.quantity}</span>
              <span>{formatPrice(item.unitPricePaise * item.quantity, language)}</span>
            </li>)}
          </ul>
          <div className="order-total"><strong>{labels.subtotal}</strong><strong>{formatPrice(order.subtotalPaise, language)}</strong></div>
        </li>)}
      </ol>}
      <button className="quiet order-refresh" onClick={refresh} disabled={status === "loading"}>{labels.refreshOrders}</button>
    </dialog>
  </>;
}
