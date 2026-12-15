"use client";

import { useCallback, useEffect, useRef, useState, type FormEvent } from "react";
import { createClient, type Session, type SupabaseClient } from "@supabase/supabase-js";
import {
  createStorefrontClient, formatPrice, FulfillmentError, isPilotCheckoutQuoteEnabled, isPilotFulfillmentEnabled, isPilotSafetyCancellationEnabled,
  ProductRecallError, StockDiscrepancyError,
  type DeliveryReassignmentRequest, type FulfillmentAction, type FulfillmentErrorCode, type FulfillmentOrder, type FulfillmentRequest,
  type HubFulfillment, type Language, type PickedLotConfirmation, type StockDiscrepancyRequest
} from "@zooget/core";
import { Account } from "./account";
import { HubAdmin } from "./admin-workspace";
import { StorefrontEditor } from "./storefront-editor";
import { storefrontEditorCopy } from "./storefront-editor-copy";
import { Brand } from "./brand";
import { copy } from "./copy";
import { CancellationLedger, cancellationCopy, pilotCancellationReportCopy } from "./operation-cancellations";
import { CheckoutControls, checkoutControlCopy, pilotCheckoutControlCopy } from "./operation-checkout-controls";
import { DispatchWorkspace } from "./operation-dispatch-workspace";
import { InventoryCycleCounts, inventoryCycleCountCopy } from "./operation-inventory-cycle-counts";
import { ItemRefundWorkspace, itemRefundCopy, paidItemRefundCopy } from "./operation-item-refunds";
import { OperationsOverview, operationsOverviewCopy } from "./operation-overview";
import { PaymentReview, paymentReviewCopy } from "./operation-payment-review";
import { PaymentReconciliationPanel, paymentReconciliationCopy } from "./operation-payment-reconciliation";
import { PilotDeletionReview, privacyReviewCopy } from "./operation-pilot-deletion-review";
import { PilotPaymentExceptions } from "./operation-pilot-payment-exceptions";
import { pilotPaymentCopy } from "./operation-pilot-payment-copy";
import { PilotOperationsScorecardPanel, pilotOperationsScorecardCopy } from "./operation-pilot-scorecard";
import { PilotSafetyCancellations } from "./operation-pilot-safety-cancellations";
import { PilotSettlementPanel, pilotSettlementCopy } from "./operation-pilot-settlements";
import { RiderReplacement, riderReplacementCopy } from "./operation-rider-replacement";
import { StaffMfa } from "./operation-staff-mfa";
import { OrderSupportQueue } from "./operation-order-support";
import { orderAftercareCopy } from "./order-aftercare";
import { parsePrivacyReviewAccess, type PrivacyReviewAccess } from "./pilot-deletion-review-model";
import { ConfirmPickedLot, ProductRecalls, productRecallCopy } from "./operation-product-recalls";
import { StockDiscrepancies, StockDiscrepancyReport, stockDiscrepancyCopy } from "./operation-stock-discrepancies";

const url = process.env.NEXT_PUBLIC_SUPABASE_URL?.trim();
const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim();
const pilotProjectUrl = process.env.NEXT_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL;
const pilotPaymentExceptionsEnabled = isPilotCheckoutQuoteEnabled(url, pilotProjectUrl);
const pilotCheckoutControlEnabled = pilotPaymentExceptionsEnabled && /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey ?? "");
const pilotSettlementsEnabled = pilotPaymentExceptionsEnabled && process.env.NEXT_PUBLIC_ENABLE_RAZORPAY_PILOT_SETTLEMENTS === "true";
const pilotAftercareEnabled = pilotPaymentExceptionsEnabled && process.env.NEXT_PUBLIC_ENABLE_PILOT_ORDER_AFTERCARE === "true";
const pilotCancellationEnabled = pilotAftercareEnabled && process.env.NEXT_PUBLIC_ENABLE_PILOT_ORDER_CANCELLATIONS === "true";
const pilotSafetyCancellationEnabled = isPilotSafetyCancellationEnabled(url, pilotProjectUrl,
  process.env.NEXT_PUBLIC_ENABLE_PILOT_SAFETY_ORDER_CANCELLATIONS === "true" && /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey ?? ""));
const pilotItemRefundEnabled = pilotPaymentExceptionsEnabled && /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey ?? "") &&
  process.env.NEXT_PUBLIC_ENABLE_PILOT_ITEM_REFUNDS === "true";
const pilotFulfillmentEnabled = isPilotFulfillmentEnabled(url, pilotProjectUrl,
  process.env.NEXT_PUBLIC_ENABLE_PILOT_FULFILLMENT === "true");
const pilotScorecardEnabled = pilotPaymentExceptionsEnabled && /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey ?? "") &&
  process.env.NEXT_PUBLIC_ENABLE_PILOT_OPERATIONS_SCORECARD === "true";
const pilotPrivacyReviewEnabled = pilotPaymentExceptionsEnabled && process.env.NEXT_PUBLIC_SUPABASE_URL === pilotProjectUrl &&
  /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey ?? "") && process.env.NEXT_PUBLIC_ENABLE_PILOT_ACCOUNT_DELETION_REVIEW === "true";
const client = url && publishableKey ? createStorefrontClient({
  url, publishableKey, pilotSettlementProjectUrl: pilotSettlementsEnabled ? pilotProjectUrl : undefined,
  pilotOrderAftercareProjectUrl: pilotAftercareEnabled ? pilotProjectUrl : undefined,
  pilotOrderCancellationProjectUrl: pilotCancellationEnabled ? pilotProjectUrl : undefined,
  pilotSafetyCancellationProjectUrl: pilotSafetyCancellationEnabled ? pilotProjectUrl : undefined,
  pilotItemRefundProjectUrl: pilotItemRefundEnabled ? pilotProjectUrl : undefined,
  pilotCheckoutControlProjectUrl: pilotCheckoutControlEnabled ? pilotProjectUrl : undefined,
  pilotFulfillmentProjectUrl: pilotFulfillmentEnabled ? pilotProjectUrl : undefined
}) : null;
const authClient = url && publishableKey ? createClient(url, publishableKey, {
  auth: { storageKey: "zooget-staff-auth", persistSession: false, detectSessionInUrl: false }
}) : null;
const hubSlug = "ramanathapuram-city-center";
const isStaging = url?.replace(/\/$/, "") === "https://ylmsejecbgavymaqscjt.supabase.co";
const orderSupportEnabled = isStaging || pilotAftercareEnabled;
const stockOperationsEnabled = isStaging || pilotFulfillmentEnabled;
const allowStaffEmail = process.env.NEXT_PUBLIC_ENABLE_STAGING_STAFF_EMAIL === "true" &&
  (isStaging ||
    (process.env.NODE_ENV === "development" && /^http:\/\/(?:127\.0\.0\.1|localhost):\d+\/?$/.test(url ?? "")));

const workspaceCopy = {
  en: {
    catalog: "Catalog", delivery: "Delivery area", orders: "Order queue", sections: "Staff sections",
    checking: "Checking staff access…", accessError: "Catalog access could not be checked.",
    staffVerificationError: "Staff verification could not be checked.", staffAccessRequired: "This account has no active hub staff role.",
    retry: "Retry", staffSignIn: "Sign in with your staging staff account.",
    partnerTitle: "Delivery partner",
    partnerOrders: "My deliveries",
    partnerStagingSignIn: "Sign in with your staging delivery partner account.",
    partnerPhoneSignIn: "Sign in with your delivery partner mobile number.",
    partnerEmail: "Delivery partner email",
    partnerEmpty: "You have no assigned deliveries.",
    deliveryConfirmed: "Delivery confirmed.", paidOrder: "Paid pilot order",
    email: { email: "Staff email", password: "Password", retry: "Sign-in failed. Check your email and password." }
  },
  ta: {
    catalog: "பொருட்கள்", delivery: "விநியோகப் பகுதி", orders: "ஆர்டர் பட்டியல்", sections: "ஊழியர் பகுதிகள்",
    checking: "ஊழியர் அணுகல் சரிபார்க்கப்படுகிறது…", accessError: "பொருள் பட்டியல் அணுகலைச் சரிபார்க்க முடியவில்லை.",
    staffVerificationError: "ஊழியர் சரிபார்ப்பு நிலையைப் பெற முடியவில்லை.", staffAccessRequired: "இந்தக் கணக்கிற்கு செயலில் உள்ள மைய ஊழியர் பங்கு இல்லை.",
    retry: "மீண்டும் முயற்சிக்கவும்", staffSignIn: "ஊழியர் சோதனைக் கணக்கில் உள்நுழையுங்கள்.",
    partnerTitle: "விநியோகப் பணியாளர்",
    partnerOrders: "என் விநியோகங்கள்",
    partnerStagingSignIn: "விநியோகப் பணியாளர் சோதனைக் கணக்கில் உள்நுழையுங்கள்.",
    partnerPhoneSignIn: "விநியோகப் பணிக்கான கைபேசி எண்ணில் உள்நுழையுங்கள்.",
    partnerEmail: "விநியோகப் பணியாளரின் மின்னஞ்சல்",
    partnerEmpty: "உங்களுக்கு ஒதுக்கப்பட்ட விநியோகங்கள் இல்லை.",
    deliveryConfirmed: "விநியோகம் உறுதி செய்யப்பட்டது.", paidOrder: "கட்டணம் செலுத்திய முன்னோட்ட ஆர்டர்",
    email: { email: "ஊழியர் மின்னஞ்சல்", password: "கடவுச்சொல்", retry: "உள்நுழைய முடியவில்லை. மின்னஞ்சலையும் கடவுச்சொல்லையும் சரிபார்க்கவும்." }
  }
};

type Queue = { status: "loading" | "error" | "forbidden" | "disabled" } | { status: "ready"; data: HubFulfillment };
type QueueRequest = FulfillmentRequest | StockDiscrepancyRequest | PickedLotConfirmation | DeliveryReassignmentRequest;
type UpdateStatus =
  | { state: "saving" | "updated" | "delivered" | "reported" | "lot-confirmed" | "reassigned" }
  | { state: "fulfillment-error"; code: FulfillmentErrorCode }
  | { state: "report-error"; code: StockDiscrepancyError["code"] }
  | { state: "lot-error"; code: ProductRecallError["code"] };

function routeUrl(latitude: number | null, longitude: number | null) {
  if (latitude === null || longitude === null || !Number.isFinite(latitude) || !Number.isFinite(longitude) ||
      Math.abs(latitude) > 90 || Math.abs(longitude) > 180) return undefined;
  const params = new URLSearchParams({ api: "1", destination: `${latitude},${longitude}`, dir_action: "navigate" });
  return `https://www.google.com/maps/dir/?${params}`;
}

function fulfillmentHeld(order: FulfillmentOrder) {
  return order.recallHold || order.lotDateHold;
}

function OrderCard({ order, riders, language, blocked, deliveryPartner, onAction, onReport, onConfirmLot, onReplace }: {
  order: FulfillmentOrder;
  riders: HubFulfillment["riders"];
  language: Language;
  blocked: boolean;
  deliveryPartner: boolean;
  onAction: (action: FulfillmentAction, details?: Pick<FulfillmentRequest, "riderId" | "deliveryPin">) => void;
  onReport?: (productId: string, missingUnits: number) => void;
  onConfirmLot?: (productId: string, lotCode: string) => void;
  onReplace?: (riderId: string, reason: string) => void;
}) {
  const labels = copy[language];
  const staff = labels.fulfillment;
  const stock = stockDiscrepancyCopy[language];
  const recall = productRecallCopy[language];
  const route = routeUrl(order.latitude, order.longitude);
  const assignedPartner = order.riderName ?? riders.find(rider => rider.id === order.riderId)?.name;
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
      <h2>{labels.orderStatus[order.status]} <span className="order-id">#{order.id.slice(0, 8).toUpperCase()}</span></h2>
      <div className="operation-card-meta">
        {order.isTestOrder && <span className="operation-test-label">{staff.testOrder}</span>}
        {order.isPaidPilotOrder && <span className="operation-test-label">{workspaceCopy[language].paidOrder}</span>}
        <time dateTime={order.updatedAt}>{date.format(new Date(order.updatedAt))}</time>
      </div>
    </div>
    {!deliveryPartner && assignedPartner && <p className="operation-assignment">{staff.assignedPartner} · <strong>{assignedPartner}</strong></p>}
    <ul className="operation-lines">
      {order.items.map((item) => <li key={item.productId}>
        <span>{language === "ta" ? item.nameTa : item.nameEn} × {item.quantity}</span>
        <span>{formatPrice(item.quantity * item.unitPricePaise, language)}</span>
      </li>)}
    </ul>
    <div className="order-total"><strong>{labels.subtotal}</strong><strong>{formatPrice(order.subtotalPaise, language)}</strong></div>
    {order.deliveryAddress && <dl className="operation-drop-off">
      <div><dt>{staff.deliveryAddress}</dt><dd>{order.deliveryAddress.addressLine}</dd></div>
      <div><dt>{staff.landmark}</dt><dd>{order.deliveryAddress.landmark}</dd></div>
    </dl>}
    {route && !fulfillmentHeld(order) && <a className="quiet operation-route" href={route} target="_blank" rel="noopener noreferrer">{staff.route}</a>}
    {order.stockDiscrepancy && <p role="status">{stock.paused}</p>}
    {order.recallHold ? <p role="status">{recall.hold}</p> : order.lotDateHold && <p role="status">{staff.errors.lot_date_hold}</p>}
    {onConfirmLot && order.traceLots?.map(lot => {
      const item = order.items.find(item => item.productId === lot.productId);
      if (!item) return null;
      if (lot.pickVerified) {
        return <p key={lot.productId}>{recall.verified} <strong className="order-id">{lot.lotCode}</strong></p>;
      }
      return <ConfirmPickedLot key={lot.productId} productName={language === "ta" ? item.nameTa : item.nameEn}
        productId={lot.productId} quantity={lot.quantity} language={language} blocked={blocked} onConfirm={onConfirmLot} />;
    })}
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
    {onReplace && <RiderReplacement key={order.riderId} riders={riders.filter(rider => rider.id !== order.riderId)}
      language={language} blocked={blocked} onReplace={onReplace} />}
    {onReport && <StockDiscrepancyReport order={order} language={language} blocked={blocked} onReport={onReport} />}
  </li>;
}

function FulfillmentQueue({ storefront, accessToken, language, partnerId, paidPilot, cycleCountAccess }: {
  storefront: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  language: Language;
  partnerId?: string;
  paidPilot: boolean;
  cycleCountAccess?: { client: SupabaseClient; actorId: string };
}) {
  const [queue, setQueue] = useState<Queue>({ status: "loading" });
  const [update, setUpdate] = useState<UpdateStatus>();
  const [counting, setCounting] = useState(false);
  const reads = useRef(0);
  const working = useRef(false);
  const pending = useRef<QueueRequest | undefined>(undefined);
  const mounted = useRef(false);
  const labels = copy[language];
  const staff = labels.fulfillment;
  const workspace = workspaceCopy[language];
  const stock = stockDiscrepancyCopy[language];
  const recall = productRecallCopy[language];

  const revokeQueue = useCallback(() => {
    reads.current++;
    pending.current = undefined;
    setUpdate(undefined);
    setQueue({ status: "forbidden" });
  }, []);

  const loadQueue = useCallback(async () => {
    const version = ++reads.current;
    setQueue({ status: "loading" });
    try {
      const data = paidPilot ? await storefront.getHubPilotFulfillment(accessToken) :
        await storefront.getHubFulfillment(accessToken);
      if (version !== reads.current) return;
      if (data.roles.length === 0 || (partnerId && !data.roles.includes("rider"))) {
        throw new FulfillmentError("forbidden");
      }
      const orders = partnerId ? data.orders.filter(order => order.riderId === partnerId).map(order => ({
        ...order, allowedActions: order.allowedActions.filter(action => action === "deliver")
      })) : data.orders;
      setQueue({ status: "ready", data: { ...data, orders } });
    } catch (error) {
      if (version !== reads.current) return;
      const forbidden = error instanceof FulfillmentError && error.code === "forbidden";
      const disabled = error instanceof FulfillmentError && error.code === "fulfillment_disabled";
      if (forbidden || disabled) {
        pending.current = undefined;
        setUpdate(undefined);
      }
      setQueue({ status: forbidden ? "forbidden" : disabled ? "disabled" : "error" });
    }
  }, [storefront, accessToken, partnerId, paidPilot]);

  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      reads.current++;
      pending.current = undefined;
    };
  }, []);

  useEffect(() => { void loadQueue(); }, [loadQueue]);

  async function send(request: QueueRequest) {
    if (working.current) return;
    working.current = true;
    pending.current = request;
    setUpdate({ state: "saving" });
    try {
      let state: "reported" | "delivered" | "updated" | "lot-confirmed" | "reassigned";
      if ("lotCode" in request) {
        await storefront.confirmPickedLot(request, accessToken);
        state = "lot-confirmed";
      } else if ("missingUnits" in request) {
        const result = await storefront.reportStockDiscrepancy(request, accessToken);
        state = result.status === "open" ? "reported" : "updated";
      } else if ("newRiderId" in request) {
        if (paidPilot) await storefront.reassignPilotDelivery(request, accessToken);
        else await storefront.reassignStagingDelivery(request, accessToken);
        state = "reassigned";
      } else {
        const result = await storefront.advanceFulfillment(request, accessToken);
        state = result.status === "delivered" ? "delivered" : "updated";
      }
      if (!mounted.current) return;
      pending.current = undefined;
      setUpdate({ state });
      await loadQueue();
    } catch (error) {
      if (!mounted.current) return;
      if ("lotCode" in request) {
        const code = error instanceof ProductRecallError ? error.code : "unknown";
        if (code !== "unknown") pending.current = undefined;
        setUpdate({ state: "lot-error", code });
        if (code === "stale_transition" || code === "product_recall_hold" || code === "lot_date_hold" ||
            code === "stock_discrepancy_open" || code === "forbidden" || code === "request_conflict") await loadQueue();
      } else if ("missingUnits" in request) {
        const code = error instanceof StockDiscrepancyError ? error.code : "unknown";
        if (code !== "unknown") pending.current = undefined;
        setUpdate({ state: "report-error", code });
        if (code === "stale_transition" || code === "discrepancy_already_reported" ||
            code === "product_recall_hold" || code === "lot_date_hold" || code === "forbidden" || code === "request_conflict") await loadQueue();
      } else {
        const code = error instanceof FulfillmentError ? error.code : "unknown";
        if (code !== "unknown") pending.current = undefined;
        setUpdate({ state: "fulfillment-error", code });
        if (code === "fulfillment_disabled" || code === "stale_transition" || code === "invalid_action" || code === "invalid_rider" ||
            code === "forbidden" || code === "request_conflict" || code === "stock_discrepancy_open" ||
            code === "product_recall_hold" || code === "lot_date_hold" || code === "lot_confirmation_required") await loadQueue();
      }
    } finally {
      working.current = false;
    }
  }

  function start(order: FulfillmentOrder, action: FulfillmentAction, details?: Pick<FulfillmentRequest, "riderId" | "deliveryPin">) {
    if (pending.current || working.current || !order.allowedActions.includes(action)) return;
    void send({ orderId: order.id, action, requestId: crypto.randomUUID(), ...details });
  }

  function report(order: FulfillmentOrder, productId: string, missingUnits: number) {
    if (pending.current || working.current || !order.canReportStockDiscrepancy) return;
    void send({ orderId: order.id, productId, missingUnits, requestId: crypto.randomUUID() });
  }

  function confirmLot(order: FulfillmentOrder, productId: string, lotCode: string) {
    if (pending.current || working.current || fulfillmentHeld(order) || order.status !== "picking" ||
        (paidPilot && order.stockDiscrepancy) ||
        !order.traceLots?.some(lot => lot.productId === productId && !lot.pickVerified)) return;
    void send({ orderId: order.id, productId, lotCode });
  }

  function canReplaceRider(order: FulfillmentOrder) {
    return !partnerId && queue.status === "ready" && queue.data.roles.includes("dispatcher") &&
      (paidPilot ? order.isPaidPilotOrder === true && !order.isTestOrder : isStaging && order.isTestOrder) &&
      order.status === "out_for_delivery" && Boolean(order.riderId) && !fulfillmentHeld(order) &&
      queue.data.riders.some(rider => rider.id !== order.riderId);
  }

  function replaceRider(order: FulfillmentOrder, newRiderId: string, reason: string) {
    if (pending.current || working.current || !order.riderId || newRiderId === order.riderId || !canReplaceRider(order)) return;
    void send({ orderId: order.id, expectedRiderId: order.riderId, newRiderId, reason, requestId: crypto.randomUUID() });
  }

  const busy = update?.state === "saving";
  const retryable = (update?.state === "fulfillment-error" || update?.state === "report-error" ||
    update?.state === "lot-error") && update.code === "unknown";
  const blocked = busy || retryable;
  const pickerCountAccess = queue.status === "ready" && queue.data.roles.includes("picker") ? cycleCountAccess : undefined;

  if (counting && pickerCountAccess) return <>
    <button type="button" className="quiet" onClick={() => {
      setCounting(false);
      void loadQueue();
    }}>{workspace.orders}</button>
    <InventoryCycleCounts {...pickerCountAccess} language={language} hubSlug={hubSlug} mayApprove={false} />
  </>;

  return <section className="operation-queue" aria-label={partnerId ? workspace.partnerOrders : staff.title}
    aria-busy={busy || queue.status === "loading"}>
    <button className="quiet" onClick={() => void loadQueue()} disabled={busy || queue.status === "loading"}>{staff.refresh}</button>
    {pickerCountAccess && <button type="button" className="quiet" disabled={blocked}
      onClick={() => setCounting(true)}>{inventoryCycleCountCopy[language].title}</button>}
    {busy && <p role="status">{labels.working}</p>}
    {update?.state === "updated" && <p role="status">{staff.updated}</p>}
    {update?.state === "delivered" && <p role="status">{workspace.deliveryConfirmed}</p>}
    {update?.state === "reported" && <p role="status">{stock.reported}</p>}
    {update?.state === "lot-confirmed" && <p role="status">{recall.pickSaved}</p>}
    {update?.state === "reassigned" && <p role="status">{riderReplacementCopy[language].confirmed}</p>}
    {update?.state === "fulfillment-error" && <p className="error" role="alert">{staff.errors[update.code]}</p>}
    {update?.state === "report-error" && <p className="error" role="alert">{stock.errors[update.code]}</p>}
    {update?.state === "lot-error" && <p className="error" role="alert">{recall.errors[update.code]}</p>}
    {retryable && queue.status === "ready" && <button className="primary" onClick={() => {
      if (pending.current) void send(pending.current);
    }}>{staff.retry}</button>}
    {queue.status === "loading" && <p role="status">{staff.loading}</p>}
    {queue.status === "error" && <p className="error" role="alert">{staff.loadError}</p>}
    {queue.status === "forbidden" && <p className="error" role="alert">{staff.errors.forbidden}</p>}
    {queue.status === "disabled" && <p className="error" role="alert">{staff.errors.fulfillment_disabled}</p>}
    {isStaging && !paidPilot && !partnerId && authClient && queue.status === "ready" &&
      queue.data.roles.includes("dispatcher") && <DispatchWorkspace client={authClient} language={language}
        queue={queue.data} blocked={blocked} onAccessLost={revokeQueue} />}
    {queue.status === "ready" && (queue.data.orders.length ? <ol className="operation-list">
      {queue.data.orders.map(order => {
        const showPickControls = !partnerId && !fulfillmentHeld(order) && order.status === "picking" &&
          queue.data.roles.includes("picker") && (isStaging || (paidPilot && order.isPaidPilotOrder === true));
        return <OrderCard key={order.id} order={order} riders={queue.data.riders}
          language={language} blocked={blocked} deliveryPartner={Boolean(partnerId)}
          onAction={(action, details) => start(order, action, details)}
          onReport={showPickControls && order.canReportStockDiscrepancy === true
            ? (productId, missingUnits) => report(order, productId, missingUnits) : undefined}
          onConfirmLot={showPickControls && (!paidPilot || !order.stockDiscrepancy)
            ? (productId, lotCode) => confirmLot(order, productId, lotCode) : undefined}
          onReplace={canReplaceRider(order) ? (riderId, reason) => replaceRider(order, riderId, reason) : undefined} />;
      })}
    </ol> : <p role="status">{partnerId ? workspace.partnerEmpty : staff.empty}</p>)}
  </section>;
}

function HubWorkspace({ storefront, authClient, session, language }: {
  storefront: NonNullable<typeof client>; authClient: SupabaseClient; session: Session; language: Language;
}) {
  const [access, setAccess] = useState<"loading" | "admin" | "staff" | "error">("loading");
  const [section, selectSection] = useState<
    "overview" | "catalog" | "storefront" | "delivery" | "orders" | "cancellations" | "itemRefunds" | "paymentReview" |
    "paymentReconciliation" | "pilotPaymentExceptions" | "pilotSettlements" | "stockDiscrepancies" | "productRecalls" |
    "orderSupport" | "checkoutControls" | "pilotScorecard" | "inventoryCycleCounts" | "privacyReview"
  >("catalog");
  const [pilotCaseId, setPilotCaseId] = useState<string>();
  const [safetyOrderId, setSafetyOrderId] = useState<string>();
  const [cancellationRevision, setCancellationRevision] = useState(0);
  const [attempt, setAttempt] = useState(0);
  const [privacyAccess, setPrivacyAccess] = useState<PrivacyReviewAccess | null>(null);
  const [privacyRevoked, setPrivacyRevoked] = useState(false);
  const [privacyAttempt, setPrivacyAttempt] = useState(0);
  const [editingHome, setEditingHome] = useState(false);
  const labels = workspaceCopy[language];
  const privacy = privacyReviewCopy[language];

  useEffect(() => {
    const controller = new AbortController();
    void (async () => {
      try {
        const { data, error } = await authClient.rpc("admin_hub_access_v1", { p_hub_slug: hubSlug })
          .abortSignal(controller.signal);
        if (controller.signal.aborted) return;
        if (error || typeof data !== "boolean") setAccess("error");
        else setAccess(data ? "admin" : "staff");
      } catch {
        if (!controller.signal.aborted) setAccess("error");
      }
    })();
    return () => controller.abort();
  }, [authClient, attempt]);

  useEffect(() => {
    if (!pilotPrivacyReviewEnabled || access !== "admin") return;
    const controller = new AbortController();
    void (async () => {
      try {
        const { data, error } = await authClient.rpc("hub_pilot_account_deletion_review_access_v1", { p_hub_slug: hubSlug })
          .abortSignal(AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]));
        if (controller.signal.aborted) return;
        const roles = !error && parsePrivacyReviewAccess(data);
        if (roles && (roles.finance || roles.operations)) {
          setPrivacyRevoked(false);
          setPrivacyAccess(roles);
        } else setPrivacyAccess(null);
      } catch {
        if (!controller.signal.aborted) setPrivacyAccess(null);
      }
    })();
    return () => controller.abort();
  }, [access, authClient, privacyAttempt]);

  const removePrivacyAccess = useCallback(() => {
    setPrivacyAccess(null);
    setPrivacyRevoked(true);
    selectSection("catalog");
  }, []);

  if (access === "loading") return <p role="status">{labels.checking}</p>;

  let content = <FulfillmentQueue storefront={storefront} accessToken={session.access_token} language={language}
    paidPilot={pilotFulfillmentEnabled} cycleCountAccess={access === "staff" && stockOperationsEnabled
      ? { client: authClient, actorId: session.user.id } : undefined} />;
  if (access === "admin" && isStaging && section === "overview") {
    content = <OperationsOverview storefront={storefront} accessToken={session.access_token} language={language}
      sectionLabels={{
        orders: labels.orders, stockDiscrepancies: stockDiscrepancyCopy[language].title,
        paymentReview: paymentReviewCopy[language].title, orderSupport: orderAftercareCopy[language].support,
        checkoutControls: checkoutControlCopy[language].title
      }}
      openSection={openStaffSection} />;
  } else if (access === "admin" && (isStaging || pilotScorecardEnabled) && section === "pilotScorecard") {
    content = <PilotOperationsScorecardPanel client={pilotScorecardEnabled ? authClient : undefined} language={language}
      links={pilotScorecardEnabled ? [
        ...(pilotFulfillmentEnabled ? [{ label: labels.orders, open: () => openStaffSection("orders") }] : []),
        { label: pilotPaymentCopy[language].title, open: () => {
          setPilotCaseId(undefined);
          openStaffSection("pilotPaymentExceptions");
        } },
        ...(pilotSettlementsEnabled ? [{ label: pilotSettlementCopy[language].title, open: () => openStaffSection("pilotSettlements") }] : []),
        ...(stockOperationsEnabled ? [
          { label: stockDiscrepancyCopy[language].title, open: () => openStaffSection("stockDiscrepancies") },
          { label: productRecallCopy[language].title, open: () => openStaffSection("productRecalls") }
        ] : [])
      ] : []} />;
  } else if (access === "admin" && (section === "catalog" || section === "delivery")) {
    content = <HubAdmin client={authClient} language={language} section={section} hubSlug={hubSlug} />;
  } else if (access === "admin" && section === "storefront") {
    content = <StorefrontEditor client={authClient} language={language} hubSlug={hubSlug} onEditing={setEditingHome} />;
  } else if (access === "admin" && (isStaging || pilotCheckoutControlEnabled) && section === "checkoutControls") {
    content = <CheckoutControls storefront={storefront} accessToken={session.access_token} language={language}
      paidPilot={pilotCheckoutControlEnabled} />;
  } else if (access === "admin" && (isStaging || pilotCancellationEnabled || pilotSafetyCancellationEnabled) && section === "cancellations") {
    content = <>
      {pilotSafetyCancellationEnabled && <PilotSafetyCancellations storefront={storefront} accessToken={session.access_token}
        language={language} initialOrderId={safetyOrderId} onUpdated={() => setCancellationRevision(value => value + 1)} />}
      {(isStaging || pilotCancellationEnabled) && <CancellationLedger key={cancellationRevision} storefront={storefront}
        accessToken={session.access_token} language={language} pilot={pilotCancellationEnabled} />}
    </>;
  } else if (access === "admin" && (isStaging || pilotItemRefundEnabled) && section === "itemRefunds") {
    content = <ItemRefundWorkspace storefront={storefront} accessToken={session.access_token}
      actorId={session.user.id} language={language} paid={pilotItemRefundEnabled} />;
  } else if (access === "admin" && isStaging && section === "paymentReview") {
    content = <PaymentReview storefront={storefront} accessToken={session.access_token} language={language} />;
  } else if (access === "admin" && isStaging && section === "paymentReconciliation") {
    content = <PaymentReconciliationPanel storefront={storefront} accessToken={session.access_token} language={language} />;
  } else if (access === "admin" && pilotPaymentExceptionsEnabled && section === "pilotPaymentExceptions") {
    content = <PilotPaymentExceptions key={pilotCaseId ?? "queue"} client={authClient} hubSlug={hubSlug}
      language={language} initialCaseId={pilotCaseId} />;
  } else if (access === "admin" && pilotSettlementsEnabled && section === "pilotSettlements") {
    content = <PilotSettlementPanel storefront={storefront} accessToken={session.access_token} language={language}
      openCase={id => {
        setPilotCaseId(id);
        openStaffSection("pilotPaymentExceptions");
      }} />;
  } else if (access === "admin" && orderSupportEnabled && section === "orderSupport") {
    content = <OrderSupportQueue storefront={storefront} accessToken={session.access_token} language={language} />;
  } else if (access === "admin" && stockOperationsEnabled && section === "stockDiscrepancies") {
    content = <StockDiscrepancies storefront={storefront} accessToken={session.access_token} language={language}
      paidPilot={pilotFulfillmentEnabled} onCheckCancellation={pilotSafetyCancellationEnabled ? orderId => {
        setSafetyOrderId(orderId);
        openStaffSection("cancellations");
      } : undefined} />;
  } else if (access === "admin" && stockOperationsEnabled && section === "productRecalls") {
    content = <ProductRecalls storefront={storefront} accessToken={session.access_token}
      client={authClient} hubSlug={hubSlug} language={language} />;
  } else if (access === "admin" && stockOperationsEnabled && section === "inventoryCycleCounts") {
    content = <InventoryCycleCounts client={authClient} actorId={session.user.id} language={language} hubSlug={hubSlug} mayApprove />;
  } else if (access === "admin" && privacyAccess && section === "privacyReview") {
    content = <PilotDeletionReview client={authClient} hubSlug={hubSlug} language={language} access={privacyAccess}
      onAccessLost={removePrivacyAccess} />;
  }

  function setSection(view: typeof section) {
    if (section === "storefront" && view !== section && editingHome &&
        !window.confirm(storefrontEditorCopy[language].discardConfirm)) return;
    selectSection(view);
  }

  function openStaffSection(view: typeof section) {
    setSection(view);
    document.getElementById(`staff-section-${view}`)?.focus();
  }

  return <>
    {access === "admin" && <nav className="workspace-sections" aria-label={labels.sections}>
      {isStaging && <button type="button" className="quiet" aria-pressed={section === "overview"}
        onClick={() => setSection("overview")}>{operationsOverviewCopy[language].title}</button>}
      {(isStaging || pilotScorecardEnabled) && <button id="staff-section-pilotScorecard" type="button" className="quiet"
        aria-pressed={section === "pilotScorecard"} onClick={() => setSection("pilotScorecard")}>
        {pilotOperationsScorecardCopy[language].title}
      </button>}
      {(["catalog", "storefront", "delivery", "orders"] as const).map(view =>
        <button key={view} id={`staff-section-${view}`} type="button" className="quiet" aria-pressed={section === view}
          onClick={() => setSection(view)}>{view === "storefront" ? storefrontEditorCopy[language].title : labels[view]}</button>)}
      {(isStaging || pilotCheckoutControlEnabled) && <button id="staff-section-checkoutControls" type="button" className="quiet"
        aria-pressed={section === "checkoutControls"} onClick={() => setSection("checkoutControls")}>
        {(pilotCheckoutControlEnabled ? pilotCheckoutControlCopy : checkoutControlCopy)[language].title}
      </button>}
      {(isStaging || pilotCancellationEnabled || pilotSafetyCancellationEnabled) && <button id="staff-section-cancellations" type="button"
        className="quiet" aria-pressed={section === "cancellations"} onClick={() => {
          setSafetyOrderId(undefined);
          setSection("cancellations");
        }}>
        {(pilotCancellationEnabled || pilotSafetyCancellationEnabled ? pilotCancellationReportCopy : cancellationCopy)[language].title}
      </button>}
      {(isStaging || pilotItemRefundEnabled) && <button type="button" className="quiet" aria-pressed={section === "itemRefunds"}
        onClick={() => setSection("itemRefunds")}>{(pilotItemRefundEnabled ? paidItemRefundCopy : itemRefundCopy)[language].title}</button>}
      {isStaging && <button id="staff-section-paymentReview" type="button" className="quiet" aria-pressed={section === "paymentReview"}
        onClick={() => setSection("paymentReview")}>{paymentReviewCopy[language].title}</button>}
      {isStaging && <button type="button" className="quiet" aria-pressed={section === "paymentReconciliation"}
        onClick={() => setSection("paymentReconciliation")}>{paymentReconciliationCopy[language].title}</button>}
      {pilotPaymentExceptionsEnabled && <button id="staff-section-pilotPaymentExceptions" type="button" className="quiet"
        aria-pressed={section === "pilotPaymentExceptions"} onClick={() => {
          setPilotCaseId(undefined);
          setSection("pilotPaymentExceptions");
        }}>{pilotPaymentCopy[language].title}</button>}
      {pilotSettlementsEnabled && <button id="staff-section-pilotSettlements" type="button" className="quiet" aria-pressed={section === "pilotSettlements"}
        onClick={() => setSection("pilotSettlements")}>{pilotSettlementCopy[language].title}</button>}
      {orderSupportEnabled && <button id="staff-section-orderSupport" type="button" className="quiet" aria-pressed={section === "orderSupport"}
        onClick={() => setSection("orderSupport")}>{orderAftercareCopy[language].support}</button>}
      {stockOperationsEnabled && <button id="staff-section-stockDiscrepancies" type="button" className="quiet" aria-pressed={section === "stockDiscrepancies"}
        onClick={() => setSection("stockDiscrepancies")}>{stockDiscrepancyCopy[language].title}</button>}
      {stockOperationsEnabled && <button id="staff-section-productRecalls" type="button" className="quiet" aria-pressed={section === "productRecalls"}
        onClick={() => setSection("productRecalls")}>{productRecallCopy[language].title}</button>}
      {stockOperationsEnabled && <button id="staff-section-inventoryCycleCounts" type="button" className="quiet"
        aria-pressed={section === "inventoryCycleCounts"} onClick={() => setSection("inventoryCycleCounts")}>
        {inventoryCycleCountCopy[language].title}
      </button>}
      {privacyAccess && <button id="staff-section-privacyReview" type="button" className="quiet" aria-pressed={section === "privacyReview"}
        onClick={() => setSection("privacyReview")}>{privacy.title}</button>}
    </nav>}
    {access === "error" && <div className="workspace-access" role="status">
      <p>{labels.accessError}</p>
      <button type="button" className="quiet" onClick={() => {
        setAccess("loading");
        setAttempt(value => value + 1);
      }}>{labels.retry}</button>
    </div>}
    {access === "admin" && privacyRevoked && <div className="workspace-access" role="status">
      <p>{privacy.accessLost}</p>
      <button type="button" className="quiet" onClick={() => setPrivacyAttempt(value => value + 1)}>{privacy.checkAccess}</button>
    </div>}
    {content}
  </>;
}

function PilotStaffWorkspace({ storefront, authClient, session, language, onVerified }: {
  storefront: NonNullable<typeof client>; authClient: SupabaseClient; session: Session; language: Language;
  onVerified: (verified: Session) => void;
}) {
  const [result, setResult] = useState<{
    token: string; state: "verified" | "mfa_required" | "forbidden" | "error";
  }>();
  const [attempt, setAttempt] = useState(0);
  const token = session.access_token;
  const labels = workspaceCopy[language];

  useEffect(() => {
    const controller = new AbortController();
    async function checkAssurance() {
      try {
        const { data, error } = await authClient.rpc("pilot_staff_mfa_status_v1", { p_hub_slug: hubSlug })
          .abortSignal(controller.signal);
        if (controller.signal.aborted) return;
        if (!error && (data === "verified" || data === "mfa_required")) setResult({ token, state: data });
        else setResult({ token, state: error?.message === "forbidden" ? "forbidden" : "error" });
      } catch {
        if (!controller.signal.aborted) setResult({ token, state: "error" });
      }
    }
    void checkAssurance();
    return () => controller.abort();
  }, [attempt, authClient, token]);

  if (result?.token !== token) return <p role="status">{labels.checking}</p>;
  if (result.state === "mfa_required") return <StaffMfa client={authClient} userId={session.user.id} language={language}
    onVerified={onVerified} />;
  if (result.state === "verified") return <HubWorkspace storefront={storefront} authClient={authClient}
    session={session} language={language} />;
  if (result.state === "forbidden") return <p role="alert">{labels.staffAccessRequired}</p>;
  return <div className="workspace-access">
    <p role="alert">{labels.staffVerificationError}</p>
    <button type="button" className="quiet" onClick={() => {
      setResult(undefined);
      setAttempt(value => value + 1);
    }}>{labels.retry}</button>
  </div>;
}

export function Operations({ deliveryPartner = false }: { deliveryPartner?: boolean }) {
  const [session, setSession] = useState<Session | null>(null);
  const [language, setLanguage] = useState<Language>("en");
  const labels = copy[language];
  const workspace = workspaceCopy[language];
  const email = allowStaffEmail ? {
    ...workspace.email,
    email: deliveryPartner ? workspace.partnerEmail : workspace.email.email
  } : undefined;
  const signIn = deliveryPartner ?
    (allowStaffEmail ? workspace.partnerStagingSignIn : workspace.partnerPhoneSignIn) :
    (allowStaffEmail ? workspace.staffSignIn : labels.fulfillment.signIn);

  useEffect(() => { document.documentElement.lang = language; }, [language]);
  useEffect(() => {
    if (!authClient) return;
    const { data } = authClient.auth.onAuthStateChange((_event, current) => setSession(current));
    return () => data.subscription.unsubscribe();
  }, [authClient]);

  return <>
    <header className="topbar">
      <div className="shell nav-inner">
        <Brand />
        <div className="nav-actions">
          <button className="quiet language" lang={language === "en" ? "ta" : "en"}
            onClick={() => setLanguage(language === "en" ? "ta" : "en")}>{language === "en" ? "தமிழ்" : "English"}</button>
          {authClient && <Account labels={labels} client={authClient} signedIn={Boolean(session)} allowSignup={false}
            stagingEmail={email} />}
        </div>
      </div>
    </header>
    <main className="shell operations">
      <p className="area">{labels.market}</p>
      <h1>{deliveryPartner ? (session ? workspace.partnerOrders : workspace.partnerTitle) : labels.fulfillment.title}</h1>
      {!client && <p className="error" role="alert">{labels.configError}</p>}
      {client && !session && <p>{signIn}</p>}
      {client && authClient && session && (deliveryPartner ?
        <FulfillmentQueue key={session.user.id} storefront={client} accessToken={session.access_token}
          language={language} partnerId={session.user.id} paidPilot={pilotFulfillmentEnabled} /> :
        pilotPaymentExceptionsEnabled ? <PilotStaffWorkspace key={session.user.id} storefront={client} authClient={authClient}
          session={session} language={language} onVerified={setSession} /> :
          <HubWorkspace key={session.user.id} storefront={client} authClient={authClient} session={session} language={language} />
      )}
    </main>
  </>;
}
