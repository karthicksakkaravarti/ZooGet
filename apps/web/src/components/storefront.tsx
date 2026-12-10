"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import Image from "next/image";
import { createClient, type Session, type SupabaseClient } from "@supabase/supabase-js";
import {
  CheckoutError, createStorefrontClient, formatPrice, sampleCatalog,
  type CatalogProduct, type CheckoutErrorCode, type CheckoutRequest, type CheckoutReservation, type Language
} from "@zooget/core";
import { copy } from "./copy";
import { OrderHistory } from "./order-history";
import { SandboxPayment } from "./sandbox-payment";

const url = process.env.NEXT_PUBLIC_SUPABASE_URL?.trim();
const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim();
const configured = Boolean(url && publishableKey);
const preview = !url && !publishableKey;
const sandboxPaymentsEnabled = process.env.NEXT_PUBLIC_ENABLE_SANDBOX_PAYMENTS === "true";
const storefront = url && publishableKey ? createStorefrontClient({ url, publishableKey }) : null;
const categories = ["all", "pantry", "produce", "household"] as const;

type CoverageStatus = "locating" | "coveragePending" | "available" | "unavailable" | "locationDenied" | "coverageError";
type Labels = (typeof copy)[Language];
type DeliveryPoint = Pick<CheckoutRequest, "latitude" | "longitude">;
type CheckoutState =
  | { status: "idle"; error?: CheckoutErrorCode }
  | { status: "checking"; request: CheckoutRequest }
  | { status: "retry"; request: CheckoutRequest }
  | { status: "held"; reservation: CheckoutReservation; release?: "running" | "error" };

function Account({ labels, client, signedIn, checkoutLocked }: {
  labels: Labels; client: SupabaseClient; signedIn: boolean; checkoutLocked: boolean;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [phone, setPhone] = useState("");
  const [code, setCode] = useState("");
  const [submittedPhone, setSubmittedPhone] = useState("");
  const [working, setWorking] = useState(false);
  const [error, setError] = useState<"badPhone" | "authError">();

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (working) return;

    const nationalPhone = phone.replace(/[\s-]/g, "").replace(/^\+91/, "");
    if (!submittedPhone && !/^[6-9]\d{9}$/.test(nationalPhone)) {
      setError("badPhone");
      return;
    }

    setError(undefined);
    setWorking(true);
    try {
      if (submittedPhone) {
        const result = await client.auth.verifyOtp({ phone: submittedPhone, token: code, type: "sms" });
        if (result.error || !result.data.session) throw new Error("OTP verification failed");
        setSubmittedPhone("");
        setCode("");
        dialog.current?.close();
      } else {
        const e164 = `+91${nationalPhone}`;
        const result = await client.auth.signInWithOtp({ phone: e164 });
        if (result.error) throw new Error("OTP request failed");
        setSubmittedPhone(e164);
      }
    } catch {
      setError("authError");
    } finally {
      setWorking(false);
    }
  }

  async function signOut() {
    if ((await client.auth.signOut({ scope: "local" })).error) {
      setError("authError");
      dialog.current?.showModal();
      return;
    }
  }

  return <>
    {signedIn ? <button className="quiet" onClick={signOut} disabled={checkoutLocked}>{labels.signOut}</button>
      : <button className="quiet" onClick={() => dialog.current?.showModal()}>{labels.signIn}</button>}
    <dialog ref={dialog} aria-labelledby="account-heading">
      <div className="dialog-head">
        <h2 id="account-heading">{labels.signIn}</h2>
        <button className="quiet" onClick={() => dialog.current?.close()}>{labels.close}</button>
      </div>
      <form onSubmit={submit} className="account-form">
        {submittedPhone ? <label>{labels.code}
          <input key="code" autoComplete="one-time-code" inputMode="numeric" required minLength={6} maxLength={6}
            value={code} onChange={(event) => setCode(event.target.value.replace(/\D/g, ""))} />
        </label> : <label>{labels.phone}
          <input key="phone" placeholder="+91" autoComplete="tel" inputMode="tel" maxLength={20} required
            value={phone} onChange={(event) => setPhone(event.target.value)} />
        </label>}
        {submittedPhone && <button type="button" className="quiet" disabled={working} onClick={() => {
          setSubmittedPhone("");
          setCode("");
          setError(undefined);
        }}>{labels.changePhone}</button>}
        {error && <p role="alert" className="error">{labels[error]}</p>}
        <button className="primary" disabled={working} type="submit">
          {working ? labels.working : submittedPhone ? labels.verifyCode : labels.sendCode}
        </button>
      </form>
    </dialog>
  </>;
}

export default function Storefront() {
  const [authClient] = useState(() => url && publishableKey ? createClient(url, publishableKey, {
    auth: { persistSession: false, detectSessionInUrl: false }
  }) : null);
  const [session, setSession] = useState<Session | null>(null);
  const [language, setLanguage] = useState<Language>("en");
  const [category, setCategory] = useState<(typeof categories)[number]>("all");
  const [search, setSearch] = useState("");
  const [products, setProducts] = useState<readonly CatalogProduct[]>(preview ? sampleCatalog : []);
  const [catalogStatus, setCatalogStatus] = useState(configured ? "loading" : preview ? "ready" : "unavailable");
  const [attempt, setAttempt] = useState(0);
  const [basket, setBasket] = useState<Record<string, number>>({});
  const [coverage, setCoverage] = useState<CoverageStatus>();
  const [deliveryPoint, setDeliveryPoint] = useState<DeliveryPoint>();
  const [checkout, setCheckout] = useState<CheckoutState>({ status: "idle" });
  const [paymentWorking, setPaymentWorking] = useState(false);
  const [orderRevision, setOrderRevision] = useState(0);
  const checkoutInFlight = useRef(false);
  const heldId = useRef<string | null>(null);
  const checkoutLocked = checkout.status !== "idle" || paymentWorking;
  const reservation = checkout.status === "held" ? checkout.reservation : null;
  const checkoutError = checkout.status === "retry" ? "unknown" : checkout.status === "idle" ? checkout.error : undefined;
  const labels = copy[language];
  const getOrders = useCallback(async () => {
    if (!storefront || !session?.access_token) throw new Error("Order history unavailable");
    return storefront.getOrders(session.access_token);
  }, [session?.access_token]);

  useEffect(() => { document.documentElement.lang = language; }, [language]);

  useEffect(() => {
    if (!authClient) return;
    const { data } = authClient.auth.onAuthStateChange((_event, current) => {
      setSession(current);
      if (!current) setCheckout({ status: "idle" });
    });
    return () => data.subscription.unsubscribe();
  }, [authClient]);

  useEffect(() => {
    heldId.current = reservation?.id ?? null;
    if (!reservation) return;
    const expiry = setTimeout(() => {
      setCheckout((current) => current.status === "held" && current.reservation.id === reservation.id
        ? { status: "idle", error: "reservation_expired" }
        : current);
    }, Math.max(0, Date.parse(reservation.expiresAt) - Date.now()));
    return () => clearTimeout(expiry);
  }, [reservation]);

  useEffect(() => {
    if (!storefront) return;
    let current = true;
    storefront.getCatalog().then((catalog) => {
      if (!current) return;
      setProducts(catalog);
      setCatalogStatus("ready");
    }).catch(() => { if (current) setCatalogStatus("error"); });
    return () => { current = false; };
  }, [attempt]);

  const query = search.trim().toLocaleLowerCase(language);
  const visible = products.filter((product) => (category === "all" || product.category === category) &&
    (!query || [product.nameEn, product.nameTa].some((value) => value.toLocaleLowerCase(language).includes(query))));
  const lines = products.filter((product) => basket[product.id] > 0);
  const count = lines.reduce((total, product) => total + basket[product.id], 0);
  const subtotal = lines.reduce((total, product) => total + product.pricePaise * basket[product.id], 0);
  const nameOf = (product: CatalogProduct) => language === "ta" ? product.nameTa : product.nameEn;

  function changeQuantity(id: string, delta: number) {
    if (checkoutLocked) return;
    setBasket((previous) => ({ ...previous, [id]: Math.max(0, Math.min(99, (previous[id] ?? 0) + delta)) }));
  }

  function checkCoverage() {
    if (checkoutLocked || coverage === "locating") return;
    if (!storefront) {
      setCoverage(preview ? "coveragePending" : "coverageError");
      return;
    }
    if (!navigator.geolocation) {
      setCoverage("locationDenied");
      return;
    }

    const client = storefront;
    setDeliveryPoint(undefined);
    setCoverage("locating");
    navigator.geolocation.getCurrentPosition(async ({ coords }) => {
      try {
        const { latitude, longitude } = coords;
        const allowed = await client.checkServiceability(latitude, longitude);
        setDeliveryPoint(allowed ? { latitude, longitude } : undefined);
        setCoverage(allowed ? "available" : "unavailable");
      } catch {
        setCoverage("coverageError");
      }
    }, (error) => setCoverage(error.code === 1 ? "locationDenied" : "coverageError"), { timeout: 10_000 });
  }

  async function reserveBasket() {
    if (!storefront || !session || checkoutInFlight.current || !deliveryPoint || !lines.length ||
        (checkout.status !== "idle" && checkout.status !== "retry")) return;

    const request = checkout.status === "retry" ? checkout.request : {
      ...deliveryPoint,
      requestId: crypto.randomUUID(),
      items: lines.map(({ id }) => ({ productId: id, quantity: basket[id] }))
    };
    checkoutInFlight.current = true;
    setCheckout({ status: "checking", request });
    try {
      const hold = await storefront.reserveCheckout(request, session.access_token);
      setCheckout((current) => current.status === "checking" && current.request.requestId === request.requestId
        ? { status: "held", reservation: hold }
        : current);
    } catch (error) {
      const code = error instanceof CheckoutError ? error.code : "unknown";
      setCheckout((current) => {
        if (current.status !== "checking" || current.request.requestId !== request.requestId) return current;
        return code === "unknown" ? { status: "retry", request } : { status: "idle", error: code };
      });
    } finally {
      checkoutInFlight.current = false;
    }
  }

  async function releaseBasket() {
    if (!storefront || !session || checkout.status !== "held" || checkoutInFlight.current) return;

    const hold = checkout.reservation;
    checkoutInFlight.current = true;
    setCheckout({ status: "held", reservation: hold, release: "running" });
    try {
      const released = await storefront.releaseCheckout(hold.id, session.access_token);
      setCheckout((current) => current.status === "held" && current.reservation.id === hold.id
        ? { status: "idle", error: released ? undefined : "reservation_expired" }
        : current);
    } catch {
      setCheckout((current) => current.status === "held" && current.reservation.id === hold.id
        ? { status: "held", reservation: hold, release: "error" }
        : current);
    } finally {
      checkoutInFlight.current = false;
    }
  }

  function lockPayment() {
    if (checkoutInFlight.current) return undefined;
    checkoutInFlight.current = true;
    setPaymentWorking(true);
    return () => {
      checkoutInFlight.current = false;
      setPaymentWorking(false);
    };
  }

  function onPaymentConfirmed(reservationId: string) {
    if (heldId.current === reservationId) {
      heldId.current = null;
      setBasket({});
    }
    setCheckout((current) => {
      const matchingHold = current.status === "held" && current.reservation.id === reservationId;
      const expiredHold = current.status === "idle" && current.error === "reservation_expired";
      return matchingHold || expiredHold ? { status: "idle" } : current;
    });
    setOrderRevision((current) => current + 1);
  }

  return <>
    <header className="topbar">
      <div className="shell nav-inner">
        <a className="brand" href="/" aria-label="ZooGet">Zoo<span>Get</span><i aria-hidden="true" /></a>
        <div className="nav-actions">
          <button className="quiet language" lang={language === "en" ? "ta" : "en"}
            onClick={() => setLanguage(language === "en" ? "ta" : "en")}>{language === "en" ? "தமிழ்" : "English"}</button>
          {authClient && <Account labels={labels} client={authClient} signedIn={Boolean(session)} checkoutLocked={checkoutLocked} />}
          {storefront && session && <OrderHistory key={session.user.id} language={language} getOrders={getOrders} orderRevision={orderRevision} />}
          <a href="#basket" className="basket-link">{labels.basket}{count > 0 && <span>{count}</span>}</a>
        </div>
      </div>
    </header>
    <main className="shell">
      <section className="hero" aria-labelledby="intro">
        <div className="hero-content">
          <p className="area"><span aria-hidden="true" />{labels.market}</p>
          <h1 id="intro">{labels.title}</h1>
          <p className="hero-description">{labels.intro}</p>
          <button className="primary" onClick={checkCoverage} disabled={coverage === "locating" || checkoutLocked}>{labels.coverage}</button>
          {coverage && <p className="coverage" role="status">{labels[coverage]}</p>}
        </div>
        <div className="hero-image"><Image src="/city-center-market.webp" alt="" fill sizes="(max-width: 640px) 100vw, 54vw" priority /></div>
      </section>

      <div className="shop">
        <section aria-labelledby="catalog-title">
          <div className="catalog-heading">
            <div><h2 id="catalog-title">{labels.catalog}</h2>{preview && <p className="preview">{labels.preview}</p>}</div>
            <input type="search" aria-label={labels.search} placeholder={labels.search} value={search}
              onChange={(event) => setSearch(event.target.value)} />
          </div>
          <div className="filters" role="group" aria-label={labels.catalog}>
            {categories.map((option) => <button key={option} type="button" aria-pressed={category === option}
              onClick={() => setCategory(option)}>{labels[option]}</button>)}
          </div>
          {catalogStatus === "loading" && <p className="empty" role="status">{labels.loading}</p>}
          {catalogStatus === "unavailable" && <p className="empty" role="alert">{labels.configError}</p>}
          {catalogStatus === "error" && <div className="empty" role="alert">{labels.loadError} <button className="quiet" onClick={() => {
            setCatalogStatus("loading");
            setAttempt(attempt + 1);
          }}>{labels.retry}</button></div>}
          {catalogStatus === "ready" && visible.length === 0 && <p className="empty" role="status">
            {products.length === 0 ? labels.noCatalog : labels.noMatches}
          </p>}
          <div className="products">
            {visible.map((product) => <article className="product" key={product.id}>
              <p className={`category ${product.category}`}>{labels[product.category]}</p>
              <h3>{nameOf(product)}</h3>
              <p className="weight">{product.packSize}</p>
              <div className="product-bottom">
                <strong>{formatPrice(product.pricePaise, language)}</strong>
                <button className="add" aria-label={`${labels.add} ${nameOf(product)}`} disabled={checkoutLocked || (basket[product.id] ?? 0) >= 99} onClick={() => changeQuantity(product.id, 1)}>{labels.add} <span aria-hidden="true">+</span></button>
              </div>
            </article>)}
          </div>
        </section>
        <aside className="basket" id="basket" aria-labelledby="basket-title">
          <h2 id="basket-title">{labels.basket} <span aria-live="polite">{count}</span></h2>
          {lines.length === 0 && <p className="basket-empty">{labels.emptyBasket}</p>}
          {reservation?.items.map((item) => <div className="basket-line" key={item.productId}>
            <strong>{language === "ta" ? item.nameTa : item.nameEn} × {item.quantity}</strong>
            <span>{formatPrice(item.unitPricePaise * item.quantity, language)}</span>
          </div>)}
          {!reservation && lines.map((product) => <div className="basket-line" key={product.id}>
            <div><strong>{nameOf(product)}</strong><p>{formatPrice(product.pricePaise * basket[product.id], language)}</p></div>
            <div className="stepper">
              <button aria-label={`${labels.decrease} ${nameOf(product)}`} disabled={checkoutLocked} onClick={() => changeQuantity(product.id, -1)}>−</button>
              <span>{basket[product.id]}</span>
              <button aria-label={`${labels.increase} ${nameOf(product)}`} disabled={checkoutLocked || basket[product.id] >= 99} onClick={() => changeQuantity(product.id, 1)}>+</button>
            </div>
          </div>)}
          {count > 0 && <div className="subtotal"><span>{labels.subtotal}</span><strong>{formatPrice(reservation?.subtotalPaise ?? subtotal, language)}</strong></div>}
          {checkout.status === "held" ? <div className="checkout-actions">
            <p role="status">{labels.held} {new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", { hour: "numeric", minute: "2-digit" }).format(new Date(checkout.reservation.expiresAt))}</p>
            <p>{labels.heldNote}</p>
            {checkout.release === "error" && <p className="error" role="alert">{labels.releaseError}</p>}
            <button className="quiet" onClick={releaseBasket} disabled={checkout.release === "running" || paymentWorking}>{checkout.release === "running" ? labels.releasing : labels.release}</button>
          </div> : <>
            {checkoutError && <p className="error checkout-error" role="alert">{labels.checkoutErrors[checkoutError]}</p>}
            {session && deliveryPoint && count > 0 && <button className="primary checkout-button" onClick={reserveBasket} disabled={checkout.status === "checking" || paymentWorking}>
              {checkout.status === "checking" ? labels.reserving : checkout.status === "retry" ? labels.retry : labels.reserve}
            </button>}
            {configured && count > 0 && (!session || !deliveryPoint) && <p className="basket-note">{labels.reserveHint}</p>}
            {(!configured || count === 0) && <p className="basket-note">{labels.comingSoon}</p>}
          </>}
          {sandboxPaymentsEnabled && storefront && session && <SandboxPayment key={session.user.id} reservation={reservation}
            releasePending={checkout.status === "held" && checkout.release === "running"} client={storefront}
            accessToken={session.access_token} labels={labels} lockPayment={lockPayment} onConfirmed={onPaymentConfirmed} />}
        </aside>
      </div>
    </main>
  </>;
}
