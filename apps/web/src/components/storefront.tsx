"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import Image from "next/image";
import { createClient, type Session } from "@supabase/supabase-js";
import {
  catalogPackCopy, CheckoutError, createStorefrontClient, filterCatalogProducts, formatPrice, isPilotCheckoutQuoteEnabled, lotDateCopy, normalizeDeliveryAddress,
  quoteMatchesActiveReservation, sampleCatalog,
  type CatalogProduct, type CheckoutErrorCode, type CheckoutQuote, type CheckoutRequest, type CheckoutRequestWithAddress,
  type CheckoutReservation, type CheckoutReservationWithAddress, type CheckoutWindowAvailability,
  type Language, type OrderSupportRequest, type PilotCheckoutPaymentScope
} from "@zooget/core";
import { copy } from "./copy";
import { Account } from "./account";
import { Brand } from "./brand";
import { OrderHistory } from "./order-history";
import { pilotDeletionConfig } from "./pilot-account-deletion-model";
import { PilotPayment } from "./pilot-payment";
import { PilotQuoteReview } from "./pilot-quote-review";
import { SandboxPayment } from "./sandbox-payment";
import { readStagingStorefrontReset, stagingAccountDeletionConfig } from "./staging-account-deletion";

const url = process.env.NEXT_PUBLIC_SUPABASE_URL?.trim();
const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim();
const configured = Boolean(url && publishableKey);
const preview = !url && !publishableKey;
const isZooGetStaging = url === "https://ylmsejecbgavymaqscjt.supabase.co";
const allowCustomerEmail = isZooGetStaging && process.env.NEXT_PUBLIC_ENABLE_STAGING_CUSTOMER_EMAIL === "true";
const sandboxPaymentsEnabled = isZooGetStaging && process.env.NEXT_PUBLIC_ENABLE_SANDBOX_PAYMENTS === "true";
const pilotProjectUrl = process.env.NEXT_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL;
const pilotQuotesEnabled = configured && isPilotCheckoutQuoteEnabled(url, pilotProjectUrl);
const pilotPaymentsEnabled = pilotQuotesEnabled && process.env.NEXT_PUBLIC_ENABLE_RAZORPAY_PILOT_CHECKOUT === "true";
const pilotAftercareEnabled = pilotQuotesEnabled && process.env.NEXT_PUBLIC_ENABLE_PILOT_ORDER_AFTERCARE === "true";
const pilotCancellationEnabled = pilotAftercareEnabled && process.env.NEXT_PUBLIC_ENABLE_PILOT_ORDER_CANCELLATIONS === "true";
const orderAftercareEnabled = isZooGetStaging || pilotAftercareEnabled;
const storefront = url && publishableKey ? createStorefrontClient({
  url, publishableKey, pilotPaymentProjectUrl: pilotPaymentsEnabled ? pilotProjectUrl : undefined,
  pilotOrderAftercareProjectUrl: pilotAftercareEnabled ? pilotProjectUrl : undefined,
  pilotOrderCancellationProjectUrl: pilotCancellationEnabled ? pilotProjectUrl : undefined
}) : null;
const categories = ["all", "pantry", "produce", "household"] as const;

type CoverageStatus = "locating" | "coveragePending" | "available" | "unavailable" | "locationDenied" | "coverageError" | "preciseLocation";
type DeliveryPoint = Pick<CheckoutRequest, "latitude" | "longitude">;
type HoldRequest = CheckoutRequest | CheckoutRequestWithAddress;
type CheckoutState =
  | { status: "idle"; error?: CheckoutErrorCode }
  | { status: "checking"; request: HoldRequest }
  | { status: "retry"; request: HoldRequest }
  | { status: "held"; reservation: CheckoutReservation | CheckoutReservationWithAddress; release?: "running" | "error" };

function hasPreciseLocation({ coords, timestamp }: GeolocationPosition) {
  return Math.abs(Date.now() - timestamp) <= 15_000 && coords.accuracy >= 0 && coords.accuracy <= 100 &&
    coords.latitude >= -90 && coords.latitude <= 90 && coords.longitude >= -180 && coords.longitude <= 180;
}

function hasDeliveryAddress(reservation: CheckoutReservation): reservation is CheckoutReservationWithAddress {
  // Only the validated v2 RPC result includes a delivery address.
  return "deliveryAddress" in reservation;
}

export default function Storefront() {
  const [paidDeletionAvailable, setPaidDeletionAvailable] = useState(false);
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
  const [addressLine, setAddressLine] = useState("");
  const [landmark, setLandmark] = useState("");
  const [checkout, setCheckout] = useState<CheckoutState>({ status: "idle" });
  const [acceptedQuote, setAcceptedQuote] = useState<{ userId: string; quote: CheckoutQuote }>();
  const [checkoutAvailability, setCheckoutAvailability] = useState<CheckoutWindowAvailability>();
  const [checkoutWorking, setCheckoutWorking] = useState(false);
  const [orderRevision, setOrderRevision] = useState(0);
  const checkoutInFlight = useRef(false);
  const availabilityReads = useRef(0);
  const locationReads = useRef(0);
  const checkoutOwner = useRef<string | undefined>(undefined);
  const heldId = useRef<string | null>(null);
  const checkoutLocked = checkout.status !== "idle" || checkoutWorking;
  const reservation = checkout.status === "held" ? checkout.reservation : null;
  const addressedReservation = reservation && hasDeliveryAddress(reservation) ? reservation : null;
  const payableQuote = acceptedQuote && session?.user.id === acceptedQuote.userId && addressedReservation &&
    quoteMatchesActiveReservation(acceptedQuote.quote, addressedReservation) ? acceptedQuote.quote : undefined;
  const deliveryAddress = pilotQuotesEnabled ? normalizeDeliveryAddress(addressLine, landmark) : null;
  const checkoutError = checkout.status === "retry" ? "unknown" : checkout.status === "idle" ? checkout.error : undefined;
  const labels = copy[language];
  const packCopy = catalogPackCopy[language];
  const dates = lotDateCopy[language];
  const checkoutOpen = checkoutAvailability && checkoutAvailability.status === "open";
  const closedMessages = {
    paused: labels.checkoutPaused, at_capacity: labels.checkoutAtCapacity,
    closed: labels.checkoutWindowClosed, delivery_unavailable: labels.checkoutAreaUnavailable
  };
  const getOrders = useCallback(async () => {
    if (!storefront || !session?.access_token) throw new Error("Order history unavailable");
    if (pilotCancellationEnabled) return storefront.getPilotCancellationOrdersWithAddress(session.access_token);
    return orderAftercareEnabled ? storefront.getAftercareOrders(session.access_token) : storefront.getOrders(session.access_token);
  }, [session?.access_token]);
  const getDeliveryPin = useCallback(async (orderId: string) => {
    if (!storefront || !session?.access_token) return null;
    return storefront.getDeliveryPin(orderId, session.access_token);
  }, [session?.access_token]);
  const getReceipt = useCallback(async (orderId: string) => {
    if (!storefront || !session?.access_token) return null;
    return storefront.getOrderReceipt(orderId, session.access_token);
  }, [session?.access_token]);
  const openSupport = useCallback(async (request: OrderSupportRequest) => {
    if (!storefront || !session?.access_token) throw new Error("Order support unavailable");
    return storefront.openOrderSupport(request, session.access_token);
  }, [session?.access_token]);

  const refreshCheckoutAvailability = useCallback(async () => {
    if (!isZooGetStaging || !storefront) return;
    const read = ++availabilityReads.current;
    try {
      const availability = await storefront.getCheckoutWindowAvailability();
      if (read === availabilityReads.current) setCheckoutAvailability(availability);
    } catch {
      // A failed status read leaves the last state visible. Reservation is checked by the server.
    }
  }, []);

  useEffect(() => { document.documentElement.lang = language; }, [language]);
  useEffect(() => {
    setPaidDeletionAvailable(Boolean(pilotDeletionConfig && window.location.origin === pilotDeletionConfig.webOrigin));
  }, []);

  useEffect(() => {
    if (!stagingAccountDeletionConfig) return;
    const initialReset = readStagingStorefrontReset();
    const refreshAfterDeletion = () => {
      if (readStagingStorefrontReset() !== initialReset) window.location.reload();
    };
    window.addEventListener("pageshow", refreshAfterDeletion);
    return () => window.removeEventListener("pageshow", refreshAfterDeletion);
  }, []);

  useEffect(() => {
    if (!isZooGetStaging) return;
    const refresh = () => void refreshCheckoutAvailability();
    refresh();
    window.addEventListener("focus", refresh);
    return () => {
      availabilityReads.current++;
      window.removeEventListener("focus", refresh);
    };
  }, [refreshCheckoutAvailability]);

  useEffect(() => {
    if (!authClient) return;
    const { data } = authClient.auth.onAuthStateChange((_event, current) => {
      const switchedOwner = checkoutOwner.current !== undefined && checkoutOwner.current !== current?.user.id;
      checkoutOwner.current = current?.user.id;
      setSession(current);
      if (!current || (pilotQuotesEnabled && switchedOwner)) {
        heldId.current = null;
        setCheckout({ status: "idle" });
        setAcceptedQuote(undefined);
      }
      if (pilotQuotesEnabled && switchedOwner) {
        locationReads.current++;
        setCoverage(undefined);
        setDeliveryPoint(undefined);
        setAddressLine("");
        setLandmark("");
      }
    });
    return () => data.subscription.unsubscribe();
  }, [authClient]);

  useEffect(() => () => { locationReads.current++; }, []);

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

  const visible = filterCatalogProducts(products, { category, search });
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
    setDeliveryPoint(undefined);
    if (!navigator.geolocation) {
      setCoverage("locationDenied");
      return;
    }

    const client = storefront;
    const read = ++locationReads.current;
    setCoverage("locating");
    navigator.geolocation.getCurrentPosition(async (position) => {
      if (read !== locationReads.current) return;
      if (pilotQuotesEnabled && !hasPreciseLocation(position)) {
        setCoverage("preciseLocation");
        return;
      }
      try {
        const { latitude, longitude } = position.coords;
        const allowed = await client.checkServiceability(latitude, longitude);
        if (read !== locationReads.current) return;
        setDeliveryPoint(allowed ? { latitude, longitude } : undefined);
        setCoverage(allowed ? "available" : "unavailable");
      } catch {
        if (read === locationReads.current) setCoverage("coverageError");
      }
    }, (error) => {
      if (read === locationReads.current) setCoverage(error.code === 1 ? "locationDenied" : "coverageError");
    }, pilotQuotesEnabled ? { enableHighAccuracy: true, maximumAge: 0, timeout: 10_000 } : { timeout: 10_000 });
  }

  async function reserveBasket() {
    if (!storefront || !session || checkoutInFlight.current || !deliveryPoint || !lines.length ||
        (checkout.status !== "idle" && checkout.status !== "retry") ||
        (checkoutOpen === false && checkout.status !== "retry") ||
        (pilotQuotesEnabled && (checkoutOwner.current !== session.user.id || (!deliveryAddress && checkout.status !== "retry")))) return;

    const request: HoldRequest = checkout.status === "retry" ? checkout.request : {
      ...deliveryPoint,
      requestId: crypto.randomUUID(),
      items: lines.map(({ id }) => ({ productId: id, quantity: basket[id] })),
      ...(deliveryAddress === null ? {} : { deliveryAddress })
    };
    checkoutInFlight.current = true;
    setCheckout({ status: "checking", request });
    try {
      const hold = "deliveryAddress" in request
        ? await storefront.reserveCheckoutWithAddress(request, session.access_token)
        : await storefront.reserveCheckout(request, session.access_token);
      setCheckout((current) => current.status === "checking" && current.request.requestId === request.requestId
        ? { status: "held", reservation: hold }
        : current);
    } catch (error) {
      const code = error instanceof CheckoutError ? error.code : "unknown";
      if (isZooGetStaging && code === "checkout_closed") {
        setCheckoutAvailability({ status: "closed", opensAt: null });
        void refreshCheckoutAvailability();
      }
      setCheckout((current) => {
        if (current.status !== "checking" || current.request.requestId !== request.requestId) return current;
        return code === "unknown" ? { status: "retry", request } : { status: "idle", error: code };
      });
    } finally {
      checkoutInFlight.current = false;
    }
  }

  async function releaseBasket() {
    if (!storefront || !session || checkout.status !== "held" || checkoutInFlight.current ||
        (pilotQuotesEnabled && checkoutOwner.current !== session.user.id)) return;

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

  function lockCheckoutOperation() {
    if (checkoutInFlight.current) return undefined;
    checkoutInFlight.current = true;
    setCheckoutWorking(true);
    return () => {
      checkoutInFlight.current = false;
      setCheckoutWorking(false);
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

  function onPilotPaymentConfirmed(scope: PilotCheckoutPaymentScope) {
    if (!session || checkoutOwner.current !== session.user.id) return;
    if (heldId.current === scope.reservationId && payableQuote?.quoteId === scope.quoteId &&
        payableQuote.reservationId === scope.reservationId && payableQuote.payablePaise === scope.payablePaise) {
      heldId.current = null;
      setBasket({});
      setCheckout(current => current.status === "held" && current.reservation.id === scope.reservationId
        ? { status: "idle" } : current);
    }
    setOrderRevision(current => current + 1);
  }

  return <>
    <header className="topbar">
      <div className="shell nav-inner">
        <Brand />
        <div className="nav-actions">
          <button className="quiet language" lang={language === "en" ? "ta" : "en"}
            onClick={() => setLanguage(language === "en" ? "ta" : "en")}>{language === "en" ? "தமிழ்" : "English"}</button>
          {authClient && <Account labels={labels} client={authClient} signedIn={Boolean(session)} checkoutLocked={checkoutLocked}
            stagingEmail={allowCustomerEmail ? labels.stagingCustomerEmail : undefined}
            settings={stagingAccountDeletionConfig || paidDeletionAvailable ? {
              title: labels.accountSettings.title,
              deleteLabel: paidDeletionAvailable ? labels.accountSettings.requestDeletion : labels.accountSettings.deleteLabel,
              deleteHref: language === "ta" ? "/account/delete#ta" : "/account/delete", openDeleteInNewTab: paidDeletionAvailable
            } : undefined} />}
          {storefront && session && <OrderHistory key={session.user.id} language={language} getOrders={getOrders}
            getDeliveryPin={getDeliveryPin} orderRevision={orderRevision}
            aftercare={orderAftercareEnabled ? { getReceipt, openSupport } : undefined}
            pilotCancellation={pilotCancellationEnabled ? {
              cancel: orderId => storefront.cancelPilotOrder(orderId, session.access_token),
              status: orderId => storefront.getPilotOrderCancellationStatus(orderId, session.access_token)
            } : undefined} />}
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
          {coverage && <p className="coverage" role="status">
            {coverage === "preciseLocation" ? labels.pilotAddress.preciseLocation : labels[coverage]}
          </p>}
        </div>
        <div className="hero-image"><Image src="/city-center-market.webp" alt="" fill sizes="(max-width: 710px) 100vw, 50vw" priority /></div>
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
            {visible.map((product) => {
              const name = nameOf(product);
              const label = language === "ta" ? product.labelTa : product.labelEn;
              return <article className="product" key={product.id}>
                <p className={`category ${product.category}`}>{labels[product.category]}</p>
                <h3>{name}</h3>
                <p className="weight">{product.packSize}</p>
                {(product.printedExpiry || product.printedBestBefore) && <dl className="product-lot-dates">
                  {product.expiryKind && product.printedExpiry && <div>
                    <dt>{dates[product.expiryKind]}</dt><dd><time dateTime={product.printedExpiry}>{product.printedExpiry}</time></dd>
                  </div>}
                  {product.printedBestBefore && <div>
                    <dt>{dates.bestBefore}</dt><dd><time dateTime={product.printedBestBefore}>{product.printedBestBefore}</time></dd>
                  </div>}
                </dl>}
                {label && <details className="product-pack-details">
                  <summary aria-label={packCopy.detailsFor(name)}>{packCopy.details}</summary>
                  <p lang={language}>{label}</p>
                </details>}
                <div className="product-bottom">
                  <div className="product-prices">
                    <strong>{formatPrice(product.pricePaise, language)}</strong>
                    {product.printedMrpPaise !== undefined && <p className="product-mrp">
                      {packCopy.printedMrp} {formatPrice(product.printedMrpPaise, language)}
                    </p>}
                  </div>
                  <button className="add" aria-label={`${labels.add} ${name}`} disabled={checkoutLocked || (basket[product.id] ?? 0) >= 99} onClick={() => changeQuantity(product.id, 1)}>{labels.add} <span aria-hidden="true">+</span></button>
                </div>
              </article>;
            })}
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
          {checkoutAvailability && checkoutAvailability.status !== "open" && <div className="checkout-actions">
            <p role="status">{checkoutAvailability.status === "scheduled" ? <>
              {labels.checkoutOpens} <time dateTime={checkoutAvailability.opensAt}>
                {new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
                  timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
                }).format(new Date(checkoutAvailability.opensAt))} IST
              </time>
            </> : closedMessages[checkoutAvailability.status]}</p>
            <button type="button" className="quiet" onClick={() => void refreshCheckoutAvailability()}>{labels.checkCheckoutAvailability}</button>
          </div>}
          {checkout.status === "held" ? <div className="checkout-actions">
            <p role="status">{labels.held} {new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", { hour: "numeric", minute: "2-digit" }).format(new Date(checkout.reservation.expiresAt))}</p>
            <p>{labels.heldNote}</p>
            {pilotQuotesEnabled && addressedReservation && <p className="pilot-held-address">
              <strong>{labels.pilotAddress.title}</strong><br />
              {addressedReservation.deliveryAddress.addressLine}<br />
              {addressedReservation.deliveryAddress.landmark}
            </p>}
            {checkout.release === "error" && <p className="error" role="alert">{labels.releaseError}</p>}
            <button className="quiet" onClick={releaseBasket} disabled={checkout.release === "running" || checkoutWorking}>{checkout.release === "running" ? labels.releasing : labels.release}</button>
          </div> : <>
            {pilotQuotesEnabled && session && deliveryPoint && count > 0 && <fieldset className="pilot-address" disabled={checkoutLocked}>
              <legend>{labels.pilotAddress.title}</legend>
              <label>{labels.pilotAddress.addressLine}
                <input type="text" autoComplete="address-line1" value={addressLine} onChange={(event) => setAddressLine(event.target.value)} />
              </label>
              <label>{labels.pilotAddress.landmark}
                <input type="text" value={landmark} onChange={(event) => setLandmark(event.target.value)} />
              </label>
              {addressLine && landmark && !deliveryAddress && <p className="error" role="alert">{labels.pilotAddress.invalid}</p>}
            </fieldset>}
            {checkoutError && !(checkoutError === "checkout_closed" && checkoutOpen !== undefined) &&
              <p className="error checkout-error" role="alert">{labels.checkoutErrors[checkoutError]}</p>}
            {session && deliveryPoint && count > 0 && (checkoutOpen !== false || checkout.status === "retry") &&
              <button className="primary checkout-button" onClick={reserveBasket} disabled={checkout.status === "checking" || checkoutWorking ||
                (pilotQuotesEnabled && !deliveryAddress && checkout.status !== "retry")}>
              {checkout.status === "checking" ? labels.reserving : checkout.status === "retry" ? labels.retry : labels.reserve}
            </button>}
            {checkoutOpen !== false && configured && count > 0 && (!session || !deliveryPoint) &&
              <p className="basket-note">{labels.reserveHint}</p>}
            {(!configured || (count === 0 && checkoutOpen === undefined)) && <p className="basket-note">{labels.comingSoon}</p>}
          </>}
          {pilotQuotesEnabled && storefront && session && addressedReservation && checkout.status === "held" && !checkout.release &&
            <PilotQuoteReview key={`${session.user.id}:${addressedReservation.id}`} client={storefront} language={language}
              reservation={addressedReservation} accessToken={session.access_token} lockCheckout={lockCheckoutOperation}
              onAccepted={pilotPaymentsEnabled ? (quote) => setAcceptedQuote({ userId: session.user.id, quote }) : undefined}
              isCurrent={() => checkoutOwner.current === session.user.id && heldId.current === addressedReservation.id &&
                Date.now() < Date.parse(addressedReservation.expiresAt)} />}
          {pilotPaymentsEnabled && storefront && url && session && <PilotPayment key={session.user.id}
            client={storefront} projectUrl={url} userId={session.user.id} accessToken={session.access_token} language={language}
            quote={payableQuote} reservationId={reservation?.id}
            operationPending={checkoutWorking || checkout.status === "checking" ||
              (checkout.status === "held" && checkout.release === "running")}
            isOwnerCurrent={() => checkoutOwner.current === session.user.id}
            lockPayment={lockCheckoutOperation} onConfirmed={onPilotPaymentConfirmed} />}
          {sandboxPaymentsEnabled && storefront && session && <SandboxPayment key={session.user.id} reservation={reservation}
            releasePending={checkout.status === "held" && checkout.release === "running"} client={storefront}
            accessToken={session.access_token} labels={labels} lockPayment={lockCheckoutOperation} onConfirmed={onPaymentConfirmed} />}
        </aside>
      </div>
    </main>
  </>;
}
