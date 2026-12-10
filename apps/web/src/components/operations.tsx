"use client";

import { useCallback, useEffect, useRef, useState, type FormEvent } from "react";
import { createClient, type Session } from "@supabase/supabase-js";
import {
  createStorefrontClient, formatPrice, FulfillmentError,
  type FulfillmentAction, type FulfillmentErrorCode, type FulfillmentOrder, type FulfillmentRequest,
  type HubFulfillment, type Language
} from "@zooget/core";
import { Account } from "./account";
import { copy } from "./copy";

const url = process.env.NEXT_PUBLIC_SUPABASE_URL?.trim();
const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim();
const client = url && publishableKey ? createStorefrontClient({ url, publishableKey }) : null;

type Queue = { status: "loading" | "error" | "forbidden" } | { status: "ready"; data: HubFulfillment };
type UpdateStatus = "saving" | "updated" | FulfillmentErrorCode;

function routeUrl(latitude: number | null, longitude: number | null) {
  if (latitude === null || longitude === null || !Number.isFinite(latitude) || !Number.isFinite(longitude) ||
      Math.abs(latitude) > 90 || Math.abs(longitude) > 180) return undefined;
  const params = new URLSearchParams({ api: "1", destination: `${latitude},${longitude}`, dir_action: "navigate" });
  return `https://www.google.com/maps/dir/?${params}`;
}

function OrderCard({ order, riders, language, blocked, onAction }: {
  order: FulfillmentOrder;
  riders: HubFulfillment["riders"];
  language: Language;
  blocked: boolean;
  onAction: (action: FulfillmentAction, details?: Pick<FulfillmentRequest, "riderId" | "deliveryPin">) => void;
}) {
  const labels = copy[language];
  const staff = labels.fulfillment;
  const route = routeUrl(order.latitude, order.longitude);
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  function assign(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const riderId = new FormData(event.currentTarget).get("riderId");
    if (typeof riderId === "string" && riders.some((rider) => rider.id === riderId)) onAction("assign_rider", { riderId });
  }

  function deliver(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const deliveryPin = new FormData(event.currentTarget).get("deliveryPin");
    event.currentTarget.reset();
    if (typeof deliveryPin === "string" && /^\d{6}$/.test(deliveryPin)) onAction("deliver", { deliveryPin });
  }

  return <li className="operation-card">
    <div className="operation-card-heading">
      <h2>{labels.orderStatus[order.status]} <span className="order-id">{order.id}</span></h2>
      <time dateTime={order.updatedAt}>{date.format(new Date(order.updatedAt))}</time>
    </div>
    <ul className="operation-lines">
      {order.items.map((item) => <li key={item.productId}>
        <span>{language === "ta" ? item.nameTa : item.nameEn} × {item.quantity}</span>
        <span>{formatPrice(item.quantity * item.unitPricePaise, language)}</span>
      </li>)}
    </ul>
    <div className="order-total"><strong>{labels.subtotal}</strong><strong>{formatPrice(order.subtotalPaise, language)}</strong></div>
    {route && <a className="quiet operation-route" href={route} target="_blank" rel="noopener noreferrer">{staff.route}</a>}
    {order.allowedActions.length > 0 && <div className="operation-actions">
      {order.allowedActions.map((action) => {
        if (action === "assign_rider") return <form key={action} onSubmit={assign} className="operation-form">
          <div className="operation-field">
            <label htmlFor={`rider-${order.id}`}>{staff.selectRider}</label>
            <select id={`rider-${order.id}`} name="riderId" required defaultValue={order.riderId ?? ""} disabled={blocked || riders.length === 0}>
              <option value="">{staff.chooseRider}</option>
              {riders.map((rider) => <option key={rider.id} value={rider.id}>{rider.name}</option>)}
            </select>
          </div>
          <button type="submit" className="primary" disabled={blocked || riders.length === 0}>{staff.actions[action]}</button>
        </form>;
        if (action === "deliver") return <form key={action} onSubmit={deliver} className="operation-form" autoComplete="off">
          <label>{labels.deliveryPin}
            <input name="deliveryPin" inputMode="numeric" autoComplete="off" required minLength={6}
              maxLength={6} pattern="[0-9]{6}" disabled={blocked} />
          </label>
          <button type="submit" className="primary" disabled={blocked}>{staff.actions[action]}</button>
        </form>;
        return <button key={action} className="primary" onClick={() => onAction(action)} disabled={blocked}>{staff.actions[action]}</button>;
      })}
    </div>}
  </li>;
}

function FulfillmentQueue({ storefront, accessToken, language }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
}) {
  const [queue, setQueue] = useState<Queue>({ status: "loading" });
  const [update, setUpdate] = useState<UpdateStatus>();
  const reads = useRef(0);
  const working = useRef(false);
  const pending = useRef<FulfillmentRequest | undefined>(undefined);
  const mounted = useRef(false);
  const labels = copy[language];
  const staff = labels.fulfillment;

  const loadQueue = useCallback(async () => {
    const version = ++reads.current;
    setQueue({ status: "loading" });
    try {
      const data = await storefront.getHubFulfillment(accessToken);
      if (version !== reads.current) return;
      if (data.roles.length === 0) throw new FulfillmentError("forbidden");
      setQueue({ status: "ready", data });
    } catch (error) {
      if (version !== reads.current) return;
      const forbidden = error instanceof FulfillmentError && error.code === "forbidden";
      if (forbidden) {
        pending.current = undefined;
        setUpdate(undefined);
      }
      setQueue({ status: forbidden ? "forbidden" : "error" });
    }
  }, [storefront, accessToken]);

  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      reads.current++;
      pending.current = undefined;
    };
  }, []);

  useEffect(() => { void loadQueue(); }, [loadQueue]);

  async function send(request: FulfillmentRequest) {
    if (working.current) return;
    working.current = true;
    pending.current = request;
    setUpdate("saving");
    try {
      await storefront.advanceFulfillment(request, accessToken);
      if (!mounted.current) return;
      pending.current = undefined;
      setUpdate("updated");
      await loadQueue();
    } catch (error) {
      if (!mounted.current) return;
      const code = error instanceof FulfillmentError ? error.code : "unknown";
      if (code !== "unknown") pending.current = undefined;
      setUpdate(code);
      if (code === "stale_transition" || code === "invalid_action" || code === "invalid_rider" ||
          code === "forbidden" || code === "request_conflict") await loadQueue();
    } finally {
      working.current = false;
    }
  }

  function start(order: FulfillmentOrder, action: FulfillmentAction, details?: Pick<FulfillmentRequest, "riderId" | "deliveryPin">) {
    if (pending.current || working.current || !order.allowedActions.includes(action)) return;
    void send({ orderId: order.id, action, requestId: crypto.randomUUID(), ...details });
  }

  const busy = update === "saving";
  const blocked = busy || update === "unknown";

  return <section className="operation-queue" aria-label={staff.title} aria-busy={busy || queue.status === "loading"}>
    <button className="quiet" onClick={() => void loadQueue()} disabled={busy || queue.status === "loading"}>{staff.refresh}</button>
    {busy && <p role="status">{labels.working}</p>}
    {update === "updated" && <p role="status">{staff.updated}</p>}
    {update && update !== "saving" && update !== "updated" && <p className="error" role="alert">{staff.errors[update]}</p>}
    {update === "unknown" && queue.status === "ready" && <button className="primary" onClick={() => {
      if (pending.current) void send(pending.current);
    }}>{staff.retry}</button>}
    {queue.status === "loading" && <p role="status">{staff.loading}</p>}
    {queue.status === "error" && <p className="error" role="alert">{staff.loadError}</p>}
    {queue.status === "forbidden" && <p className="error" role="alert">{staff.errors.forbidden}</p>}
    {queue.status === "ready" && (queue.data.orders.length ? <ol className="operation-list">
      {queue.data.orders.map((order) => <OrderCard key={order.id} order={order} riders={queue.data.riders}
        language={language} blocked={blocked} onAction={(action, details) => start(order, action, details)} />)}
    </ol> : <p role="status">{staff.empty}</p>)}
  </section>;
}

export function Operations() {
  const [authClient] = useState(() => url && publishableKey ? createClient(url, publishableKey, {
    auth: { persistSession: false, detectSessionInUrl: false }
  }) : null);
  const [session, setSession] = useState<Session | null>(null);
  const [language, setLanguage] = useState<Language>("en");
  const labels = copy[language];

  useEffect(() => { document.documentElement.lang = language; }, [language]);
  useEffect(() => {
    if (!authClient) return;
    const { data } = authClient.auth.onAuthStateChange((_event, current) => setSession(current));
    return () => data.subscription.unsubscribe();
  }, [authClient]);

  return <>
    <header className="topbar">
      <div className="shell nav-inner">
        <a className="brand" href="/" aria-label="ZooGet">Zoo<span>Get</span><i aria-hidden="true" /></a>
        <div className="nav-actions">
          <button className="quiet language" lang={language === "en" ? "ta" : "en"}
            onClick={() => setLanguage(language === "en" ? "ta" : "en")}>{language === "en" ? "தமிழ்" : "English"}</button>
          {authClient && <Account labels={labels} client={authClient} signedIn={Boolean(session)} allowSignup={false} />}
        </div>
      </div>
    </header>
    <main className="shell operations">
      <p className="area">{labels.market}</p>
      <h1>{labels.fulfillment.title}</h1>
      {!client && <p className="error" role="alert">{labels.configError}</p>}
      {client && !session && <p>{labels.fulfillment.signIn}</p>}
      {client && session && <FulfillmentQueue key={session.user.id} storefront={client} accessToken={session.access_token} language={language} />}
    </main>
  </>;
}
