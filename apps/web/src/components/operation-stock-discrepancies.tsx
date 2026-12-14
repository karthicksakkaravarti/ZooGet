"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import { StockDiscrepancyError, type createStorefrontClient, type FulfillmentOrder, type Language, type StockDiscrepancy } from "@zooget/core";
import { copy } from "./copy";

export const stockDiscrepancyCopy = {
  en: {
    title: "Stock discrepancies",
    report: "Report missing stock", submit: "Report shortage", product: "Item", missing: "Missing units",
    back: "Back", reported: "Shortage reported. Packing is paused.", paused: "Packing paused for a stock discrepancy.",
    refresh: "Refresh", loading: "Loading stock discrepancies…", empty: "No stock discrepancies have been reported.",
    loadError: "Stock discrepancies could not be loaded.", working: "Saving stock correction…",
    review: "Review replacement", resolve: "Confirm replacement and update stock",
    checkCancellation: "Check order cancellation eligibility", caseReference: "Stock case",
    confirmation: "Verify that the replacement units are set aside for this order. ZooGet will deduct them from stock available after checkout holds.",
    pilotConfirmation: "Set aside the replacement units of the same product and pack size for this order. For a tracked product, use its assigned lot and confirm the picked lot again before packing. ZooGet will deduct the replacement units from stock available after checkout holds.",
    before: "Stock before", after: "Stock after",
    statuses: { open: "Open", resolved: "Resolved" },
    errors: {
      forbidden: "This account cannot make this stock update.",
      invalid_request: "Check the item and number of missing units.",
      stale_transition: "The order has changed. Review its latest status.",
      request_conflict: "This report differs from the earlier request. Refresh the queue.",
      discrepancy_already_reported: "A shortage has already been reported for this item.",
      insufficient_stock: "Available stock after checkout holds is below the missing quantity. This discrepancy is still open.",
      stock_discrepancy_open: "Packing is paused until the stock discrepancy is resolved.",
      product_recall_hold: "Fulfillment is paused for a product recall.",
      lot_date_hold: copy.en.fulfillment.errors.lot_date_hold,
      wrong_environment: "Stock discrepancy updates are unavailable for this deployment.",
      unknown: "ZooGet couldn’t confirm the update. Retry the same request."
    }
  },
  ta: {
    title: "இருப்பு வேறுபாடுகள்",
    report: "இருப்புக் குறைவைத் தெரிவி", submit: "குறைவைப் பதிவு செய்", product: "பொருள்", missing: "குறைந்த எண்ணிக்கை",
    back: "பின்செல்", reported: "இருப்புக் குறைவு பதிவானது. பொதி செய்வது நிறுத்தப்பட்டுள்ளது.",
    paused: "இருப்பு வேறுபாடு காரணமாகப் பொதி செய்வது நிறுத்தப்பட்டுள்ளது.",
    refresh: "புதுப்பிக்கவும்", loading: "இருப்பு வேறுபாடுகள் ஏற்றப்படுகின்றன…", empty: "இருப்பு வேறுபாடுகள் எதுவும் பதிவாகவில்லை.",
    loadError: "இருப்பு வேறுபாடுகளை ஏற்ற முடியவில்லை.", working: "இருப்புத் திருத்தம் சேமிக்கப்படுகிறது…",
    review: "மாற்றுப் பொருட்களைச் சரிபார்", resolve: "மாற்றுப் பொருட்களை உறுதிசெய்து இருப்பைப் புதுப்பி",
    checkCancellation: "ஆர்டரை ரத்து செய்யத் தகுதி உள்ளதா எனச் சரிபார்", caseReference: "இருப்புக் குறைவுப் பதிவு",
    confirmation: "மாற்றுப் பொருட்கள் இந்த ஆர்டருக்கு ஒதுக்கப்பட்டுள்ளதா எனச் சரிபார்க்கவும். பிற ஆர்டர்களுக்காக ஒதுக்கப்பட்டவை போக மீதமுள்ள இருப்பில் இருந்து ZooGet அவற்றைக் கழிக்கும்.",
    pilotConfirmation: "அதே பொருளையும் பொட்டல அளவையும் கொண்ட மாற்றுப் பொருட்களை இந்த ஆர்டருக்காகத் தனியாக வைக்கவும். தொகுதிப் பதிவு உள்ள பொருளுக்கு ஒதுக்கப்பட்ட தொகுதியைப் பயன்படுத்தி, பொதி செய்வதற்கு முன் தொகுதியை மீண்டும் உறுதிசெய்யவும். மற்ற ஆர்டர்களுக்கு ஒதுக்கியவை போக மீதமுள்ள இருப்பில் இருந்து ZooGet மாற்றுப் பொருட்களைக் கழிக்கும்.",
    before: "திருத்தத்திற்கு முந்தைய இருப்பு", after: "திருத்தத்திற்குப் பிந்தைய இருப்பு",
    statuses: { open: "தீர்வு நிலுவையில்", resolved: "தீர்வு செய்யப்பட்டது" },
    errors: {
      forbidden: "இந்தக் கணக்கிற்கு இருப்பைப் புதுப்பிக்க அனுமதி இல்லை.",
      invalid_request: "பொருளையும் குறைந்த எண்ணிக்கையையும் சரிபார்க்கவும்.",
      stale_transition: "ஆர்டர் மாறிவிட்டது. சமீபத்திய நிலையைப் பாருங்கள்.",
      request_conflict: "இந்தக் கோரிக்கை முந்தைய பதிவுடன் பொருந்தவில்லை. பட்டியலைப் புதுப்பிக்கவும்.",
      discrepancy_already_reported: "இந்தப் பொருளின் குறைவு ஏற்கனவே பதிவாகியுள்ளது.",
      insufficient_stock: "ஆர்டர்களுக்காக ஒதுக்கப்பட்டவை போக போதுமான இருப்பு இல்லை. இருப்பு வேறுபாட்டுக்கான தீர்வு நிலுவையில் உள்ளது.",
      stock_discrepancy_open: "இருப்பு வேறுபாட்டுக்குத் தீர்வு கிடைக்கும் வரை பொதி செய்வது நிறுத்தப்பட்டுள்ளது.",
      product_recall_hold: "பொருள் திரும்பப்பெறல் காரணமாக ஆர்டர் நிறைவேற்றம் நிறுத்தப்பட்டுள்ளது.",
      lot_date_hold: copy.ta.fulfillment.errors.lot_date_hold,
      wrong_environment: "இந்தச் சூழலில் இருப்பு வேறுபாடுகளைப் புதுப்பிக்க முடியாது.",
      unknown: "புதுப்பிப்பை உறுதிப்படுத்த முடியவில்லை. அதே கோரிக்கையை மீண்டும் முயலுங்கள்."
    }
  }
};

export function StockDiscrepancyReport({ order, language, blocked, onReport }: {
  order: FulfillmentOrder;
  language: Language;
  blocked: boolean;
  onReport: (productId: string, missingUnits: number) => void;
}) {
  const labels = stockDiscrepancyCopy[language];
  const [editing, setEditing] = useState(false);
  const [productId, setProductId] = useState(order.items[0]?.productId);
  const item = order.items.find(candidate => candidate.productId === productId) ?? order.items[0];
  if (!item) return null;

  function report(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const missingUnits = Number(form.get("missingUnits"));
    if (blocked || !Number.isInteger(missingUnits) || missingUnits < 1 || missingUnits > item.quantity) return;
    onReport(item.productId, missingUnits);
  }

  return editing ? <form className="operation-form" onSubmit={report}>
    <label>{labels.product}
      <select value={item.productId} disabled={blocked} onChange={event => setProductId(event.target.value)}>
        {order.items.map(product => <option key={product.productId} value={product.productId}>
          {language === "ta" ? product.nameTa : product.nameEn} × {product.quantity}
        </option>)}
      </select>
    </label>
    <label>{labels.missing}
      <input key={item.productId} type="number" name="missingUnits" inputMode="numeric" min="1" max={item.quantity}
        step="1" defaultValue="1" disabled={blocked} required />
    </label>
    <button type="submit" className="primary" disabled={blocked}>{labels.submit}</button>
    <button type="button" className="quiet" disabled={blocked} onClick={() => setEditing(false)}>{labels.back}</button>
  </form> : <div className="operation-actions">
    <button type="button" className="quiet" disabled={blocked} onClick={() => setEditing(true)}>{labels.report}</button>
  </div>;
}

type Ledger = { state: "loading" | "failed" } | { state: "ready"; cases: StockDiscrepancy[] };

export function StockDiscrepancies({ storefront, accessToken, language, paidPilot = false, onCheckCancellation }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  paidPilot?: boolean;
  onCheckCancellation?: (orderId: string) => void;
}) {
  const labels = stockDiscrepancyCopy[language];
  const [ledger, setLedger] = useState<Ledger>({ state: "loading" });
  const [revision, setRevision] = useState(0);
  const [review, setReview] = useState<string>();
  const [busy, setBusy] = useState<string>();
  const [error, setError] = useState<{ caseId: string; code: StockDiscrepancyError["code"] }>();
  const sending = useRef(false);
  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });

  useEffect(() => {
    let active = true;
    void storefront.getHubStockDiscrepancies(accessToken).then(cases => {
      if (active) setLedger({ state: "ready", cases });
    }, () => {
      if (active) setLedger({ state: "failed" });
    });
    return () => { active = false; };
  }, [storefront, accessToken, revision]);

  function refresh() {
    setLedger({ state: "loading" });
    setReview(undefined);
    setError(undefined);
    setRevision(value => value + 1);
  }

  async function resolve(discrepancy: StockDiscrepancy) {
    if (sending.current || discrepancy.status !== "open") return;
    sending.current = true;
    setBusy(discrepancy.caseId);
    setError(undefined);
    try {
      const result = await storefront.resolveStockDiscrepancy(discrepancy.caseId, accessToken);
      setLedger(previous => previous.state === "ready" ? {
        state: "ready",
        cases: previous.cases.map(item => item.caseId === result.caseId ? result : item)
      } : previous);
      setReview(undefined);
    } catch (failure) {
      setError({ caseId: discrepancy.caseId, code: failure instanceof StockDiscrepancyError ? failure.code : "unknown" });
    } finally {
      setBusy(undefined);
      sending.current = false;
    }
  }

  return <section className="operation-queue" aria-label={labels.title} aria-busy={ledger.state === "loading" || Boolean(busy)}>
    <button type="button" className="quiet" onClick={refresh} disabled={ledger.state === "loading" || Boolean(busy)}>{labels.refresh}</button>
    {ledger.state === "loading" && <p role="status">{labels.loading}</p>}
    {ledger.state === "failed" && <p className="error" role="alert">{labels.loadError}</p>}
    {ledger.state === "ready" && (ledger.cases.length ? <ul className="operation-list">
      {ledger.cases.map(discrepancy => <li className="operation-card" key={discrepancy.caseId}>
        <div className="operation-card-heading">
          <h2 aria-live="polite">{labels.statuses[discrepancy.status]} <span className="order-id">#{discrepancy.orderId.slice(0, 8).toUpperCase()}</span></h2>
          <time dateTime={discrepancy.reportedAt}>{date.format(new Date(discrepancy.reportedAt))}</time>
        </div>
        <strong>{language === "ta" ? discrepancy.nameTa : discrepancy.nameEn}</strong>
        {paidPilot && onCheckCancellation && <p>{labels.caseReference} <span className="order-id">{discrepancy.caseId}</span></p>}
        <div className="order-total"><span>{labels.missing}</span><strong>{discrepancy.missingUnits}</strong></div>
        {discrepancy.status === "resolved" && <dl className="operation-drop-off" aria-label={labels.statuses.resolved}>
          <div><dt>{labels.before}</dt><dd>{discrepancy.stockBeforeUnits}</dd></div>
          <div><dt>{labels.after}</dt><dd>{discrepancy.stockAfterUnits}</dd></div>
        </dl>}
        {busy === discrepancy.caseId && <p role="status">{labels.working}</p>}
        {error?.caseId === discrepancy.caseId && <p className="error" role="alert">{labels.errors[error.code]}</p>}
        {discrepancy.status === "open" && <>
          {review === discrepancy.caseId && <p>{paidPilot ? labels.pilotConfirmation : labels.confirmation}</p>}
          <div className="operation-actions">
            {review === discrepancy.caseId ? <>
              <button type="button" className="primary" disabled={Boolean(busy)} onClick={() => void resolve(discrepancy)}>{labels.resolve}</button>
              <button type="button" className="quiet" disabled={Boolean(busy)} onClick={() => setReview(undefined)}>{labels.back}</button>
            </> : <button type="button" className="quiet" disabled={Boolean(busy)}
              onClick={() => setReview(discrepancy.caseId)}>{labels.review}</button>}
            {paidPilot && onCheckCancellation && <button type="button" className="quiet" disabled={Boolean(busy)}
              onClick={() => onCheckCancellation(discrepancy.orderId)}>{labels.checkCancellation}</button>}
          </div>
        </>}
      </li>)}
    </ul> : <p>{labels.empty}</p>)}
  </section>;
}
