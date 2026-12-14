"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import {
  formatPrice, isInventoryLotDateReference, PilotSafetyOrderCancellationError, type HubPilotSafetyHeldOrder,
  type HubPilotSafetyRefundRecovery, type Language, type PilotOrderCancellation, type PilotSafetyOrderCancellationRequest,
  type createStorefrontClient
} from "@zooget/core";
import { copy } from "./copy";
import { pilotCancellationCopy } from "./pilot-cancellation-copy";

const safetyCopy = {
  en: {
    title: "Held orders", recovery: "Safety cancellation refunds", refresh: "Refresh held orders and refunds",
    loading: "Loading…", unavailable: "This queue could not be loaded.", empty: "No active orders are held for lot dates, recalls, or unfillable shortages.",
    noRefunds: "No safety cancellation refunds are recorded.", cap: "Showing up to 50 of the oldest held orders.",
    holds: { lot_date: "Lot date hold", lot_recall: "Product recall hold", stock_shortage: "Unfillable stock shortage" },
    review: "Review cancellation", back: "Back", total: "Full refund amount",
    missingCapture: "Verified payment amount unavailable",
    unavailableAction: "Cancellation requires verified payment and an approved policy for this hold and order stage.",
    incident: "Incident reference", incidentHelp: "Use the internal incident reference from the hub’s record.",
    recallIncidentHelp: "Review the affected order in Product recalls and use the reference from its existing recall incident record.",
    shortageIncidentHelp: "Use the internal incident reference for this shortage from the hub’s record.",
    shortageCase: "Blocking stock case", openStockCases: "Open stock cases",
    shortageCheck: "I checked the physical stock. The missing units cannot be replaced with the same product and pack size from the assigned lot, where applicable.",
    linkedOrderUnavailable: "This order is absent from the current held list. Check its stock case for the latest status.",
    invalidReference: "Enter an incident reference of up to 120 characters. Start with a letter or number and use letters, numbers, spaces, periods, slashes, underscores, or hyphens.",
    confirmation: "This cancels the order, removes any delivery PIN, and keeps the order’s units out of sellable stock. The full refund goes to the original payment method.",
    submit: "Cancel order and request full refund", retryCancel: "Retry same cancellation",
    status: "Check refund status", retry: "Retry pending refund", retryConfirm: "Confirm refund retry",
    retryHelp: "ZooGet will check the original refund attempt and retry it if the payment records still allow it.",
    working: "Checking the order or refund…",
    uncertain: "The cancellation could not be confirmed. Check its status before retrying this order.",
    noAttempt: "No cancellation was recorded for this request. You can retry the same cancellation.",
    error: "This update is unavailable. Refresh to check the order and refund details.",
    conflict: "The order hold, saved cancellation, or payment evidence has changed. Review the latest details before continuing.",
    access: "An active hub admin with a verified staff sign-in can manage these cancellations."
  },
  ta: {
    title: "நிறுத்தப்பட்ட ஆர்டர்கள்", recovery: "பாதுகாப்புக் காரண ரத்துகளின் திருப்புத் தொகைகள்",
    refresh: "நிறுத்தப்பட்ட ஆர்டர்களையும் திருப்புத் தொகைகளையும் புதுப்பிக்கவும்", loading: "ஏற்றப்படுகிறது…",
    unavailable: "இந்தப் பட்டியலை ஏற்ற முடியவில்லை.",
    empty: "தொகுதித் தேதி, பொருள் திரும்பப்பெறல் அல்லது மாற்றுப் பொருள் கிடைக்காத இருப்புக் குறைவால் ஆர்டர்கள் எதுவும் நிறுத்தப்படவில்லை.",
    noRefunds: "பாதுகாப்புக் காரண ரத்துகளுக்கான திருப்புத் தொகைகள் பதிவாகவில்லை.",
    cap: "பழைய நிறுத்தப்பட்ட ஆர்டர்களில் 50 வரை காட்டப்படுகின்றன.",
    holds: { lot_date: "தொகுதித் தேதி காரணமாக நிறுத்தப்பட்டது", lot_recall: "பொருள் திரும்பப்பெறல் காரணமாக நிறுத்தப்பட்டது",
      stock_shortage: "மாற்றுப் பொருள் கிடைக்காத இருப்புக் குறைவு" },
    review: "ரத்து செய்வதை ஆய்வு செய்", back: "பின்செல்",
    total: "முழுத் திருப்புத் தொகை", missingCapture: "சரிபார்க்கப்பட்ட கட்டணத் தொகை கிடைக்கவில்லை",
    unavailableAction: "ரத்து செய்யச் சரிபார்க்கப்பட்ட கட்டணமும், இந்தத் தடை மற்றும் ஆர்டர் நிலைக்கான அங்கீகரிக்கப்பட்ட கொள்கையும் தேவை.",
    incident: "சம்பவக் குறியீடு", incidentHelp: "மையப் பதிவில் உள்ள உள் சம்பவக் குறியீட்டைப் பயன்படுத்தவும்.",
    recallIncidentHelp: "பொருள் திரும்பப்பெறல் பகுதியில் பாதிக்கப்பட்ட ஆர்டரைப் பார்த்து, ஏற்கெனவே உள்ள திரும்பப்பெறல் சம்பவப் பதிவின் குறியீட்டைப் பயன்படுத்தவும்.",
    shortageIncidentHelp: "இந்த இருப்புக் குறைவுக்கான உள் சம்பவக் குறியீட்டை மையப் பதிவிலிருந்து பயன்படுத்தவும்.",
    shortageCase: "ஆர்டரைத் தடுக்கும் இருப்புக் குறைவுப் பதிவு", openStockCases: "திறந்துள்ள இருப்புக் குறைவுப் பதிவுகள்",
    shortageCheck: "கையிருப்பை நேரில் சரிபார்த்தேன். குறைந்த அலகுகளுக்கு அதே பொருளையும் பொதி அளவையும் கொண்ட மாற்று கிடைக்கவில்லை. தொகுதிப் பதிவு இருந்தால் ஒதுக்கப்பட்ட தொகுதியிலும் சரிபார்த்தேன்.",
    linkedOrderUnavailable: "தற்போதைய நிறுத்தப்பட்ட பட்டியலில் இந்த ஆர்டர் இல்லை. தற்போதைய நிலையை அறிய இருப்புக் குறைவுப் பதிவைப் பார்க்கவும்.",
    invalidReference: "120 எழுத்துகள் வரை சம்பவக் குறியீட்டை உள்ளிடவும். எழுத்து அல்லது எண்ணில் தொடங்கவும். ஆங்கில எழுத்துகள், எண்கள், இடைவெளி, புள்ளி, சாய்வுக்கோடு, அடிக்கோடு அல்லது இணைப்புக்கோட்டைப் பயன்படுத்தவும்.",
    confirmation: "ஆர்டர் ரத்து செய்யப்படும். விநியோக PIN இருந்தால் நீக்கப்படும். இந்த ஆர்டரின் பொருட்கள் விற்பனை இருப்பில் சேர்க்கப்படாது. முழுத் தொகையும் அசல் கட்டண முறைக்குத் திருப்பப்படும்.",
    submit: "ஆர்டரை ரத்து செய்து முழுத் தொகையைக் கோரு", retryCancel: "இதே ரத்துக் கோரிக்கையை மீண்டும் முயல்",
    status: "திருப்புத் தொகையின் நிலையைப் பார்", retry: "நிலுவைத் திருப்புத் தொகையை மீண்டும் முயல்",
    retryConfirm: "திருப்புத் தொகையை மீண்டும் முயல்வதை உறுதிசெய்",
    retryHelp: "ZooGet அசல் திருப்புக் கோரிக்கையைச் சரிபார்த்து, கட்டணப் பதிவுகள் அனுமதித்தால் மீண்டும் முயலும்.",
    working: "ஆர்டர் அல்லது திருப்புத் தொகை சரிபார்க்கப்படுகிறது…",
    uncertain: "ரத்து செய்ததை உறுதிசெய்ய முடியவில்லை. மீண்டும் முயல்வதற்கு முன் ஆர்டரின் நிலையைப் பார்க்கவும்.",
    noAttempt: "இந்தக் கோரிக்கைக்கு ரத்து பதிவு இல்லை. இதே ரத்துக் கோரிக்கையை மீண்டும் முயலலாம்.",
    error: "இந்தப் புதுப்பிப்பு கிடைக்கவில்லை. ஆர்டரையும் திருப்புத் தொகையையும் சரிபார்க்கப் புதுப்பிக்கவும்.",
    conflict: "ஆர்டரின் தடை, சேமித்த ரத்து அல்லது கட்டண ஆதாரம் மாறியுள்ளது. தொடரும் முன் சமீபத்திய விவரங்களைச் சரிபார்க்கவும்.",
    access: "சரிபார்க்கப்பட்ட பணியாளர் உள்நுழைவுடன் செயலில் உள்ள மைய நிர்வாகியே இந்த ரத்துகளை நிர்வகிக்கலாம்."
  }
};

type Load<T> = { state: "loading" | "error" } | { state: "ready"; rows: T[] };
type Cancellation = PilotSafetyOrderCancellationRequest & { amountPaise: number };
type Update =
  | { action: "cancel"; cancellation: Cancellation }
  | { action: "status" | "retry"; orderId: string; amountPaise: number };
type Notice = { summary: PilotOrderCancellation } | { error: "error" | "conflict" | "access" };

export function PilotSafetyCancellations({ storefront, accessToken, language, initialOrderId, onUpdated }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  initialOrderId?: string;
  onUpdated: () => void;
}) {
  const labels = safetyCopy[language];
  const statusCopy = copy[language].orderStatus;
  const refundCopy = pilotCancellationCopy[language].statuses;
  const [held, setHeld] = useState<Load<HubPilotSafetyHeldOrder>>({ state: "loading" });
  const [refunds, setRefunds] = useState<Load<HubPilotSafetyRefundRecovery>>({ state: "loading" });
  const [revision, setRevision] = useState(0);
  const [review, setReview] = useState<HubPilotSafetyHeldOrder>();
  const [refundReview, setRefundReview] = useState<string>();
  const [invalidReference, setInvalidReference] = useState(false);
  const [uncertain, setUncertain] = useState<{ cancellation: Cancellation; notRecorded: boolean }>();
  const [notice, setNotice] = useState<Notice>();
  const [busy, setBusy] = useState(false);
  const sending = useRef(false);
  const mounted = useRef(false);
  const selectedOrder = useRef<HTMLLIElement>(null);
  const focusedOrderId = useRef<string | undefined>(undefined);

  useEffect(() => {
    mounted.current = true;
    return () => { mounted.current = false; };
  }, []);

  useEffect(() => {
    let active = true;
    void storefront.getHubPilotSafetyHeldOrders(accessToken).then(
      rows => { if (active) setHeld({ state: "ready", rows }); },
      () => { if (active) setHeld({ state: "error" }); }
    );
    void storefront.getHubPilotSafetyRefundRecovery(accessToken).then(
      rows => { if (active) setRefunds({ state: "ready", rows }); },
      () => { if (active) setRefunds({ state: "error" }); }
    );
    return () => { active = false; };
  }, [accessToken, revision, storefront]);

  useEffect(() => {
    if (initialOrderId && focusedOrderId.current !== initialOrderId && selectedOrder.current) {
      selectedOrder.current.focus();
      focusedOrderId.current = initialOrderId;
    }
  }, [initialOrderId, held]);

  const date = new Intl.DateTimeFormat(language === "ta" ? "ta-IN" : "en-IN", {
    timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short"
  });
  const amount = (value: number) => formatPrice(value, language);
  const waiting = held.state === "loading" || refunds.state === "loading";

  function refresh() {
    setHeld({ state: "loading" });
    setRefunds({ state: "loading" });
    setReview(undefined);
    setRefundReview(undefined);
    setRevision(value => value + 1);
  }

  async function send(update: Update) {
    if (sending.current) return;
    const orderId = update.action === "cancel" ? update.cancellation.orderId : update.orderId;
    const expectedAmount = update.action === "cancel" ? update.cancellation.amountPaise : update.amountPaise;
    sending.current = true;
    setBusy(true);
    setNotice(undefined);
    try {
      const summary = update.action === "cancel" ? await storefront.cancelPilotSafetyOrder(update.cancellation, accessToken)
        : update.action === "retry" ? await storefront.retryPilotSafetyOrderCancellation(orderId, accessToken)
        : await storefront.getPilotSafetyOrderCancellationStatus(orderId, accessToken);
      if (!mounted.current) return;
      if (summary.refundAmountPaise !== expectedAmount) throw new PilotSafetyOrderCancellationError("unknown");
      if (uncertain?.cancellation.orderId === orderId) setUncertain(undefined);
      setNotice({ summary });
      refresh();
      onUpdated();
    } catch (error) {
      if (!mounted.current) return;
      const code = error instanceof PilotSafetyOrderCancellationError ? error.code : "unknown";
      if (update.action === "cancel" && (code === "unknown" || code === "refund_pending")) {
        setUncertain({ cancellation: update.cancellation, notRecorded: false });
        setReview(undefined);
      } else if (update.action === "status" && uncertain?.cancellation.orderId === orderId && code === "not_cancelled") {
        setUncertain({ cancellation: uncertain.cancellation, notRecorded: true });
      } else {
        setNotice({ error: code === "forbidden" || code === "mfa_required" || code === "unauthorized" ? "access"
          : code === "request_conflict" || code === "refund_conflict" || code === "not_cancellable" ? "conflict" : "error" });
        if (code === "request_conflict" || code === "refund_conflict" || code === "not_cancellable" || code === "order_not_found") {
          if (uncertain?.cancellation.orderId === orderId) setUncertain(undefined);
          refresh();
          onUpdated();
        }
      }
    } finally {
      sending.current = false;
      if (mounted.current) setBusy(false);
    }
  }

  function confirm(event: FormEvent<HTMLFormElement>, order: HubPilotSafetyHeldOrder) {
    event.preventDefault();
    if (busy || uncertain || review !== order || !order.policyEligible || order.amountPaise === null) return;
    const form = new FormData(event.currentTarget);
    if (order.holdKind === "stock_shortage" && form.get("physicalStockChecked") !== "checked") return;
    const incidentReference = String(form.get("incidentReference") ?? "").replace(/^ +| +$/g, "");
    const valid = isInventoryLotDateReference(incidentReference);
    setInvalidReference(!valid);
    if (!valid) return;
    const cancellation = { orderId: order.orderId, amountPaise: order.amountPaise, requestId: crypto.randomUUID(), incidentReference };
    const holdKind = order.holdKind;
    void send({ action: "cancel", cancellation: holdKind === "stock_shortage"
      ? { ...cancellation, holdKind, stockCaseId: order.stockCaseId, expectedUpdatedAt: order.updatedAt }
      : { ...cancellation, holdKind } });
  }

  return <>
    <section className="operation-queue" aria-label={labels.title} aria-busy={busy || waiting}>
      <h2>{labels.title}</h2>
      <div className="operation-actions">
        <button type="button" className="quiet" onClick={refresh} disabled={busy || waiting}>{labels.refresh}</button>
      </div>
      {busy && <p role="status">{labels.working}</p>}
      {notice && ("error" in notice ? <p className="error" role="alert">{labels[notice.error]}</p> :
        <p role="status">#{notice.summary.orderId.slice(0, 8).toUpperCase()} · {refundCopy[notice.summary.refundStatus]} · {amount(notice.summary.refundAmountPaise)}</p>)}
      {uncertain && <div className="operation-card">
        <p role="status">{uncertain.notRecorded ? labels.noAttempt : labels.uncertain}</p>
        <strong className="order-id">{uncertain.cancellation.orderId}</strong>
        <p>{labels.holds[uncertain.cancellation.holdKind ?? "lot_date"]}</p>
        <div className="operation-actions">
          <button type="button" className="quiet" disabled={busy} onClick={() => void send({
            action: "status", orderId: uncertain.cancellation.orderId, amountPaise: uncertain.cancellation.amountPaise
          })}>{labels.status}</button>
          {uncertain.notRecorded && <button type="button" className="primary" disabled={busy}
            onClick={() => void send({ action: "cancel", cancellation: uncertain.cancellation })}>{labels.retryCancel}</button>}
        </div>
      </div>}
      {held.state === "loading" && <p role="status">{labels.loading}</p>}
      {held.state === "error" && <p className="error" role="alert">{labels.unavailable}</p>}
      {initialOrderId && held.state === "ready" && !held.rows.some(order => order.orderId === initialOrderId) &&
        <p role="status">{labels.linkedOrderUnavailable}</p>}
      {held.state === "ready" && (held.rows.length === 0 ? <p>{labels.empty}</p> : <>
        {held.rows.length === 50 && <p>{labels.cap}</p>}
        <ul className="operation-list">{held.rows.map(order => <li key={order.orderId} className="operation-card"
          ref={order.orderId === initialOrderId ? selectedOrder : undefined}
          tabIndex={order.orderId === initialOrderId ? -1 : undefined}>
          <div className="operation-card-heading">
            <h2>{statusCopy[order.status]}</h2>
            <time dateTime={order.updatedAt}>{date.format(new Date(order.updatedAt))}</time>
          </div>
          <p className="order-id">{order.orderId}</p>
          <p>{labels.holds[order.holdKind ?? "lot_date"]}</p>
          {order.holdKind === "stock_shortage" && <dl className="operation-drop-off">
            <div><dt>{labels.shortageCase}</dt><dd className="order-id">{order.stockCaseId}</dd></div>
            <div><dt>{labels.openStockCases}</dt><dd>{order.stockCaseCount}</dd></div>
          </dl>}
          {order.amountPaise === null ? <p>{labels.missingCapture}</p> : <div className="order-total">
            <span>{labels.total}</span><strong>{amount(order.amountPaise)}</strong>
          </div>}
          {!order.policyEligible ? <p>{labels.unavailableAction}</p> : review === order ?
            <form className="operation-refund-review" onSubmit={event => confirm(event, order)}>
              <p>{labels.confirmation}</p>
              <label>{labels.incident}
                <input name="incidentReference" required autoComplete="off"
                  spellCheck={false} disabled={busy} />
              </label>
              <p>{order.holdKind === "lot_recall" ? labels.recallIncidentHelp
                : order.holdKind === "stock_shortage" ? labels.shortageIncidentHelp : labels.incidentHelp}</p>
              {order.holdKind === "stock_shortage" && <label className="operation-shortage-confirmation">
                <input type="checkbox" name="physicalStockChecked" value="checked" required disabled={busy} />
                {labels.shortageCheck}
              </label>}
              {invalidReference && <p className="error" role="alert">{labels.invalidReference}</p>}
              <div className="operation-actions">
                <button type="submit" className="primary" disabled={busy}>{labels.submit}</button>
                <button type="button" className="quiet" disabled={busy} onClick={() => setReview(undefined)}>{labels.back}</button>
              </div>
            </form> : <div className="operation-actions">
              <button type="button" className="quiet" disabled={busy || Boolean(uncertain)} onClick={() => {
                setInvalidReference(false);
                setReview(order);
                setRefundReview(undefined);
                setNotice(undefined);
              }}>{labels.review}</button>
            </div>}
        </li>)}</ul>
      </>)}
    </section>
    <section className="operation-queue" aria-label={labels.recovery} aria-busy={busy || refunds.state === "loading"}>
      <h2>{labels.recovery}</h2>
      {refunds.state === "loading" && <p role="status">{labels.loading}</p>}
      {refunds.state === "error" && <p className="error" role="alert">{labels.unavailable}</p>}
      {refunds.state === "ready" && (refunds.rows.length === 0 ? <p>{labels.noRefunds}</p> : <ul className="operation-list">
        {refunds.rows.map(refund => {
          const details = { orderId: refund.orderId, amountPaise: refund.refundAmountPaise };
          const needsAttention = refund.refundStatus === "pending" || refund.refundStatus === "needs_review";
          return <li key={refund.orderId} className="operation-card">
            <div className="operation-card-heading">
              <h3>{refundCopy[refund.refundStatus]}</h3>
              <time dateTime={refund.cancelledAt}>{date.format(new Date(refund.cancelledAt))}</time>
            </div>
            <p className="order-id">{refund.orderId}</p>
            <div className="order-total"><span>{labels.total}</span><strong>{amount(refund.refundAmountPaise)}</strong></div>
            {needsAttention && <div className="operation-actions">
              <button type="button" className="quiet" disabled={busy}
                onClick={() => void send({ action: "status", ...details })}>{labels.status}</button>
              {refund.retryable && refundReview !== refund.orderId && <button type="button" className="quiet"
                disabled={busy} onClick={() => {
                  setRefundReview(refund.orderId);
                  setReview(undefined);
                  setNotice(undefined);
                }}>{labels.retry}</button>}
            </div>}
            {refund.retryable && refundReview === refund.orderId && <div className="operation-refund-review">
              <p>{labels.retryHelp}</p>
              <div className="operation-actions">
                <button type="button" className="primary" disabled={busy}
                  onClick={() => void send({ action: "retry", ...details })}>{labels.retryConfirm}</button>
                <button type="button" className="quiet" disabled={busy} onClick={() => setRefundReview(undefined)}>{labels.back}</button>
              </div>
            </div>}
          </li>;
        })}
      </ul>)}
    </section>
  </>;
}
