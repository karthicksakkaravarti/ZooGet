"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import { useEffect, useRef, useState, type FormEvent } from "react";
import {
  isInventoryLotDateReference, isPrintedLotDate, lotDateCopy, ProductRecallError, type createStorefrontClient,
  type InventoryLot, type InventoryLotQuarantine, type InventoryLotReceipt, type Language, type RecallOrders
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
    datesTitle: "Verified lot dates",
    datesHelp: "Copy the dates from this lot’s packaging. Use YYYY-MM-DD or YYYY-MM. Include the approved sell-through date and an internal evidence reference when recording dates.",
    expiryKind: "Printed date type", noExpiryKind: "Choose the printed date type", expiryDate: "Printed expiry or use-by date",
    sellThrough: "Approved sell-through date", evidence: "Lot date evidence reference", dateStatus: "Lot date status",
    dateStatuses: {
      untracked: "No dates recorded", verified: "Dates verified", cutoff_passed: "Sell-through cutoff passed",
      missing_dates: "Required dates missing", quarantined: "Quarantined after sell-through cutoff"
    },
    reviewQuarantine: "Review cutoff quarantine", quarantine: "Record cutoff quarantine", retry: "Retry same update",
    quarantineHelp: "Set the remaining units aside and count them. Enter zero if no units remain. ZooGet will remove the recorded stock from sale and keep the lot history.",
    counted: "Counted units set aside", recorded: "Recorded stock removed", quarantineReference: "Quarantine reference",
    quarantineNotice: "Cutoff quarantine recorded.",
    errors: {
      forbidden: "This account cannot make this lot update.",
      invalid_request: "Check the product, lot code, and other required details.",
      request_conflict: "This lot has a different saved update. Refresh and check the lot details.",
      stale_transition: "This order or lot has changed. Refresh and review its latest status.",
      lot_not_eligible: "This product cannot receive a lot in its current stock state.",
      lot_mismatch: "The lot code does not match this order. Check the product label and try again.",
      lot_confirmation_required: "Confirm the picked lot code before packing.",
      product_recall_hold: "Fulfillment is paused for a product recall.",
      lot_date_hold: copy.en.fulfillment.errors.lot_date_hold,
      stock_discrepancy_open: "Resolve the stock shortage before confirming the picked lot.",
      invalid_inventory_lot_dates: "Check the printed dates, approved sell-through date, and internal evidence reference.",
      lot_dates_required: "This product requires verified lot dates before receipt.",
      lot_outside_sale_through: "The approved sell-through date has already passed.",
      lot_dates_unavailable: "Verified lot date updates are unavailable for this deployment.",
      lot_date_not_expired: "The approved sell-through cutoff has not passed. Refresh for current status.",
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
    datesTitle: "சரிபார்த்த தொகுதித் தேதிகள்",
    datesHelp: "இந்தத் தொகுதியின் பொதியிலுள்ள தேதிகளை YYYY-MM-DD அல்லது YYYY-MM வடிவத்தில் உள்ளிடவும். தேதிகளைப் பதிவிடும்போது அங்கீகரிக்கப்பட்ட விற்பனைக் கடைசித் தேதியையும் உள் ஆதாரக் குறியீட்டையும் சேர்க்கவும்.",
    expiryKind: "அச்சிடப்பட்ட தேதியின் வகை", noExpiryKind: "அச்சிடப்பட்ட தேதியின் வகையைத் தேர்ந்தெடுக்கவும்",
    expiryDate: "அச்சிடப்பட்ட காலாவதி அல்லது பயன்பாட்டுக் கடைசித் தேதி",
    sellThrough: "அங்கீகரிக்கப்பட்ட விற்பனைக் கடைசித் தேதி", evidence: "தொகுதித் தேதிக்கான ஆதாரக் குறியீடு",
    dateStatus: "தொகுதித் தேதியின் நிலை",
    dateStatuses: {
      untracked: "தேதிகள் பதிவாகவில்லை", verified: "தேதிகள் சரிபார்க்கப்பட்டன", cutoff_passed: "விற்பனைக் கடைசித் தேதி கடந்துவிட்டது",
      missing_dates: "தேவையான தேதிகள் இல்லை", quarantined: "விற்பனைக் கடைசித் தேதி கடந்ததால் தனிமைப்படுத்தப்பட்டது"
    },
    reviewQuarantine: "தொகுதியைத் தனிமைப்படுத்த ஆய்வு செய்", quarantine: "தனிமைப்படுத்தலைப் பதிவுசெய்",
    retry: "அதே புதுப்பிப்பை மீண்டும் முயலுங்கள்",
    quarantineHelp: "மீதமுள்ள அலகுகளைத் தனியாக வைத்து எண்ணவும். அலகுகள் மீதமில்லை என்றால் பூஜ்ஜியத்தை உள்ளிடவும். ZooGet பதிவிலுள்ள இருப்பை விற்பனையிலிருந்து நீக்கி, தொகுதி வரலாற்றை வைத்திருக்கும்.",
    counted: "தனியாக வைத்த அலகுகளின் எண்ணிக்கை", recorded: "பதிவிலிருந்து நீக்கப்பட்ட இருப்பு",
    quarantineReference: "தனிமைப்படுத்தல் ஆதாரக் குறியீடு", quarantineNotice: "தொகுதி தனிமைப்படுத்தல் பதிவானது.",
    errors: {
      forbidden: "இந்தக் கணக்கிற்கு தொகுதியைப் புதுப்பிக்க அனுமதி இல்லை.",
      invalid_request: "பொருள், தொகுதிக் குறியீடு மற்றும் தேவையான தகவல்களைச் சரிபார்க்கவும்.",
      request_conflict: "இந்தத் தொகுதிக்கு வேறு புதுப்பிப்பு சேமிக்கப்பட்டுள்ளது. புதுப்பித்துத் தொகுதி விவரங்களைச் சரிபார்க்கவும்.",
      stale_transition: "இந்த ஆர்டர் அல்லது தொகுதி மாறிவிட்டது. புதுப்பித்துச் சமீபத்திய நிலையைப் பார்க்கவும்.",
      lot_not_eligible: "தற்போதைய இருப்பு நிலையில் இந்தப் பொருளுக்குத் தொகுதியைப் பெற முடியாது.",
      lot_mismatch: "தொகுதிக் குறியீடு இந்த ஆர்டருடன் பொருந்தவில்லை. பொருளின் லேபிளைச் சரிபார்த்து மீண்டும் முயலவும்.",
      lot_confirmation_required: "பொதி செய்வதற்கு முன் எடுத்த தொகுதியின் குறியீட்டை உறுதிசெய்யவும்.",
      product_recall_hold: "பொருள் திரும்பப்பெறல் காரணமாக ஆர்டர் நிறைவேற்றம் நிறுத்தப்பட்டுள்ளது.",
      lot_date_hold: copy.ta.fulfillment.errors.lot_date_hold,
      stock_discrepancy_open: "எடுத்த தொகுதியை உறுதிசெய்யும் முன் இருப்புக் குறைவைச் சரிசெய்யவும்.",
      invalid_inventory_lot_dates: "அச்சிடப்பட்ட தேதிகள், அங்கீகரிக்கப்பட்ட விற்பனைக் கடைசித் தேதி மற்றும் உள் ஆதாரக் குறியீட்டைச் சரிபார்க்கவும்.",
      lot_dates_required: "இந்தப் பொருளைப் பெறுவதற்கு முன் தொகுதித் தேதிகளைச் சரிபார்த்துப் பதிவிடவும்.",
      lot_outside_sale_through: "அங்கீகரிக்கப்பட்ட விற்பனைக் கடைசித் தேதி கடந்துவிட்டது.",
      lot_dates_unavailable: "இந்தச் சூழலில் சரிபார்த்த தொகுதித் தேதிகளைப் புதுப்பிக்க முடியாது.",
      lot_date_not_expired: "அங்கீகரிக்கப்பட்ட விற்பனைக் கடைசித் தேதி இன்னும் கடக்கவில்லை. தற்போதைய நிலையைப் பார்க்கப் புதுப்பிக்கவும்.",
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

function ReceiveLotForm({ products, language, busy, retry, onReceive, onClose }: {
  products: AdminProduct[];
  language: Language;
  busy: boolean;
  retry?: InventoryLotReceipt;
  onReceive: (request: InventoryLotReceipt) => void;
  onClose: () => void;
}) {
  const labels = productRecallCopy[language];
  const dates = lotDateCopy[language];
  const locked = busy || retry !== undefined;
  const [invalid, setInvalid] = useState<"invalid_request" | "invalid_inventory_lot_dates">();
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy) return;
    if (retry) {
      onReceive(retry);
      return;
    }
    const form = new FormData(event.currentTarget);
    const productId = String(form.get("productId") ?? "");
    const lotCode = String(form.get("lotCode") ?? "").trim();
    const supplier = String(form.get("supplier") ?? "").trim();
    const units = stockFromInput(String(form.get("units") ?? ""));
    if (!products.some(product => product.id === productId) || !lotCode || !supplier || units === null || units <= 0) {
      setInvalid("invalid_request");
      return;
    }
    const kind = form.get("expiryKind");
    const expiryKind = kind === "expiry" || kind === "use_by" ? kind : null;
    const printedExpiry = String(form.get("printedExpiry") ?? "").trim();
    const printedBestBefore = String(form.get("printedBestBefore") ?? "").trim();
    const sellThroughOn = String(form.get("sellThroughOn") ?? "");
    const dateEvidenceReference = String(form.get("dateEvidenceReference") ?? "").replace(/^ +| +$/g, "");
    if (expiryKind || printedExpiry || printedBestBefore || sellThroughOn || dateEvidenceReference) {
      if (Boolean(expiryKind) !== Boolean(printedExpiry) || !(printedExpiry || printedBestBefore) ||
          (printedExpiry && !isPrintedLotDate(printedExpiry)) || (printedBestBefore && !isPrintedLotDate(printedBestBefore)) ||
          !isPrintedLotDate(sellThroughOn) || sellThroughOn.length !== 10 || !isInventoryLotDateReference(dateEvidenceReference)) {
        setInvalid("invalid_inventory_lot_dates");
        return;
      }
    }
    setInvalid(undefined);
    onReceive({ productId, lotCode, supplier, units, expiryKind, printedExpiry: printedExpiry || null,
      printedBestBefore: printedBestBefore || null, sellThroughOn: sellThroughOn || null,
      dateEvidenceReference: dateEvidenceReference || null });
  }
  return <form className="operation-form" onSubmit={submit}>
    <label>{labels.product}
      <select name="productId" defaultValue="" required disabled={locked}>
        <option value="">{labels.chooseProduct}</option>
        {products.map(product => <option key={product.id} value={product.id}>
          {language === "ta" ? product.name_ta : product.name_en} · {product.slug}
        </option>)}
      </select>
    </label>
    <label>{labels.lotCode}
      <input name="lotCode" required maxLength={40} autoComplete="off" spellCheck={false} disabled={locked} />
    </label>
    <label>{labels.supplier}
      <input name="supplier" required maxLength={120} autoComplete="off" disabled={locked} />
    </label>
    <label>{labels.received}
      <input name="units" required type="number" inputMode="numeric" min="1" max="2147483647" step="1" disabled={locked} />
    </label>
    <fieldset className="operation-lot-dates" disabled={locked}>
      <legend>{labels.datesTitle}</legend>
      <p>{labels.datesHelp}</p>
      <label>{labels.expiryKind}
        <select name="expiryKind" defaultValue="">
          <option value="">{labels.noExpiryKind}</option>
          <option value="expiry">{dates.expiry}</option>
          <option value="use_by">{dates.use_by}</option>
        </select>
      </label>
      <label>{labels.expiryDate}
        <input name="printedExpiry" maxLength={10} placeholder="YYYY-MM-DD" autoComplete="off" spellCheck={false} />
      </label>
      <label>{dates.bestBefore}
        <input name="printedBestBefore" maxLength={10} placeholder="YYYY-MM" autoComplete="off" spellCheck={false} />
      </label>
      <label>{labels.sellThrough}
        <input name="sellThroughOn" type="date" />
      </label>
      <label>{labels.evidence}
        <input name="dateEvidenceReference" maxLength={120} autoComplete="off" spellCheck={false} />
      </label>
    </fieldset>
    <button type="submit" className="primary" disabled={busy}>{retry ? labels.retry : labels.receive}</button>
    <button type="button" className="quiet" disabled={busy} onClick={onClose}>{labels.back}</button>
    {invalid && <p role="alert" className="error">{labels.errors[invalid]}</p>}
  </form>;
}

function QuarantineLotForm({ lotId, language, busy, retry, onSubmit, onClose }: {
  lotId: string;
  language: Language;
  busy: boolean;
  retry?: InventoryLotQuarantine;
  onSubmit: (request: InventoryLotQuarantine) => void;
  onClose: () => void;
}) {
  const labels = productRecallCopy[language];
  const locked = busy || retry !== undefined;
  const [invalid, setInvalid] = useState(false);
  return <form className="operation-form" onSubmit={event => {
    event.preventDefault();
    if (busy) return;
    if (retry) {
      onSubmit(retry);
      return;
    }
    const form = new FormData(event.currentTarget);
    const countedUnits = stockFromInput(String(form.get("countedUnits") ?? ""));
    const reference = String(form.get("reference") ?? "").replace(/^ +| +$/g, "");
    if (countedUnits === null || !isInventoryLotDateReference(reference)) {
      setInvalid(true);
      return;
    }
    setInvalid(false);
    onSubmit({ lotId, countedUnits, reference });
  }}>
    <p>{labels.quarantineHelp}</p>
    <label>{labels.counted}
      <input name="countedUnits" required type="number" inputMode="numeric" min="0" max="2147483647"
        step="1" disabled={locked} />
    </label>
    <label>{labels.quarantineReference}
      <input name="reference" required maxLength={120} autoComplete="off" spellCheck={false} disabled={locked} />
    </label>
    <button type="submit" className="primary" disabled={busy}>{retry ? labels.retry : labels.quarantine}</button>
    <button type="button" className="quiet" disabled={busy} onClick={onClose}>{labels.back}</button>
    {invalid && <p role="alert" className="error">{labels.errors.invalid_request}</p>}
  </form>;
}

type LotUpdate = { kind: "receive"; request: InventoryLotReceipt }
  | { kind: "quarantine"; request: InventoryLotQuarantine }
  | { kind: "recall"; request: { lotId: string; reason: string } };

export function ProductRecalls({ storefront, accessToken, client, hubSlug, language }: {
  storefront: Storefront;
  accessToken: string;
  client: SupabaseClient;
  hubSlug: string;
  language: Language;
}) {
  const labels = productRecallCopy[language];
  const dates = lotDateCopy[language];
  const [lots, setLots] = useState<InventoryLot[] | null | false>(null);
  const [catalog, setCatalog] = useState<AdminProduct[] | null | false>(null);
  const [revision, setRevision] = useState(0);
  const [receiving, setReceiving] = useState(false);
  const [review, setReview] = useState<string>();
  const [quarantine, setQuarantine] = useState<string>();
  const [affected, setAffected] = useState<string>();
  const [notice, setNotice] = useState<"receivedNotice" | "recalledNotice" | "quarantineNotice">();
  const [error, setError] = useState<{ lotId?: string; code: ProductRecallError["code"] }>();
  const [retry, setRetry] = useState<LotUpdate>();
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
    setQuarantine(undefined);
    setRetry(undefined);
    setAffected(undefined);
    setError(undefined);
    setNotice(undefined);
    setRevision(value => value + 1);
  }

  async function save(update: LotUpdate) {
    if (sending.current) return;
    sending.current = true;
    setBusy(true);
    setError(undefined);
    setNotice(undefined);
    try {
      const saved = update.kind === "receive" ? await storefront.receiveInventoryLot(update.request, accessToken)
        : update.kind === "quarantine" ? await storefront.quarantineInventoryLot(update.request, accessToken)
        : await storefront.startProductRecall(update.request.lotId, update.request.reason, accessToken);
      setLots(current => current ? [
        { ...current.find(lot => lot.lotId === saved.lotId), ...saved },
        ...current.filter(lot => lot.lotId !== saved.lotId)
      ] : current);
      setReceiving(false);
      setReview(undefined);
      setQuarantine(undefined);
      setRetry(undefined);
      setNotice(update.kind === "receive" ? "receivedNotice" : update.kind === "quarantine" ? "quarantineNotice" : "recalledNotice");
      setRevision(value => value + 1);
    } catch (failure) {
      const code = failure instanceof ProductRecallError ? failure.code : "unknown";
      setError({ lotId: update.kind === "receive" ? undefined : update.request.lotId, code });
      setRetry(code === "unknown" && update.kind !== "recall" ? update : undefined);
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
        setQuarantine(undefined);
        setRetry(undefined);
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
      retry={retry?.kind === "receive" ? retry.request : undefined} onReceive={request => void save({ kind: "receive", request })}
      onClose={() => { setReceiving(false); setError(undefined); setRetry(undefined); }} />}
    {lots && (lots.length === 0 ? <p>{labels.empty}</p> : <ul className="operation-list">{lots.map(lot => {
      const product = catalog ? catalog.find(item => item.id === lot.productId) : undefined;
      const productName = product ? (language === "ta" ? product.name_ta : product.name_en) : lot.productName;
      const storefrontEnabled = lot.storefrontEnabled && lot.dateStatus !== "cutoff_passed" && lot.dateStatus !== "missing_dates";
      const status = lot.recallId ? labels.recalled : lot.active ? (storefrontEnabled ? labels.active : labels.salesPaused) : labels.inactive;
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
          </> : lot.active && <div><dt>{storefrontEnabled ? labels.available : labels.stockOnHand}</dt><dd>{lot.availableUnits}</dd></div>}
          {lot.dateStatus && <div><dt>{labels.dateStatus}</dt><dd>{labels.dateStatuses[lot.dateStatus]}</dd></div>}
          {lot.expiryKind && lot.printedExpiry && <div>
            <dt>{dates[lot.expiryKind]}</dt><dd><time dateTime={lot.printedExpiry}>{lot.printedExpiry}</time></dd>
          </div>}
          {lot.printedBestBefore && <div>
            <dt>{dates.bestBefore}</dt><dd><time dateTime={lot.printedBestBefore}>{lot.printedBestBefore}</time></dd>
          </div>}
          {lot.sellThroughOn && <div>
            <dt>{labels.sellThrough}</dt><dd><time dateTime={lot.sellThroughOn}>{lot.sellThroughOn}</time></dd>
          </div>}
          {lot.dateEvidenceReference && <div><dt>{labels.evidence}</dt><dd>{lot.dateEvidenceReference}</dd></div>}
          {lot.dateStatus === "quarantined" && <>
            <div><dt>{labels.counted}</dt><dd>{lot.dateQuarantinedUnits}</dd></div>
            <div><dt>{labels.recorded}</dt><dd>{lot.dateQuarantineRecordedUnits}</dd></div>
            <div><dt>{labels.quarantineReference}</dt><dd>{lot.dateQuarantineReference}</dd></div>
          </>}
        </dl>
        {error?.lotId === lot.lotId && <p className="error" role="alert">{labels.errors[error.code]}</p>}
        {review === lot.lotId ? <form className="operation-form" onSubmit={event => {
          event.preventDefault();
          const reason = String(new FormData(event.currentTarget).get("reason") ?? "").trim();
          if (busy) return;
          if (reason.length < 3) setError({ lotId: lot.lotId, code: "invalid_request" });
          else void save({ kind: "recall", request: { lotId: lot.lotId, reason } });
        }}>
          <p>{lot.active ? labels.confirmation : labels.confirmPrevious}</p>
          <label>{labels.reason}<input name="reason" required minLength={3} maxLength={240} disabled={busy} /></label>
          <button type="submit" className="primary" disabled={busy}>{labels.recall}</button>
          <button type="button" className="quiet" disabled={busy} onClick={() => { setReview(undefined); setError(undefined); }}>
            {labels.back}
          </button>
        </form> : !lot.recallId && quarantine !== lot.lotId && <div className="operation-actions">
          {lot.active && lot.dateStatus === "cutoff_passed" && <button type="button" className="quiet" disabled={busy} onClick={() => {
            setQuarantine(lot.lotId);
            setReview(undefined);
            setReceiving(false);
            setRetry(undefined);
            setError(undefined);
            setNotice(undefined);
          }}>{labels.reviewQuarantine}</button>}
          <button type="button" className="quiet" disabled={busy} onClick={() => {
            setReview(lot.lotId);
            setReceiving(false);
            setQuarantine(undefined);
            setRetry(undefined);
            setError(undefined);
            setNotice(undefined);
          }}>{labels.review}</button>
        </div>}
        {quarantine === lot.lotId && <QuarantineLotForm key={lot.lotId} lotId={lot.lotId} language={language} busy={busy}
          retry={retry?.kind === "quarantine" ? retry.request : undefined}
          onSubmit={request => void save({ kind: "quarantine", request })}
          onClose={() => { setQuarantine(undefined); setError(undefined); setRetry(undefined); }} />}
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
