"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import { useEffect, useRef, useState, type FormEvent } from "react";
import {
  ProductRecallError, type createStorefrontClient, type InventoryLot, type InventoryLotReceipt, type Language, type RecallOrders
} from "@zooget/core";
import { stockFromInput, type AdminProduct } from "./admin-model";
import { copy } from "./copy";

export const productRecallCopy = {
  en: {
    title: "Product recalls", refresh: "Refresh", loading: "Loading stock lots…",
    loadError: "Stock lots could not be loaded.", catalogError: "The catalog could not be checked for eligible products.",
    empty: "No stock lots have been received.",
    receiveOpen: "Receive stock lot", receive: "Receive lot", product: "Product", chooseProduct: "Choose a product",
    noneEligible: "Create or select a hidden product with zero stock in Catalog before receiving a lot.",
    lotCode: "Lot code", supplier: "Supplier", received: "Units received", available: "Stock available",
    back: "Back", saving: "Saving lot update…", receivedNotice: "Stock lot received.",
    active: "Active lot", inactive: "Previous lot", recalled: "Recalled", quarantined: "Units quarantined",
    salesPaused: "Sales paused", stockOnHand: "Stock on hand",
    review: "Review recall", reason: "Recall reason", recall: "Quarantine and pause sales",
    confirmation: "Set these units aside before confirming. ZooGet will pause this product and hold fulfillment of affected orders.",
    confirmPrevious: "Verify the recalled lot code. ZooGet will pause this product and hold fulfillment of affected orders.",
    recalledNotice: "Product sales paused and the lot marked for quarantine.",
    orders: "Affected orders", viewOrders: "View affected orders", hideOrders: "Hide affected orders",
    ordersLoading: "Loading affected orders…", ordersError: "Affected orders could not be loaded.", more: "Load more orders",
    noOrders: "This lot has no linked orders.", cancelled: "Cancelled", verified: "Lot verified at pick", unverified: "Lot unverified",
    orderCount: (shown: number, total: number) => `Showing ${shown} of ${total} linked orders`,
    unverifiedCount: (count: number) => `${count} older orders have no recorded lot. Review them separately.`,
    codeOnPackage: "Lot code on package", confirmPick: "Confirm picked lot", pickSaved: "Picked lot confirmed.",
    hold: "Fulfillment paused for a product recall.",
    errors: {
      forbidden: "This account cannot make this lot update.",
      invalid_request: "Check the product, lot code, and other required details.",
      request_conflict: "This lot has a different saved update. Refresh and check the lot details.",
      stale_transition: "This order or lot has changed. Refresh and review its latest status.",
      lot_not_eligible: "This product cannot receive a lot in its current stock state.",
      lot_mismatch: "The lot code does not match this order. Check the product label and try again.",
      lot_confirmation_required: "Confirm the picked lot code before packing.",
      product_recall_hold: "Fulfillment is paused for a product recall.",
      stock_discrepancy_open: "Resolve the stock shortage before confirming the picked lot.",
      wrong_environment: "Lot and recall updates are unavailable for this deployment.",
      unknown: "ZooGet couldn’t confirm the update. Retry the same details."
    }
  },
  ta: {
    title: "பொருள் திரும்பப்பெறல்", refresh: "புதுப்பிக்கவும்", loading: "இருப்புத் தொகுதிகள் ஏற்றப்படுகின்றன…",
    loadError: "இருப்புத் தொகுதிகளை ஏற்ற முடியவில்லை.", catalogError: "தகுதியான பொருட்களைப் பட்டியலில் சரிபார்க்க முடியவில்லை.",
    empty: "இருப்புத் தொகுதிகள் எதுவும் பெறப்படவில்லை.",
    receiveOpen: "இருப்புத் தொகுதியைப் பெறு", receive: "தொகுதியைப் பெறு", product: "பொருள்", chooseProduct: "பொருளைத் தேர்ந்தெடுக்கவும்",
    noneEligible: "தொகுதியைப் பெறுவதற்கு முன், இருப்பு இல்லாத மறைக்கப்பட்ட பொருளைப் பொருள் பட்டியலில் உருவாக்கவும் அல்லது தேர்வு செய்யவும்.",
    lotCode: "தொகுதிக் குறியீடு", supplier: "வழங்குநர்", received: "பெறப்பட்ட அலகுகள்", available: "கிடைக்கும் இருப்பு",
    back: "பின்செல்", saving: "தொகுதிப் புதுப்பிப்பு சேமிக்கப்படுகிறது…", receivedNotice: "இருப்புத் தொகுதி பெறப்பட்டது.",
    active: "செயலில் உள்ள தொகுதி", inactive: "முந்தைய தொகுதி", recalled: "திரும்பப் பெறப்பட்டது", quarantined: "தனிமைப்படுத்தப்பட்ட அலகுகள்",
    salesPaused: "விற்பனை நிறுத்தப்பட்டுள்ளது", stockOnHand: "கையிருப்பு",
    review: "திரும்பப்பெறலை ஆய்வு செய்", reason: "திரும்பப்பெறலுக்கான காரணம்", recall: "தனிமைப்படுத்தி விற்பனையை நிறுத்து",
    confirmation: "உறுதிசெய்வதற்கு முன் இந்த அலகுகளைத் தனியாக வைக்கவும். ZooGet இந்தப் பொருளின் விற்பனையையும் பாதிக்கப்பட்ட ஆர்டர்களின் நிறைவேற்றத்தையும் நிறுத்தும்.",
    confirmPrevious: "திரும்பப் பெறும் தொகுதியின் குறியீட்டைச் சரிபார்க்கவும். ZooGet இந்தப் பொருளின் விற்பனையையும் பாதிக்கப்பட்ட ஆர்டர்களின் நிறைவேற்றத்தையும் நிறுத்தும்.",
    recalledNotice: "விற்பனை நிறுத்தப்பட்டு, தொகுதி தனிமைப்படுத்தப் பதிவானது.",
    orders: "பாதிக்கப்பட்ட ஆர்டர்கள்", viewOrders: "பாதிக்கப்பட்ட ஆர்டர்களைப் பார்", hideOrders: "பாதிக்கப்பட்ட ஆர்டர்களை மறை",
    ordersLoading: "பாதிக்கப்பட்ட ஆர்டர்கள் ஏற்றப்படுகின்றன…", ordersError: "பாதிக்கப்பட்ட ஆர்டர்களை ஏற்ற முடியவில்லை.",
    more: "மேலும் ஆர்டர்களை ஏற்று", noOrders: "இந்தத் தொகுதியுடன் ஆர்டர்கள் இணைக்கப்படவில்லை.", cancelled: "ரத்து செய்யப்பட்டது",
    verified: "பொருள் எடுக்கும்போது தொகுதி சரிபார்க்கப்பட்டது", unverified: "தொகுதி சரிபார்க்கப்படவில்லை",
    orderCount: (shown: number, total: number) => `இணைக்கப்பட்ட ${total} ஆர்டர்களில் ${shown} காட்டப்படுகின்றன`,
    unverifiedCount: (count: number) => `${count} பழைய ஆர்டர்களுக்குத் தொகுதிப் பதிவு இல்லை. அவற்றைத் தனியாக ஆய்வு செய்யவும்.`,
    codeOnPackage: "பொட்டலத்தில் உள்ள தொகுதிக் குறியீடு", confirmPick: "எடுத்த தொகுதியை உறுதிசெய்", pickSaved: "எடுத்த தொகுதி உறுதிசெய்யப்பட்டது.",
    hold: "பொருள் திரும்பப்பெறல் காரணமாக ஆர்டர் நிறைவேற்றம் நிறுத்தப்பட்டுள்ளது.",
    errors: {
      forbidden: "இந்தக் கணக்கிற்கு தொகுதியைப் புதுப்பிக்க அனுமதி இல்லை.",
      invalid_request: "பொருள், தொகுதிக் குறியீடு மற்றும் தேவையான தகவல்களைச் சரிபார்க்கவும்.",
      request_conflict: "இந்தத் தொகுதிக்கு வேறு புதுப்பிப்பு சேமிக்கப்பட்டுள்ளது. புதுப்பித்துத் தொகுதி விவரங்களைச் சரிபார்க்கவும்.",
      stale_transition: "இந்த ஆர்டர் அல்லது தொகுதி மாறிவிட்டது. புதுப்பித்துச் சமீபத்திய நிலையைப் பார்க்கவும்.",
      lot_not_eligible: "தற்போதைய இருப்பு நிலையில் இந்தப் பொருளுக்குத் தொகுதியைப் பெற முடியாது.",
      lot_mismatch: "தொகுதிக் குறியீடு இந்த ஆர்டருடன் பொருந்தவில்லை. பொருளின் லேபிளைச் சரிபார்த்து மீண்டும் முயலவும்.",
      lot_confirmation_required: "பொதி செய்வதற்கு முன் எடுத்த தொகுதியின் குறியீட்டை உறுதிசெய்யவும்.",
      product_recall_hold: "பொருள் திரும்பப்பெறல் காரணமாக ஆர்டர் நிறைவேற்றம் நிறுத்தப்பட்டுள்ளது.",
      stock_discrepancy_open: "எடுத்த தொகுதியை உறுதிசெய்யும் முன் இருப்புக் குறைவைச் சரிசெய்யவும்.",
      wrong_environment: "இந்தச் சூழலில் தொகுதி மற்றும் திரும்பப்பெறல் பதிவுகளைப் புதுப்பிக்க முடியாது.",
      unknown: "புதுப்பிப்பை உறுதிசெய்ய முடியவில்லை. அதே விவரங்களுடன் மீண்டும் முயலுங்கள்."
    }
  }
};

type Storefront = ReturnType<typeof createStorefrontClient>;
export function ConfirmPickedLot({ productName, productId, quantity, language, blocked, onConfirm }: {
  productName: string;
  productId: string;
  quantity: number;
  language: Language;
  blocked: boolean;
  onConfirm: (productId: string, lotCode: string) => void;
}) {
  const labels = productRecallCopy[language];
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const code = String(new FormData(event.currentTarget).get("lotCode") ?? "").trim();
    if (!blocked) onConfirm(productId, code);
  }
  return <form className="operation-form" onSubmit={submit}>
    <strong>{productName} × {quantity}</strong>
    <label>{labels.codeOnPackage}
      <input name="lotCode" required maxLength={40} autoComplete="off" spellCheck={false} disabled={blocked} />
    </label>
    <button type="submit" className="primary" disabled={blocked}>{labels.confirmPick}</button>
  </form>;
}

function AffectedOrders({ storefront, accessToken, recallId, language }: {
  storefront: Storefront;
  accessToken: string;
  recallId: string;
  language: Language;
}) {
  const labels = productRecallCopy[language];
  const [page, setPage] = useState<RecallOrders>();
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(false);
  const [refresh, setRefresh] = useState(0);
  const fetching = useRef(false);

  useEffect(() => {
    let active = true;
    void storefront.getHubRecallOrders(recallId, 0, accessToken).then(data => {
      if (!active) return;
      setPage(data);
      setLoading(false);
    }, () => {
      if (!active) return;
      setError(true);
      setLoading(false);
    });
    return () => { active = false; };
  }, [storefront, accessToken, recallId, refresh]);

  async function loadMore() {
    if (!page || fetching.current) return;
    fetching.current = true;
    setLoading(true);
    setError(false);
    try {
      const next = await storefront.getHubRecallOrders(recallId, page.orders.length, accessToken);
      setPage({ ...next, orders: [...page.orders, ...next.orders] });
    } catch {
      setError(true);
    } finally {
      fetching.current = false;
      setLoading(false);
    }
  }

  return <section className="operation-card" aria-label={labels.orders} aria-busy={loading}>
    {loading && <p role="status">{labels.ordersLoading}</p>}
    {error && <p className="error" role="alert">{labels.ordersError}</p>}
    {!page && error && <div><button type="button" className="quiet" onClick={() => {
      setError(false);
      setLoading(true);
      setRefresh(value => value + 1);
    }}>{labels.refresh}</button></div>}
    {page && <>
      {page.unverifiedCount > 0 && <p>{labels.unverifiedCount(page.unverifiedCount)}</p>}
      {page.totalCount === 0 ? <p>{labels.noOrders}</p> : <>
        <p>{labels.orderCount(page.orders.length, page.totalCount)}</p>
        <ul className="operation-lines">
          {page.orders.map(order => <li key={order.orderId}>
            <strong className="order-id">#{order.orderId.slice(0, 8).toUpperCase()}</strong>
            <span>{order.status === "cancelled" ? labels.cancelled : copy[language].orderStatus[order.status]} · × {order.quantity}</span>
            <span>{order.pickVerified ? labels.verified : labels.unverified}</span>
          </li>)}
        </ul>
        {page.orders.length < page.totalCount && <div>
          <button type="button" className="quiet" disabled={loading} onClick={() => void loadMore()}>{labels.more}</button>
        </div>}
      </>}
    </>}
  </section>;
}

function ReceiveLotForm({ products, language, busy, onReceive, onClose }: {
  products: AdminProduct[];
  language: Language;
  busy: boolean;
  onReceive: (request: InventoryLotReceipt) => void;
  onClose: () => void;
}) {
  const labels = productRecallCopy[language];
  const [valid, setValid] = useState(true);
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy) return;
    const form = new FormData(event.currentTarget);
    const productId = String(form.get("productId") ?? "");
    const lotCode = String(form.get("lotCode") ?? "").trim();
    const supplier = String(form.get("supplier") ?? "").trim();
    const units = stockFromInput(String(form.get("units") ?? ""));
    if (products.some(product => product.id === productId) && lotCode && supplier && units !== null && units > 0) {
      setValid(true);
      onReceive({ productId, lotCode, supplier, units });
    } else setValid(false);
  }
  return <form className="operation-form" onSubmit={submit}>
    <label>{labels.product}
      <select name="productId" defaultValue="" required disabled={busy}>
        <option value="">{labels.chooseProduct}</option>
        {products.map(product => <option key={product.id} value={product.id}>
          {language === "ta" ? product.name_ta : product.name_en} · {product.slug}
        </option>)}
      </select>
    </label>
    <label>{labels.lotCode}
      <input name="lotCode" required maxLength={40} autoComplete="off" spellCheck={false} disabled={busy} />
    </label>
    <label>{labels.supplier}
      <input name="supplier" required maxLength={120} autoComplete="off" disabled={busy} />
    </label>
    <label>{labels.received}
      <input name="units" required type="number" inputMode="numeric" min="1" max="2147483647" step="1" disabled={busy} />
    </label>
    <button type="submit" className="primary" disabled={busy}>{labels.receive}</button>
    <button type="button" className="quiet" disabled={busy} onClick={onClose}>{labels.back}</button>
    {!valid && <p role="alert" className="error">{labels.errors.invalid_request}</p>}
  </form>;
}

export function ProductRecalls({ storefront, accessToken, client, hubSlug, language }: {
  storefront: Storefront;
  accessToken: string;
  client: SupabaseClient;
  hubSlug: string;
  language: Language;
}) {
  const labels = productRecallCopy[language];
  const [lots, setLots] = useState<InventoryLot[] | null | false>(null);
  const [catalog, setCatalog] = useState<AdminProduct[] | null | false>(null);
  const [revision, setRevision] = useState(0);
  const [receiving, setReceiving] = useState(false);
  const [review, setReview] = useState<string>();
  const [affected, setAffected] = useState<string>();
  const [notice, setNotice] = useState<"receivedNotice" | "recalledNotice">();
  const [error, setError] = useState<{ lotId?: string; code: ProductRecallError["code"] }>();
  const [busy, setBusy] = useState(false);
  const sending = useRef(false);
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  useEffect(() => {
    const controller = new AbortController();
    void storefront.getHubRecallLots(accessToken).then(result => {
      if (!controller.signal.aborted) setLots(result);
    }, () => {
      if (!controller.signal.aborted) setLots(false);
    });
    void (async () => {
      try {
        const { data, error } = await client.rpc("admin_catalog_v1", { p_hub_slug: hubSlug }).abortSignal(controller.signal);
        if (!controller.signal.aborted) setCatalog(!error && Array.isArray(data) ? data as AdminProduct[] : false);
      } catch {
        if (!controller.signal.aborted) setCatalog(false);
      }
    })();
    return () => controller.abort();
  }, [storefront, accessToken, client, hubSlug, revision]);

  function reload() {
    setLots(null);
    setCatalog(null);
    setReceiving(false);
    setReview(undefined);
    setAffected(undefined);
    setError(undefined);
    setNotice(undefined);
    setRevision(value => value + 1);
  }

  async function save(request: InventoryLotReceipt | { lotId: string; reason: string }) {
    if (sending.current) return;
    const isRecall = "lotId" in request;
    sending.current = true;
    setBusy(true);
    setError(undefined);
    setNotice(undefined);
    try {
      const saved = isRecall
        ? await storefront.startProductRecall(request.lotId, request.reason, accessToken)
        : await storefront.receiveInventoryLot(request, accessToken);
      setLots(current => current ? [saved, ...current.filter(lot => lot.lotId !== saved.lotId)] : current);
      setReceiving(false);
      setReview(undefined);
      setNotice(isRecall ? "recalledNotice" : "receivedNotice");
      setRevision(value => value + 1);
    } catch (failure) {
      setError({ lotId: isRecall ? request.lotId : undefined,
        code: failure instanceof ProductRecallError ? failure.code : "unknown" });
    } finally {
      sending.current = false;
      setBusy(false);
    }
  }

  const eligible = catalog && lots ? catalog.filter(product => !product.enabled && product.available_units === 0 &&
    !lots.some(lot => lot.productId === product.id && lot.recallId)) : [];

  return <section className="operation-queue" aria-label={labels.title} aria-busy={lots === null || busy}>
    <div className="operation-actions">
      <button type="button" className="quiet" onClick={reload} disabled={busy || lots === null}>{labels.refresh}</button>
      {eligible.length > 0 && !receiving && <button type="button" className="primary" disabled={busy} onClick={() => {
        setReceiving(true);
        setReview(undefined);
        setError(undefined);
        setNotice(undefined);
      }}>{labels.receiveOpen}</button>}
    </div>
    {notice && <p role="status">{labels[notice]}</p>}
    {busy && <p role="status">{labels.saving}</p>}
    {lots === null && <p role="status">{labels.loading}</p>}
    {lots === false && <p className="error" role="alert">{labels.loadError}</p>}
    {catalog === false && <p className="error" role="alert">{labels.catalogError}</p>}
    {catalog && lots && eligible.length === 0 && <p>{labels.noneEligible}</p>}
    {error && !error.lotId && <p className="error" role="alert">{labels.errors[error.code]}</p>}
    {receiving && <ReceiveLotForm products={eligible} language={language} busy={busy}
      onReceive={request => void save(request)} onClose={() => { setReceiving(false); setError(undefined); }} />}
    {lots && (lots.length === 0 ? <p>{labels.empty}</p> : <ul className="operation-list">{lots.map(lot => {
      const product = catalog ? catalog.find(item => item.id === lot.productId) : undefined;
      const productName = product ? (language === "ta" ? product.name_ta : product.name_en) : lot.productName;
      const status = lot.recallId ? labels.recalled : lot.active
        ? (lot.storefrontEnabled ? labels.active : labels.salesPaused) : labels.inactive;
      const displayedAt = lot.recalledAt ?? lot.receivedAt;
      return <li key={lot.lotId} className="operation-card">
        <div className="operation-card-heading">
          <h2>{productName} <span className="order-id">{lot.lotCode}</span></h2>
          <time dateTime={displayedAt}>{date.format(new Date(displayedAt))}</time>
        </div>
        <strong>{status}</strong>
        <dl className="operation-drop-off">
          <div><dt>{labels.supplier}</dt><dd>{lot.supplier}</dd></div>
          <div><dt>{labels.received}</dt><dd>{lot.receivedUnits}</dd></div>
          {lot.recallId ? <>
            <div><dt>{labels.quarantined}</dt><dd>{lot.quarantinedUnits}</dd></div>
            <div><dt>{labels.reason}</dt><dd>{lot.recallReason}</dd></div>
          </> : lot.active && <div><dt>{lot.storefrontEnabled ? labels.available : labels.stockOnHand}</dt><dd>{lot.availableUnits}</dd></div>}
        </dl>
        {error?.lotId === lot.lotId && <p className="error" role="alert">{labels.errors[error.code]}</p>}
        {review === lot.lotId ? <form className="operation-form" onSubmit={event => {
          event.preventDefault();
          const reason = String(new FormData(event.currentTarget).get("reason") ?? "").trim();
          if (busy) return;
          if (reason.length < 3) setError({ lotId: lot.lotId, code: "invalid_request" });
          else void save({ lotId: lot.lotId, reason });
        }}>
          <p>{lot.active ? labels.confirmation : labels.confirmPrevious}</p>
          <label>{labels.reason}<input name="reason" required minLength={3} maxLength={240} disabled={busy} /></label>
          <button type="submit" className="primary" disabled={busy}>{labels.recall}</button>
          <button type="button" className="quiet" disabled={busy} onClick={() => { setReview(undefined); setError(undefined); }}>
            {labels.back}
          </button>
        </form> : !lot.recallId && <div className="operation-actions">
          <button type="button" className="quiet" disabled={busy} onClick={() => {
            setReview(lot.lotId);
            setReceiving(false);
            setError(undefined);
            setNotice(undefined);
          }}>{labels.review}</button>
        </div>}
        {lot.recallId && <div className="operation-actions">
          <button type="button" className="quiet" aria-expanded={affected === lot.recallId}
            onClick={() => setAffected(affected === lot.recallId ? undefined : lot.recallId ?? undefined)}>
            {affected === lot.recallId ? labels.hideOrders : labels.viewOrders}
          </button>
        </div>}
        {lot.recallId && affected === lot.recallId && <AffectedOrders key={lot.recallId}
          storefront={storefront} accessToken={accessToken} recallId={lot.recallId} language={language} />}
      </li>;
    })}</ul>)}
  </section>;
}
