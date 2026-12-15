export const brandColors = {
  navy: "#0B2245",
  marigold: "#F5A000",
  cream: "#FFF8EC",
  paper: "#FFFFFF",
  goldWash: "#FFF0CF",
  line: "#E9DEC9",
  muted: "#546278"
} as const;

export const cityCenterHubSlug = "ramanathapuram-city-center";
const stagingProjectUrl = "https://ylmsejecbgavymaqscjt.supabase.co";

export type Language = "en" | "ta";
const lotExpiryKinds = ["expiry", "use_by"] as const;
export type LotExpiryKind = (typeof lotExpiryKinds)[number];
type PrintedLotDates = {
  expiryKind?: LotExpiryKind;
  printedExpiry?: string;
  printedBestBefore?: string;
};

export type CatalogProduct = PrintedLotDates & {
  id: string;
  slug: string;
  nameEn: string;
  nameTa: string;
  packSize: string;
  pricePaise: number;
  category: "pantry" | "produce" | "household";
  imageUrl?: string;
  aliasesEn?: readonly string[];
  aliasesTa?: readonly string[];
  printedMrpPaise?: number;
  labelEn?: string;
  labelTa?: string;
};

export const catalogPackCopy = {
  en: {
    printedMrp: "Printed MRP",
    details: "Pack details",
    detailsFor: (name: string) => `Pack details for ${name}`
  },
  ta: {
    printedMrp: "பொதியில் அச்சிடப்பட்ட MRP",
    details: "பொதி விவரங்கள்",
    detailsFor: (name: string) => `${name} பொருளின் பொதி விவரங்கள்`
  }
};

export const lotDateCopy = {
  en: { expiry: "Expiry date", use_by: "Use by", bestBefore: "Best before" },
  ta: { expiry: "காலாவதி தேதி", use_by: "பயன்படுத்த வேண்டிய கடைசி நாள்", bestBefore: "சிறந்த பயன்பாட்டு நாள்" }
};

export function isPrintedLotDate(value: unknown): value is string {
  if (typeof value !== "string") return false;
  const match = /^([0-9]{4})-(0[1-9]|1[0-2])(?:-(0[1-9]|[12][0-9]|3[01]))?$/.exec(value);
  if (!match || match[0] !== value || match[1] === "0000") return false;
  if (!match[3]) return true;
  const year = Number(match[1]);
  const leapYear = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
  const monthLengths = [31, leapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return Number(match[3]) <= monthLengths[Number(match[2]) - 1];
}

export function isInventoryLotDateReference(value: unknown): value is string {
  return typeof value === "string" && /^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$/.exec(value)?.[0] === value;
}

function normalizeCatalogSearch(value: string) {
  return value.trim().toLowerCase().normalize("NFC");
}

export function filterCatalogProducts(products: readonly CatalogProduct[], { category, search, includePackSize = false }: {
  category: "all" | CatalogProduct["category"];
  search: string;
  includePackSize?: boolean;
}) {
  const query = normalizeCatalogSearch(search);
  return products.filter(product => {
    if (category !== "all" && product.category !== category) return false;
    if (!query) return true;
    return [product.nameEn, product.nameTa, ...(product.aliasesEn ?? []), ...(product.aliasesTa ?? []),
      ...(includePackSize ? [product.packSize] : [])].some(label => normalizeCatalogSearch(label).includes(query));
  });
}

export const maxProductImageUrlLength = 512;

const productImageUrl = /^https:\/\/(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}\/(?:[A-Za-z0-9._~!$&'()*+,;=:@/-]|%[A-Fa-f0-9]{2})+$/;
const privateProductImageHost = /^https:\/\/[^/]+\.(?:local|localhost|internal)\//i;

export function isProductImageUrl(value: string): boolean {
  return value.length <= maxProductImageUrlLength && value === value.trim() &&
    productImageUrl.test(value) && !privateProductImageHost.test(value);
}

export type CheckoutRequest = {
  latitude: number;
  longitude: number;
  items: { productId: string; quantity: number }[];
  requestId: string;
};

export type CheckoutReservation = {
  id: string;
  expiresAt: string;
  subtotalPaise: number;
  items: { productId: string; nameEn: string; nameTa: string; quantity: number; unitPricePaise: number }[];
};

export type DeliveryAddress = { addressLine: string; landmark: string };
export type CheckoutRequestWithAddress = CheckoutRequest & { deliveryAddress: DeliveryAddress };
export type CheckoutReservationWithAddress = CheckoutReservation & { deliveryAddress: DeliveryAddress };

export type CheckoutQuote = {
  quoteId: string;
  reservationId: string;
  pricingRevision: string;
  merchandisePaise: number;
  deliveryFeePaise: number;
  includedTaxPaise: number;
  additionalTaxPaise: number;
  payablePaise: number;
  currency: "INR";
  expiresAt: string;
  acceptedAt: string | null;
  cancellationPolicyRevision?: string | null;
  fullCancellationBeforePicking?: boolean;
};

export function isPilotCheckoutQuoteEnabled(databaseUrl?: string, pilotQuoteProjectUrl?: string) {
  const project = pilotQuoteProjectUrl?.trim();
  return Boolean(project && project !== stagingProjectUrl && databaseUrl?.trim() === project &&
    /^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(project));
}

export function isPilotFulfillmentEnabled(databaseUrl: string | undefined, pilotProjectUrl: string | undefined, optedIn: boolean) {
  return optedIn === true && databaseUrl === databaseUrl?.trim() &&
    isPilotCheckoutQuoteEnabled(databaseUrl, pilotProjectUrl);
}

export function isPilotSafetyCancellationEnabled(databaseUrl: string | undefined, pilotProjectUrl: string | undefined, optedIn: boolean) {
  return optedIn === true && databaseUrl === databaseUrl?.trim() &&
    isPilotCheckoutQuoteEnabled(databaseUrl, pilotProjectUrl);
}

export function quoteMatchesActiveReservation(
  quote: CheckoutQuote, reservation: Pick<CheckoutReservation, "id" | "subtotalPaise" | "expiresAt">, now = Date.now()
) {
  const expires = Date.parse(reservation.expiresAt);
  return quote.reservationId === reservation.id.toLowerCase() && quote.merchandisePaise === reservation.subtotalPaise &&
    compareCheckoutQuoteTimestamps(quote.expiresAt, reservation.expiresAt) === 0 && now < expires;
}

export function quoteAcceptanceMatchesOffer(offer: CheckoutQuote, accepted: CheckoutQuote) {
  return accepted.acceptedAt !== null && accepted.quoteId === offer.quoteId &&
    accepted.reservationId === offer.reservationId && accepted.pricingRevision === offer.pricingRevision &&
    accepted.merchandisePaise === offer.merchandisePaise && accepted.deliveryFeePaise === offer.deliveryFeePaise &&
    accepted.includedTaxPaise === offer.includedTaxPaise && accepted.additionalTaxPaise === offer.additionalTaxPaise &&
    accepted.payablePaise === offer.payablePaise && accepted.currency === offer.currency &&
    (accepted.cancellationPolicyRevision ?? null) === (offer.cancellationPolicyRevision ?? null) &&
    (accepted.fullCancellationBeforePicking ?? false) === (offer.fullCancellationBeforePicking ?? false) &&
    compareCheckoutQuoteTimestamps(accepted.expiresAt, offer.expiresAt) === 0;
}

export const pilotCheckoutQuoteCopy = {
  en: {
    title: "Review your total", merchandise: "Item subtotal", deliveryFee: "Delivery fee",
    additionalTax: "Additional tax", includedTax: "Tax included in prices", total: "Amount to pay",
    load: "Review total", loading: "Checking your total…", accept: "Accept total", accepting: "Confirming your total…",
    accepted: "Total accepted", unavailable: "Payment is currently unavailable.",
    expired: "This total has expired. Hold your items again to get a new total.",
    error: "We couldn’t confirm your total. Try again.", retry: "Try again",
    cancellationTerms: "You can cancel before picking starts for a full refund of the amount paid, including delivery fees and tax."
  },
  ta: {
    title: "செலுத்த வேண்டிய தொகையைச் சரிபாருங்கள்", merchandise: "பொருட்களின் மொத்தம்", deliveryFee: "விநியோகக் கட்டணம்",
    additionalTax: "கூடுதல் வரி", includedTax: "விலையில் உள்ள வரி", total: "செலுத்த வேண்டிய தொகை",
    load: "மொத்தத் தொகையைப் பார்க்க", loading: "மொத்தத் தொகையைச் சரிபார்க்கிறோம்…", accept: "மொத்தத் தொகையை ஏற்க",
    accepting: "மொத்தத் தொகையை உறுதிசெய்கிறோம்…", accepted: "மொத்தத் தொகை ஏற்கப்பட்டது",
    unavailable: "தற்போது பணம் செலுத்தும் வசதி இல்லை.",
    expired: "இந்தத் தொகை காலாவதியானது. புதிய தொகையைப் பெற பொருட்களை மீண்டும் ஒதுக்குங்கள்.",
    error: "உங்கள் மொத்தத் தொகையை உறுதிசெய்ய முடியவில்லை. மீண்டும் முயலுங்கள்.", retry: "மீண்டும் முயலுங்கள்",
    cancellationTerms: "பொருட்களை எடுக்கத் தொடங்கும் முன் ரத்து செய்தால், விநியோகக் கட்டணம் மற்றும் வரி உட்பட செலுத்திய முழுத் தொகையும் திரும்பக் கிடைக்கும்."
  }
} as const satisfies Record<Language, Record<string, string>>;

export type CheckoutPayment = {
  reservationId: string;
  status: "pending" | "confirmed" | "refund_required";
  orderId: string | null;
  amountPaise: number;
  currency: "INR";
  gateway: { keyId: string; orderId: string } | null;
};

export type CheckoutPaymentConfirmation = {
  reservationId: string;
  providerOrderId: string;
  providerPaymentId: string;
  providerSignature: string;
};

export type PilotCheckoutPaymentScope = Pick<CheckoutQuote, "reservationId" | "quoteId" | "payablePaise">;
export type PilotCheckoutPayment = CheckoutPayment & { mode: "live"; quoteId: string };

const orderStatuses = ["confirmed", "picking", "packed", "out_for_delivery", "delivered"] as const;
const operationsOverviewQueueKeys = [
  "confirmed", "picking", "packed", "out_for_delivery", "stock_discrepancies", "payment_review", "order_support"
] as const;
const deliveryDeadlineModes = ["razorpay_test", "sandbox"] as const;
const deliveryDeadlineOpenStatuses = ["confirmed", "picking", "packed", "out_for_delivery"] as const;
const captureWorkerSchedulerStates = ["active", "paused", "not_registered", "unavailable"] as const;
const hubRoles = ["picker", "dispatcher", "rider"] as const;
const fulfillmentActions = ["start_picking", "pack", "assign_rider", "dispatch", "deliver"] as const;
const cancellationRefundStatuses = ["pending", "processed", "failed", "not_required"] as const;
const pilotCancellationRefundStatuses = ["pending", "processed", "failed", "needs_review"] as const;
const pilotCancellationStockHoldReasons = [
  "missing_lot", "quantity_mismatch", "lot_retired", "lot_recalled", "catalog_disabled", "capacity_conflict", "lot_date_hold",
  "safety_withheld"
] as const;
const pilotOrderCancellationErrors = [
  "invalid_request", "unauthorized", "forbidden", "order_not_found", "not_cancelled",
  "not_cancellable", "cancellation_disabled", "refund_conflict", "refund_pending"
] as const;
const pilotSafetyOrderCancellationErrors = [
  ...pilotOrderCancellationErrors, "mfa_required", "request_conflict"
] as const;
const pilotLotSafetyHoldKinds = ["lot_date", "lot_recall"] as const;
const pilotSafetyHoldKinds = [...pilotLotSafetyHoldKinds, "stock_shortage"] as const;
const itemRefundStatuses = ["pending", "processed", "failed"] as const;
const captureReviewStatuses = ["needs_review", ...itemRefundStatuses] as const;
const captureRefundErrors = ["capture_refund_disabled", "refund_not_found", "refund_not_started", "forbidden", "unauthorized"] as const;
const stockDiscrepancyErrors = [
  "forbidden", "invalid_request", "stale_transition", "request_conflict",
  "discrepancy_already_reported", "insufficient_stock", "stock_discrepancy_open", "product_recall_hold", "lot_date_hold",
  "wrong_environment"
] as const;
const productRecallErrors = [
  "forbidden", "invalid_request", "request_conflict", "stale_transition",
  "lot_not_eligible", "lot_mismatch", "lot_confirmation_required", "product_recall_hold", "lot_date_hold", "stock_discrepancy_open", "wrong_environment",
  "invalid_inventory_lot_dates", "lot_dates_required", "lot_outside_sale_through", "lot_dates_unavailable", "lot_date_not_expired"
] as const;
const lotDateStatuses = ["untracked", "verified", "cutoff_passed", "missing_dates", "quarantined"] as const;
const reconciliationErrors = [
  "forbidden", "unauthorized", "invalid_request", "reconciliation_not_found",
  "reconciliation_disabled", "reconciliation_unavailable"
] as const;
const reconciliationCheckStatuses = ["matched", "needs_review", "mismatch"] as const;
const pilotSettlementErrors = [
  "settlement_disabled", "settlement_unavailable", "settlement_limit", "invalid_request", "forbidden", "unauthorized"
] as const;
const pilotSettlementRowKinds = ["payment", "refund", "other"] as const;
const pilotSettlementRowStatuses = ["matched", "needs_review", "pending"] as const;
const pilotSettlementReasons = [
  "ledger_conflict", "missing_refund", "value_mismatch", "adjustment", "on_hold", "awaiting_settlement", "batch_mismatch"
] as const;
const pilotSettlementBatchStatuses = ["created", "processed", "failed"] as const;
export const orderSupportCategories = ["missing_or_damaged", "delivery", "payment", "other"] as const;
const orderAftercareErrors = [
  "forbidden", "invalid_request", "request_conflict", "ticket_already_open", "aftercare_disabled"
] as const;
const checkoutControlErrors = [
  "forbidden", "invalid_request", "request_conflict", "stale_checkout_control",
  "service_area_unavailable", "checkout_state_unchanged", "wrong_environment"
] as const;
const checkoutWindowStatuses = ["open", "paused", "scheduled", "at_capacity", "closed", "delivery_unavailable"] as const;
const checkoutWindowActions = ["schedule", "cancel", "enable", "disable"] as const;
const checkoutWindowErrors = [
  "forbidden", "invalid_request", "request_conflict", "stale_capacity_policy", "window_overlap",
  "window_started", "window_not_found", "capacity_unchanged", "window_required", "legacy_holds_active"
] as const;
const accountDeletionErrors = [
  "account_unavailable", "recent_sign_in_required", "account_in_use", "request_conflict",
  "invalid_request", "unauthorized", "unavailable"
] as const;
const itemRefundReasons = ["missing", "damaged"] as const;
export const pilotItemRefundReasons = [...itemRefundReasons, "recalled"] as const;
const pilotItemRefundStatuses = [...itemRefundStatuses, "needs_review"] as const;
const fulfillmentNoticeKinds = ["stock_review", "recall_hold", "recall_notice", "lot_date_hold"] as const;
export const pilotReceiptNoticeCopy = {
  en: {
    stock_review: "We’re checking stock for your order.",
    recall_hold: "Your order is paused while we review a product recall. Use Order support for details.",
    recall_notice: "A product recall affects this order. Use Order support for details.",
    lot_date_hold: "Your order is paused while we check the dates on an item. Use Order support for details.",
    refundReview: "Refund under review"
  },
  ta: {
    stock_review: "இந்த ஆர்டருக்கான இருப்பைச் சரிபார்க்கிறோம்.",
    recall_hold: "பொருள் திரும்பப்பெறல் காரணமாக உங்கள் ஆர்டர் நிறுத்தப்பட்டுள்ளது. விவரங்களுக்கு ஆர்டர் உதவியைப் பயன்படுத்தவும்.",
    recall_notice: "பொருள் திரும்பப்பெறல் உங்கள் ஆர்டரைப் பாதிக்கிறது. விவரங்களுக்கு ஆர்டர் உதவியைப் பயன்படுத்தவும்.",
    lot_date_hold: "பொருளின் தேதிகளைச் சரிபார்க்கும் வரை உங்கள் ஆர்டர் நிறுத்தப்பட்டுள்ளது. விவரங்களுக்கு ஆர்டர் உதவியைப் பயன்படுத்தவும்.",
    refundReview: "மதிப்பாய்விலுள்ள திருப்புத் தொகை"
  }
} as const;
const itemRefundErrors = [
  "forbidden", "unauthorized", "item_refund_disabled", "not_refundable", "refund_not_found",
  "request_conflict", "refund_in_progress", "refund_quantity_exceeded", "refund_amount_exceeded", "refund_amount_too_small",
  "invalid_request", "refund_conflict", "refund_pending"
] as const;
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;

export type OrderStatus = (typeof orderStatuses)[number];
export type OperationsOverviewQueueKey = (typeof operationsOverviewQueueKeys)[number];
export type CaptureWorkerOverview = {
  pendingCount: number;
  dueCount: number;
  needsReviewCount: number;
  oldestPendingAt: string | null;
  schedulerState: (typeof captureWorkerSchedulerStates)[number];
  lastSuccessfulRunAt: string | null;
};
export type HubOperationsOverview = {
  observedAt: string;
  orderingOpen: boolean;
  queues: { key: OperationsOverviewQueueKey; count: number; oldestAt: string | null }[];
  captureWorker?: CaptureWorkerOverview;
};
export type DeliveryDeadlineMode = (typeof deliveryDeadlineModes)[number];
export type DeliveryDeadlineSample = {
  mode: DeliveryDeadlineMode;
  accepted: number;
  onTime: number;
  late: number;
  cancelled: number;
  openOverdue: number;
  openWithinWindow: number;
  unverified: number;
};
export type HubDeliveryDeadlines = {
  observedAt: string;
  serviceDate: string;
  deadlineMinutes: 20;
  unmeasuredAccepted: number;
  samples: DeliveryDeadlineSample[];
  overdue: {
    count: number;
    oldestDeadlineAt: string | null;
    orders: {
      orderReference: string;
      mode: DeliveryDeadlineMode;
      status: (typeof deliveryDeadlineOpenStatuses)[number];
      deadlineAt: string;
    }[];
  };
};
export type HubRole = (typeof hubRoles)[number];
export type FulfillmentAction = (typeof fulfillmentActions)[number];
export type CancellationRefundStatus = (typeof cancellationRefundStatuses)[number];
export type ItemRefundReason = (typeof itemRefundReasons)[number];
export type PilotItemRefundReason = (typeof pilotItemRefundReasons)[number];
export type ItemRefundErrorCode = (typeof itemRefundErrors)[number] | "unknown";
export type CaptureRefundErrorCode = (typeof captureRefundErrors)[number] | "unknown";
export type StockDiscrepancyErrorCode = (typeof stockDiscrepancyErrors)[number] | "unknown";
export type ProductRecallErrorCode = (typeof productRecallErrors)[number] | "unknown";

export type StagingAccountDeletionReceipt = { requestId: string; receiptSecret: string };
export type AccountDeletionErrorCode = (typeof accountDeletionErrors)[number] | "unknown";

export class AccountDeletionError extends Error {
  readonly code: AccountDeletionErrorCode;

  constructor(code: AccountDeletionErrorCode) {
    super(code);
    this.name = "AccountDeletionError";
    this.code = code;
  }
}

export type CheckoutControlRequest = {
  checkoutEnabled: boolean;
  expectedRevision: string;
  requestId: string;
  reason: string;
};
export type CheckoutControlEvent = { eventId: string; checkoutEnabled: boolean; reason: string; changedAt: string };
export type HubCheckoutControl = {
  checkoutEnabled: boolean;
  revision: string;
  canReopen: boolean;
  history: CheckoutControlEvent[];
};
export type CheckoutControlErrorCode = (typeof checkoutControlErrors)[number] | "unknown";

export class CheckoutControlError extends Error {
  readonly code: CheckoutControlErrorCode;

  constructor(code: CheckoutControlErrorCode) {
    super(code);
    this.name = "CheckoutControlError";
    this.code = code;
  }
}

export type CheckoutWindowStatus = (typeof checkoutWindowStatuses)[number];
export type CheckoutWindowAvailability =
  | { status: "scheduled"; opensAt: string }
  | { status: Exclude<CheckoutWindowStatus, "scheduled">; opensAt: null };
export type CheckoutWindow = {
  windowId: string;
  startsAt: string;
  endsAt: string;
  orderLimit: number;
  acceptedCount: number;
  heldCount: number;
  canCancel: boolean;
};
export type HubCheckoutWindows = {
  observedAt: string;
  revision: string;
  enforcementEnabled: boolean;
  availability: CheckoutWindowAvailability;
  windows: CheckoutWindow[];
  history: { eventId: string; action: (typeof checkoutWindowActions)[number]; reason: string; changedAt: string }[];
};
export type CheckoutWindowRequest = { expectedRevision: string; requestId: string; reason: string } & (
  | { action: "schedule"; startsAt: string; endsAt: string; orderLimit: number }
  | { action: "cancel"; windowId: string }
  | { action: "enable" | "disable" }
);
export type CheckoutWindowErrorCode = (typeof checkoutWindowErrors)[number] | "unknown";

export class CheckoutWindowError extends Error {
  readonly code: CheckoutWindowErrorCode;

  constructor(code: CheckoutWindowErrorCode) {
    super(code);
    this.name = "CheckoutWindowError";
    this.code = code;
  }
}

export type OrderSupportCategory = (typeof orderSupportCategories)[number];
export type OrderSupportRequest = { orderId: string; category: OrderSupportCategory; requestId: string };
export type OrderSupportTicket = {
  ticketId: string;
  orderId: string;
  category: OrderSupportCategory;
  status: "open" | "resolved";
  createdAt: string;
  resolvedAt: string | null;
};
export type OrderReceipt = {
  orderId: string;
  createdAt: string;
  status: OrderStatus | "cancelled";
  subtotalPaise: number;
  items: CheckoutReservation["items"];
  processedRefundPaise: number;
  pendingRefundPaise: number;
  failedRefundPaise: number;
  tickets: OrderSupportTicket[];
  fulfillmentNotice?: (typeof fulfillmentNoticeKinds)[number];
} & (
  { kind: "sandbox" | "razorpay_test" } |
  { kind: "razorpay_live"; currency: "INR"; deliveryFeePaise: number; includedTaxPaise: number;
    additionalTaxPaise: number; paidTotalPaise: number; reviewRefundPaise?: number }
);
export type HubOrderSupport = { tickets: OrderSupportTicket[]; totalCount: number };
export type OrderAftercareErrorCode = (typeof orderAftercareErrors)[number] | "unknown";

export class OrderAftercareError extends Error {
  readonly code: OrderAftercareErrorCode;

  constructor(code: OrderAftercareErrorCode) {
    super(code);
    this.name = "OrderAftercareError";
    this.code = code;
  }
}

export class PaymentReconciliationError extends Error {
  readonly code: (typeof reconciliationErrors)[number] | "unknown";

  constructor(code: PaymentReconciliationError["code"]) {
    super(code);
    this.name = "PaymentReconciliationError";
    this.code = code;
  }
}

export type ReconciliationEntry = {
  caseId: string;
  orderId: string | null;
  receivedAt: string;
  kind: "razorpay_test" | "sandbox";
  amountPaise: number;
  disposition: "confirmed" | "refund_required";
  processedRefundPaise: number;
  pendingRefundPaise: number;
  failedRefundPaise: number;
  needsReview: boolean;
};

export type PaymentReconciliation = {
  day: string;
  asOf: string;
  summary: {
    testCaptureCount: number;
    testCapturePaise: number;
    testProcessedRefundPaise: number;
    testPendingRefundPaise: number;
    testFailedRefundPaise: number;
    sandboxCount: number;
    sandboxNominalPaise: number;
    reviewCount: number;
  };
  entries: ReconciliationEntry[];
};

export type ReconciliationCheck = {
  caseId: string;
  status: (typeof reconciliationCheckStatuses)[number];
  checkedAt: string;
};

export class PilotSettlementError extends Error {
  readonly code: (typeof pilotSettlementErrors)[number] | "unknown";

  constructor(code: PilotSettlementError["code"]) {
    super(code);
    this.name = "PilotSettlementError";
    this.code = code;
  }
}

export type PilotSettlementRow = {
  kind: (typeof pilotSettlementRowKinds)[number];
  caseId: string;
  status: (typeof pilotSettlementRowStatuses)[number];
  reason: (typeof pilotSettlementReasons)[number] | null;
  grossPaise: number;
  feePaise: number;
  taxPaise: number;
  netPaise: number;
  settlementId: string | null;
};

export type PilotSettlementBatch = {
  id: string;
  utr: string | null;
  status: (typeof pilotSettlementBatchStatuses)[number];
  merchantAmountPaise: number;
  pilotNetPaise: number;
  unattributedNetPaise: number;
  mismatch: boolean;
};

export type PilotSettlementReport = {
  day: string;
  currency: "INR";
  rowCount: number;
  unattributedRowCount: number;
  unattributedNetPaise: number;
  rows: PilotSettlementRow[];
  batches: PilotSettlementBatch[];
};

export type InventoryLotReceipt = {
  productId: string;
  lotCode: string;
  supplier: string;
  units: number;
  expiryKind?: LotExpiryKind | null;
  printedExpiry?: string | null;
  printedBestBefore?: string | null;
  sellThroughOn?: string | null;
  dateEvidenceReference?: string | null;
};
export type InventoryLotQuarantine = { lotId: string; countedUnits: number; reference: string };
export type PickedLotConfirmation = { orderId: string; productId: string; lotCode: string };
export type FulfillmentLot = { productId: string; lotCode: string; quantity: number; pickVerified: boolean };
export type InventoryLot = PrintedLotDates & {
  lotId: string;
  productId: string;
  productName: string;
  lotCode: string;
  supplier: string;
  receivedUnits: number;
  receivedAt: string;
  active: boolean;
  storefrontEnabled: boolean;
  availableUnits: number;
  recallId: string | null;
  recallReason: string | null;
  recalledAt: string | null;
  quarantinedUnits: number | null;
  sellThroughOn?: string;
  dateEvidenceReference?: string;
  dateStatus?: (typeof lotDateStatuses)[number];
  dateQuarantinedUnits?: number;
  dateQuarantineRecordedUnits?: number;
  dateQuarantineReference?: string;
};
export type RecallOrder = { orderId: string; status: OrderStatus | "cancelled"; quantity: number; pickVerified: boolean };
export type RecallOrders = { orders: RecallOrder[]; totalCount: number; unverifiedCount: number };

export class ProductRecallError extends Error {
  readonly code: ProductRecallErrorCode;

  constructor(code: ProductRecallErrorCode) {
    super(code);
    this.name = "ProductRecallError";
    this.code = code;
  }
}

export type StockDiscrepancyRequest = {
  orderId: string;
  productId: string;
  missingUnits: number;
  requestId: string;
};

export type StockDiscrepancy = Omit<StockDiscrepancyRequest, "requestId"> & {
  caseId: string;
  nameEn: string;
  nameTa: string;
  status: "open" | "resolved";
  reportedAt: string;
  resolvedAt: string | null;
  stockBeforeUnits: number | null;
  stockAfterUnits: number | null;
};

export class StockDiscrepancyError extends Error {
  readonly code: StockDiscrepancyErrorCode;

  constructor(code: StockDiscrepancyErrorCode) {
    super(code);
    this.name = "StockDiscrepancyError";
    this.code = code;
  }
}

export type CaptureReview = {
  caseId: string;
  receivedAt: string;
  amountPaise: number;
  status: (typeof captureReviewStatuses)[number];
  orderId: string | null;
};

export class CaptureRefundError extends Error {
  readonly code: CaptureRefundErrorCode;

  constructor(code: CaptureRefundErrorCode) {
    super(code);
    this.name = "CaptureRefundError";
    this.code = code;
  }
}

export type ItemRefundRequest = { orderId: string; requestId: string; productId: string; quantity: number; reason: ItemRefundReason };
export type ItemRefund = Omit<ItemRefundRequest, "orderId"> & {
  refundId: string;
  status: (typeof itemRefundStatuses)[number];
  amountPaise: number;
};
export type ItemRefundOrder = {
  orderId: string;
  createdAt: string;
  subtotalPaise: number;
  items: CheckoutReservation["items"];
  refunds: ItemRefund[];
};

export type PilotItemRefundRequest = Omit<ItemRefundRequest, "reason"> & { reason: PilotItemRefundReason };
export type PilotItemRefund = Omit<ItemRefund, "reason" | "status"> & {
  reason: PilotItemRefundReason;
  status: (typeof pilotItemRefundStatuses)[number];
};
export type PilotItemRefundOrder = Omit<ItemRefundOrder, "items" | "refunds"> & {
  paidTotalPaise: number;
  items: (CheckoutReservation["items"][number] & { refundUnitPricePaise: number; refundReasons: PilotItemRefundReason[] })[];
  refunds: PilotItemRefund[];
};

export class ItemRefundError extends Error {
  readonly code: ItemRefundErrorCode;

  constructor(code: ItemRefundErrorCode) {
    super(code);
    this.name = "ItemRefundError";
    this.code = code;
  }
}

export type CancellationRefund = {
  orderId: string;
  cancelledAt: string;
  status: CancellationRefundStatus;
  amountPaise: number;
};

export type CustomerOrder = {
  id: string;
  reservationId: string;
  status: OrderStatus;
  subtotalPaise: number;
  createdAt: string;
  items: CheckoutReservation["items"];
};
export type AftercareOrder = Omit<CustomerOrder, "status"> & { status: OrderStatus | "cancelled" };
export type CustomerOrderWithAddress = CustomerOrder & { deliveryAddress: DeliveryAddress | null };
export type AftercareOrderWithAddress = AftercareOrder & { deliveryAddress: DeliveryAddress | null };
export type PilotCancellationRefundStatus = (typeof pilotCancellationRefundStatuses)[number];
export type PilotCancellationOrderWithAddress = AftercareOrderWithAddress & {
  canCancel: boolean;
  fullRefundAmountPaise: number | null;
  refundStatus: PilotCancellationRefundStatus | null;
  refundAmountPaise: number | null;
};
export type PilotOrderCancellation = {
  orderId: string;
  status: "cancelled";
  cancelledAt: string;
  refundStatus: PilotCancellationRefundStatus;
  refundAmountPaise: number;
};
export type PilotSafetyHoldKind = (typeof pilotSafetyHoldKinds)[number];
type PilotLotSafetyHoldKind = (typeof pilotLotSafetyHoldKinds)[number];
export type PilotSafetyOrderCancellationRequest = {
  orderId: string;
  requestId: string;
  incidentReference: string;
} & (
  { holdKind?: PilotLotSafetyHoldKind; stockCaseId?: never; expectedUpdatedAt?: never } |
  { holdKind: "stock_shortage"; stockCaseId: string; expectedUpdatedAt: string }
);
export type HubPilotSafetyHeldOrder = {
  orderId: string;
  status: Exclude<OrderStatus, "delivered">;
  updatedAt: string;
  amountPaise: number | null;
  currency: "INR" | null;
  policyEligible: boolean;
} & (
  { holdKind?: PilotLotSafetyHoldKind; stockCaseId?: never; stockCaseCount?: never } |
  { holdKind: "stock_shortage"; stockCaseId: string; stockCaseCount: number }
);
export type HubPilotSafetyRefundRecovery = PilotOrderCancellation & { retryable: boolean };
export type PilotCancellationStockHoldReason = (typeof pilotCancellationStockHoldReasons)[number];
export type HubPilotCancellationRefund = Omit<CancellationRefund, "status"> & {
  status: PilotCancellationRefundStatus;
  withheldItems: { productId: string; quantity: number; reason: PilotCancellationStockHoldReason }[];
};
export type PilotOrderCancellationErrorCode = (typeof pilotOrderCancellationErrors)[number] | "unknown";

export class PilotOrderCancellationError extends Error {
  readonly code: PilotOrderCancellationErrorCode;

  constructor(code: PilotOrderCancellationErrorCode) {
    super(code);
    this.name = "PilotOrderCancellationError";
    this.code = code;
  }
}

export type PilotSafetyOrderCancellationErrorCode = (typeof pilotSafetyOrderCancellationErrors)[number] | "unknown";

export class PilotSafetyOrderCancellationError extends Error {
  readonly code: PilotSafetyOrderCancellationErrorCode;

  constructor(code: PilotSafetyOrderCancellationErrorCode) {
    super(code);
    this.name = "PilotSafetyOrderCancellationError";
    this.code = code;
  }
}

export type FulfillmentUpdate = { id: string; status: OrderStatus; updatedAt: string; riderId: string | null };

export type FulfillmentOrder = FulfillmentUpdate & {
  createdAt: string;
  subtotalPaise: number;
  items: CheckoutReservation["items"];
  isTestOrder: boolean;
  isPaidPilotOrder?: boolean;
  stockDiscrepancy?: boolean;
  canReportStockDiscrepancy?: boolean;
  traceLots?: FulfillmentLot[];
  recallHold?: boolean;
  lotDateHold?: boolean;
  riderName: string | null;
  latitude: number | null;
  longitude: number | null;
  deliveryAddress: DeliveryAddress | null;
  allowedActions: FulfillmentAction[];
};

export type HubFulfillment = {
  roles: HubRole[];
  riders: { id: string; name: string }[];
  orders: FulfillmentOrder[];
};

export type FulfillmentRequest = {
  orderId: string;
  action: FulfillmentAction;
  requestId: string;
  riderId?: string;
  deliveryPin?: string;
};

export type DeliveryReassignmentRequest = {
  orderId: string;
  expectedRiderId: string;
  newRiderId: string;
  requestId: string;
  reason: string;
};

const knownCheckoutErrors = [
  "checkout_closed", "outside_zone", "invalid_basket", "stock_unavailable",
  "request_conflict", "reservation_expired", "hold_exists"
] as const;

export type CheckoutErrorCode = (typeof knownCheckoutErrors)[number] | "unknown";

export class CheckoutError extends Error {
  readonly code: CheckoutErrorCode;

  constructor(code: CheckoutErrorCode) {
    super(code);
    this.name = "CheckoutError";
    this.code = code;
  }
}

const checkoutQuoteErrors = [
  "checkout_closed", "forbidden", "quote_required", "quote_mismatch", "pricing_unavailable", "reservation_expired"
] as const;
export type CheckoutQuoteErrorCode = (typeof checkoutQuoteErrors)[number] | "unknown";

export class CheckoutQuoteError extends Error {
  readonly code: CheckoutQuoteErrorCode;

  constructor(code: CheckoutQuoteErrorCode) {
    super(code);
    this.name = "CheckoutQuoteError";
    this.code = code;
  }
}

const knownPaymentErrors = ["payment_disabled", "forbidden", "reservation_expired", "payment_pending"] as const;
const pilotPaymentErrors = [...knownPaymentErrors, "checkout_closed", "quote_required", "quote_mismatch",
  "payment_mismatch", "unauthorized", "invalid_request"] as const;
export type CheckoutPaymentErrorCode = (typeof pilotPaymentErrors)[number] | "unknown";

export class CheckoutPaymentError extends Error {
  readonly code: CheckoutPaymentErrorCode;
  readonly httpStatus?: number;

  constructor(code: CheckoutPaymentErrorCode, httpStatus?: number) {
    super(code);
    this.name = "CheckoutPaymentError";
    this.code = code;
    this.httpStatus = httpStatus;
  }
}

const fulfillmentErrors = [
  "forbidden", "invalid_request", "invalid_action", "stale_transition",
  "invalid_rider", "request_conflict", "pin_invalid", "pin_locked", "stock_discrepancy_open",
  "lot_confirmation_required", "product_recall_hold", "lot_date_hold", "fulfillment_disabled"
] as const;
export type FulfillmentErrorCode = (typeof fulfillmentErrors)[number] | "unknown";

export class FulfillmentError extends Error {
  readonly code: FulfillmentErrorCode;

  constructor(code: FulfillmentErrorCode) {
    super(code);
    this.name = "FulfillmentError";
    this.code = code;
  }
}

export const sampleCatalog: readonly CatalogProduct[] = [
  { id: "ponni-rice", slug: "ponni-rice", nameEn: "Ponni rice", nameTa: "பொன்னி அரிசி", packSize: "1 kg", pricePaise: 7900, category: "pantry" },
  { id: "toor-dal", slug: "toor-dal", nameEn: "Toor dal", nameTa: "துவரம் பருப்பு", packSize: "500 g", pricePaise: 8900, category: "pantry" },
  { id: "tomatoes", slug: "tomatoes", nameEn: "Tomatoes", nameTa: "தக்காளி", packSize: "500 g", pricePaise: 2800, category: "produce" },
  { id: "bananas", slug: "bananas", nameEn: "Robusta bananas", nameTa: "பச்சை வாழைப்பழம்", packSize: "6 pcs", pricePaise: 4800, category: "produce" },
  { id: "dishwashing-bar", slug: "dishwashing-bar", nameEn: "Dishwashing bar", nameTa: "பாத்திரம் தேய்க்கும் சோப்பு", packSize: "200 g", pricePaise: 2500, category: "household" },
  { id: "handwash", slug: "handwash", nameEn: "Handwash refill", nameTa: "கை கழுவும் திரவம்", packSize: "200 mL", pricePaise: 4900, category: "household" }
];

const currencyFormats = {
  en: new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", minimumFractionDigits: 0 }),
  ta: new Intl.NumberFormat("ta-IN", { style: "currency", currency: "INR", minimumFractionDigits: 0 })
};

export function formatPrice(pricePaise: number, language: Language = "en") {
  return currencyFormats[language].format(pricePaise / 100);
}

function isRecord(input: unknown): input is Record<string, unknown> {
  return typeof input === "object" && input !== null && !Array.isArray(input);
}

function isMember<T extends string>(value: unknown, choices: readonly T[]): value is T {
  return choices.some((choice) => choice === value);
}

function parseCatalogAliases(value: unknown): string[] {
  if (!Array.isArray(value) || value.length > 8) throw new Error("Invalid catalog response");
  return value.map(alias => {
    if (typeof alias !== "string" || /[\p{Cc}\p{Cs}]/u.test(alias)) throw new Error("Invalid catalog response");
    const text = alias.trim().normalize("NFC");
    if (!text || [...text].length > 80) throw new Error("Invalid catalog response");
    return text;
  });
}

function isCatalogPackLabel(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0 && value === value.normalize("NFC") &&
    [...value].length <= 1_000 && !/[\u0000-\u0008\u000b-\u001f\u007f-\u009f\p{Cs}]/u.test(value);
}

function parseCatalogPack(row: Record<string, unknown>, pricePaise: number) {
  const { printed_mrp_paise, label_en, label_ta } = row;
  if (printed_mrp_paise !== null && (typeof printed_mrp_paise !== "number" || !Number.isInteger(printed_mrp_paise) ||
      printed_mrp_paise < pricePaise || printed_mrp_paise > 2_147_483_647)) {
    throw new Error("Invalid catalog response");
  }

  const printedMrp = printed_mrp_paise === null ? {} : { printedMrpPaise: printed_mrp_paise };
  if (label_en === null && label_ta === null) return printedMrp;
  if (!isCatalogPackLabel(label_en) || !isCatalogPackLabel(label_ta)) throw new Error("Invalid catalog response");
  return { ...printedMrp, labelEn: label_en, labelTa: label_ta };
}

function parsePrintedLotDates(row: Record<string, unknown>): PrintedLotDates | null {
  const { expiry_kind, printed_expiry, printed_best_before } = row;
  if ((printed_expiry !== null && !isPrintedLotDate(printed_expiry)) ||
      (printed_best_before !== null && !isPrintedLotDate(printed_best_before)) ||
      (printed_expiry === null ? expiry_kind !== null : !isMember(expiry_kind, lotExpiryKinds))) return null;
  return {
    ...(isMember(expiry_kind, lotExpiryKinds) && { expiryKind: expiry_kind }),
    ...(printed_expiry !== null && { printedExpiry: printed_expiry }),
    ...(printed_best_before !== null && { printedBestBefore: printed_best_before })
  };
}

// The admin phone preview uses the same eligibility response and decoding as the storefront.
export function readStoreCatalog(data: unknown): CatalogProduct[] {
  if (!Array.isArray(data)) throw new Error("Invalid catalog response");
  return data.map(row => parseProduct(row, 5));
}

function parseProduct(row: unknown, version: 1 | 2 | 3 | 4 | 5): CatalogProduct {
  if (!isRecord(row)) throw new Error("Invalid catalog response");

  const { id, slug, name_en, name_ta, pack_size, price_paise, category, image_url, aliases_en, aliases_ta } = row;
  if (
    typeof id !== "string" || typeof slug !== "string" ||
    typeof name_en !== "string" || typeof name_ta !== "string" ||
    typeof pack_size !== "string" || typeof price_paise !== "number" ||
    !Number.isSafeInteger(price_paise) || price_paise <= 0 ||
    (category !== "pantry" && category !== "produce" && category !== "household")
  ) {
    throw new Error("Invalid catalog response");
  }

  const aliasesEn = version >= 3 ? parseCatalogAliases(aliases_en) : [];
  const aliasesTa = version >= 3 ? parseCatalogAliases(aliases_ta) : [];
  const printedDates = version >= 5 ? parsePrintedLotDates(row) : {};
  if (!printedDates) throw new Error("Invalid catalog response");
  return {
    id, slug, nameEn: name_en, nameTa: name_ta, packSize: pack_size, pricePaise: price_paise, category,
    ...(version >= 2 && typeof image_url === "string" && isProductImageUrl(image_url) && { imageUrl: image_url }),
    ...(aliasesEn.length > 0 && { aliasesEn }),
    ...(aliasesTa.length > 0 && { aliasesTa }),
    ...(version >= 4 && parseCatalogPack(row, price_paise)),
    ...printedDates
  };
}

function reservationRow(data: unknown): Record<string, unknown> {
  const row = Array.isArray(data) && data.length === 1 ? data[0] : undefined;
  if (!isRecord(row)) throw new CheckoutError("unknown");
  return row;
}

function parseReservation(row: Record<string, unknown>): CheckoutReservation {
  const { reservation_id, expires_at, subtotal_paise, items } = row;
  if (typeof reservation_id !== "string" || !reservation_id || typeof expires_at !== "string" ||
      !Number.isFinite(Date.parse(expires_at)) || typeof subtotal_paise !== "number" ||
      !Number.isSafeInteger(subtotal_paise) || subtotal_paise <= 0) {
    throw new CheckoutError("unknown");
  }
  return { id: reservation_id, expiresAt: expires_at, subtotalPaise: subtotal_paise, items: parseCheckoutItems(items, subtotal_paise) };
}

function reservationParameters(request: CheckoutRequest) {
  return {
    p_latitude: request.latitude,
    p_longitude: request.longitude,
    p_items: request.items.map(({ productId, quantity }) => ({ product_id: productId, quantity })),
    p_request_id: request.requestId
  };
}

function parseCheckoutItems(items: unknown, subtotalPaise: number): CheckoutReservation["items"] {
  if (!Array.isArray(items) || items.length === 0 || items.length > 50) {
    throw new CheckoutError("unknown");
  }

  const lines = items.map((item) => {
    if (!isRecord(item)) throw new CheckoutError("unknown");
    const { product_id, name_en, name_ta, quantity, unit_price_paise } = item;
    if (typeof product_id !== "string" || !product_id || typeof name_en !== "string" || typeof name_ta !== "string" ||
        typeof quantity !== "number" || !Number.isInteger(quantity) || quantity < 1 || quantity > 99 ||
        typeof unit_price_paise !== "number" || !Number.isSafeInteger(unit_price_paise) || unit_price_paise <= 0) {
      throw new CheckoutError("unknown");
    }
    return { productId: product_id, nameEn: name_en, nameTa: name_ta, quantity, unitPricePaise: unit_price_paise };
  });

  const sum = lines.reduce((total, item) => total + item.unitPricePaise * item.quantity, 0);
  if (sum !== subtotalPaise || new Set(lines.map((line) => line.productId)).size !== lines.length) {
    throw new CheckoutError("unknown");
  }
  return lines;
}

function parseCheckoutQuote(data: unknown, reservationId: string, quoteId?: string): CheckoutQuote {
  if (!isRecord(data)) throw new CheckoutQuoteError("unknown");
  const {
    quote_id, reservation_id, pricing_revision, merchandise_paise, delivery_fee_paise,
    included_tax_paise, additional_tax_paise, payable_paise, currency, expires_at, accepted_at,
    cancellation_policy_revision, full_cancellation_before_picking
  } = data;
  if (!isCheckoutQuoteUuid(quote_id) || reservation_id !== reservationId ||
      (quoteId !== undefined && quote_id !== quoteId) || !isCheckoutQuoteUuid(pricing_revision) ||
      !isCount(merchandise_paise) || merchandise_paise === 0 || !isCount(delivery_fee_paise) || !isCount(included_tax_paise) ||
      !isCount(additional_tax_paise) || !isCount(payable_paise) || payable_paise < 100 || currency !== "INR" ||
      !isCheckoutQuoteTimestamp(expires_at) || (accepted_at !== null && !isCheckoutQuoteTimestamp(accepted_at))) {
    throw new CheckoutQuoteError("unknown");
  }
  const merchandiseWithDeliveryPaise = merchandise_paise + delivery_fee_paise;
  if (included_tax_paise > merchandiseWithDeliveryPaise || payable_paise !== merchandiseWithDeliveryPaise + additional_tax_paise ||
      (quoteId !== undefined && accepted_at === null) ||
      (accepted_at !== null && compareCheckoutQuoteTimestamps(accepted_at, expires_at) >= 0)) {
    throw new CheckoutQuoteError("unknown");
  }
  const quote: CheckoutQuote = {
    quoteId: quote_id, reservationId, pricingRevision: pricing_revision, merchandisePaise: merchandise_paise,
    deliveryFeePaise: delivery_fee_paise, includedTaxPaise: included_tax_paise, additionalTaxPaise: additional_tax_paise,
    payablePaise: payable_paise, currency, expiresAt: expires_at, acceptedAt: accepted_at
  };
  if (cancellation_policy_revision === undefined && full_cancellation_before_picking === undefined) return quote;
  if (cancellation_policy_revision === null && full_cancellation_before_picking === false) {
    return { ...quote, cancellationPolicyRevision: null, fullCancellationBeforePicking: false };
  }
  if (isCheckoutQuoteUuid(cancellation_policy_revision) && full_cancellation_before_picking === true) {
    return { ...quote, cancellationPolicyRevision: cancellation_policy_revision, fullCancellationBeforePicking: true };
  }
  throw new CheckoutQuoteError("unknown");
}

function parsePayment(data: unknown, expectedReservation: string, live = false): CheckoutPayment {
  if (!isRecord(data)) throw new CheckoutPaymentError("unknown");
  const { reservationId, status, orderId, amountPaise, currency, gateway } = data;
  if (reservationId !== expectedReservation || currency !== "INR" || typeof amountPaise !== "number" ||
      !Number.isSafeInteger(amountPaise) || amountPaise < 100 ||
      (status !== "pending" && status !== "confirmed" && status !== "refund_required") ||
      (status === "confirmed" ? typeof orderId !== "string" || !orderId : orderId !== null)) {
    throw new CheckoutPaymentError("unknown");
  }
  let verifiedGateway: CheckoutPayment["gateway"] = null;
  if (gateway !== null) {
    if (status !== "pending" || !isRecord(gateway) ||
        typeof gateway.keyId !== "string" || !(live ? /^rzp_live_[A-Za-z0-9]+$/ : /^rzp_test_[A-Za-z0-9]+$/).test(gateway.keyId) ||
        typeof gateway.orderId !== "string" || !(live ? /^order_[A-Za-z0-9]{1,64}$/ : /^order_[A-Za-z0-9]+$/).test(gateway.orderId)) {
      throw new CheckoutPaymentError("unknown");
    }
    verifiedGateway = { keyId: gateway.keyId, orderId: gateway.orderId };
  }
  return {
    reservationId: expectedReservation, status, orderId: typeof orderId === "string" ? orderId : null, amountPaise, currency,
    gateway: verifiedGateway
  };
}

function parseAftercareOrder(row: unknown): AftercareOrder {
  if (!isRecord(row)) throw new CheckoutError("unknown");
  const { order_id, reservation_id, status, subtotal_paise, created_at, items } = row;
  if (typeof order_id !== "string" || !order_id || typeof reservation_id !== "string" || !reservation_id ||
      (!isMember(status, orderStatuses) && status !== "cancelled") ||
      typeof subtotal_paise !== "number" || !Number.isSafeInteger(subtotal_paise) ||
      subtotal_paise <= 0 || typeof created_at !== "string" || !Number.isFinite(Date.parse(created_at))) {
    throw new CheckoutError("unknown");
  }
  return { id: order_id, reservationId: reservation_id, status, subtotalPaise: subtotal_paise, createdAt: created_at,
    items: parseCheckoutItems(items, subtotal_paise) };
}

function parseCustomerOrder(row: unknown): CustomerOrder {
  const { status, ...order } = parseAftercareOrder(row);
  if (status === "cancelled") throw new CheckoutError("unknown");
  return { ...order, status };
}

function parsePilotCancellationOrder(row: unknown): Omit<PilotCancellationOrderWithAddress, "deliveryAddress"> {
  const order = parseAftercareOrder(row);
  if (!isRecord(row) || !isCheckoutQuoteUuid(order.id) || !isCheckoutQuoteUuid(order.reservationId)) {
    throw new PilotOrderCancellationError("unknown");
  }
  const { can_cancel, full_refund_amount_paise, refund_status, refund_amount_paise } = row;
  const minimumPaidAmount = Math.max(order.subtotalPaise, 100);
  if (typeof can_cancel !== "boolean" || (can_cancel && order.status !== "confirmed") ||
      (!can_cancel && full_refund_amount_paise !== null)) {
    throw new PilotOrderCancellationError("unknown");
  }
  const fullRefundAmountPaise = isCount(full_refund_amount_paise) && full_refund_amount_paise >= minimumPaidAmount
    ? full_refund_amount_paise : null;
  if (can_cancel && fullRefundAmountPaise === null) throw new PilotOrderCancellationError("unknown");
  const refundStatus = isMember(refund_status, pilotCancellationRefundStatuses) ? refund_status : null;
  const refundAmountPaise = isCount(refund_amount_paise) && refund_amount_paise >= minimumPaidAmount ? refund_amount_paise : null;
  if (refundStatus === null
    ? refund_status !== null || refund_amount_paise !== null
    : order.status !== "cancelled" || refundAmountPaise === null) {
    throw new PilotOrderCancellationError("unknown");
  }
  return { ...order, canCancel: can_cancel, fullRefundAmountPaise, refundStatus, refundAmountPaise };
}

function parseHubPilotCancellationRefund(row: unknown): HubPilotCancellationRefund {
  if (!isRecord(row)) throw new PilotOrderCancellationError("unknown");
  const { order_id, cancelled_at, refund_status, refund_amount_paise, withheld_items } = row;
  if (!isCheckoutQuoteUuid(order_id) || !isCheckoutQuoteTimestamp(cancelled_at) ||
      !isMember(refund_status, pilotCancellationRefundStatuses) || !isCount(refund_amount_paise) ||
      refund_amount_paise < 100 || !Array.isArray(withheld_items) || withheld_items.length > 50) {
    throw new PilotOrderCancellationError("unknown");
  }
  const withheldItems = withheld_items.map(item => {
    if (!isRecord(item)) throw new PilotOrderCancellationError("unknown");
    const { product_id, quantity, reason } = item;
    if (!isCheckoutQuoteUuid(product_id) || !isCount(quantity) || quantity < 1 || quantity > 99 ||
        !isMember(reason, pilotCancellationStockHoldReasons)) throw new PilotOrderCancellationError("unknown");
    return { productId: product_id, quantity, reason };
  });
  if (new Set(withheldItems.map(item => item.productId)).size !== withheldItems.length) {
    throw new PilotOrderCancellationError("unknown");
  }
  return { orderId: order_id, cancelledAt: cancelled_at, status: refund_status, amountPaise: refund_amount_paise, withheldItems };
}

function parsePilotOrderCancellationSummary(data: unknown, orderId: string): PilotOrderCancellation | null {
  if (!isRecord(data) || data.orderId !== orderId || data.status !== "cancelled" ||
      !isCheckoutQuoteTimestamp(data.cancelledAt) || !isMember(data.refundStatus, pilotCancellationRefundStatuses) ||
      !isCount(data.refundAmountPaise) || data.refundAmountPaise < 100) return null;
  return { orderId, status: "cancelled", cancelledAt: data.cancelledAt, refundStatus: data.refundStatus,
    refundAmountPaise: data.refundAmountPaise };
}

function parsePilotSafetyHeldOrder(row: unknown, version: 1 | 2 | 3): HubPilotSafetyHeldOrder {
  if (!isRecord(row)) throw new PilotSafetyOrderCancellationError("unknown");
  const { order_id, status, updated_at, amount_paise, currency, policy_eligible, hold_kind, stock_case_id,
    stock_case_count } = row;
  if (!isCheckoutQuoteUuid(order_id) || !isMember(status, orderStatuses) || status === "delivered" ||
      (version === 1 && (status === "confirmed" || status === "picking")) ||
      (version === 2 && !isMember(hold_kind, pilotLotSafetyHoldKinds)) ||
      (version === 3 && !isMember(hold_kind, pilotSafetyHoldKinds)) ||
      !isCheckoutQuoteTimestamp(updated_at) || typeof policy_eligible !== "boolean") {
    throw new PilotSafetyOrderCancellationError("unknown");
  }
  const price: Pick<HubPilotSafetyHeldOrder, "amountPaise" | "currency"> | null =
    amount_paise === null && currency === null && !policy_eligible ? { amountPaise: null, currency: null }
    : isCount(amount_paise) && amount_paise >= 100 && currency === "INR" ? { amountPaise: amount_paise, currency } : null;
  if (!price) throw new PilotSafetyOrderCancellationError("unknown");
  const order = { orderId: order_id, status, updatedAt: updated_at, policyEligible: policy_eligible, ...price };
  if (version === 1) return order;
  if (hold_kind === "stock_shortage") {
    if (version !== 3 || status !== "picking" || !isCheckoutQuoteUuid(stock_case_id) ||
        !isCount(stock_case_count) || stock_case_count < 1 || stock_case_count > 50) {
      throw new PilotSafetyOrderCancellationError("unknown");
    }
    return { ...order, holdKind: hold_kind, stockCaseId: stock_case_id, stockCaseCount: stock_case_count };
  }
  if (!isMember(hold_kind, pilotLotSafetyHoldKinds) || (version === 3 && (stock_case_id !== null || stock_case_count !== null))) {
    throw new PilotSafetyOrderCancellationError("unknown");
  }
  return { ...order, holdKind: hold_kind };
}

function parseFulfillmentUpdate(data: unknown): FulfillmentUpdate {
  if (!isRecord(data)) throw new FulfillmentError("unknown");
  const { order_id, status, updated_at, rider_id } = data;
  if (typeof order_id !== "string" || !order_id || !isMember(status, orderStatuses) ||
      typeof updated_at !== "string" || !Number.isFinite(Date.parse(updated_at)) ||
      (rider_id !== null && (typeof rider_id !== "string" || !rider_id))) {
    throw new FulfillmentError("unknown");
  }
  return { id: order_id, status, updatedAt: updated_at, riderId: rider_id };
}

// Match the whitespace and character limits enforced by reserve_checkout_v2.
const deliveryAddressOuterSpaces = /^[ \u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]+|[ \u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]+$/gu;
const invalidDeliveryAddressCharacters = /[\u0000-\u001f\u007f-\u009f\u2028-\u2029\ud800-\udfff]/u;

function normalizeAddressLine(value: string, maxCharacters: number): string | null {
  if (invalidDeliveryAddressCharacters.test(value)) return null;
  const trimmed = value.replace(deliveryAddressOuterSpaces, "");
  return trimmed && Array.from(trimmed).length <= maxCharacters ? trimmed : null;
}

export function normalizeDeliveryAddress(addressLine: string, landmark: string): DeliveryAddress | null {
  const line = normalizeAddressLine(addressLine, 160);
  const nearby = normalizeAddressLine(landmark, 120);
  return line && nearby ? { addressLine: line, landmark: nearby } : null;
}

function readDeliveryAddress(value: unknown, invalid: () => Error): DeliveryAddress | null {
  if (value == null) return null;
  if (!isRecord(value) || typeof value.address_line !== "string" || typeof value.landmark !== "string") {
    throw invalid();
  }
  return { addressLine: value.address_line, landmark: value.landmark };
}

function parseDeliveryAddress(value: unknown): DeliveryAddress | null {
  const address = readDeliveryAddress(value, () => new FulfillmentError("unknown"));
  if (address && (!address.addressLine.trim() || !address.landmark.trim())) throw new FulfillmentError("unknown");
  return address;
}

function parseCheckoutDeliveryAddress(row: unknown): DeliveryAddress | null {
  if (!isRecord(row) || !Object.hasOwn(row, "delivery_address")) throw new CheckoutError("unknown");
  const address = readDeliveryAddress(row.delivery_address, () => new CheckoutError("unknown"));
  if (!address) return null;
  const normalized = normalizeDeliveryAddress(address.addressLine, address.landmark);
  if (!normalized || normalized.addressLine !== address.addressLine || normalized.landmark !== address.landmark) {
    throw new CheckoutError("unknown");
  }
  return address;
}

function parseAddressedOrders<Order extends CustomerOrder | AftercareOrder>(rows: unknown, parseOrder: (row: unknown) => Order) {
  if (!Array.isArray(rows) || rows.length > 25) throw new CheckoutError("unknown");
  const orders = rows.map(row => ({ ...parseOrder(row), deliveryAddress: parseCheckoutDeliveryAddress(row) }));
  if (new Set(orders.map(order => order.id)).size !== orders.length) throw new CheckoutError("unknown");
  return orders;
}

function parseTraceLots(data: unknown, items: CheckoutReservation["items"]): FulfillmentLot[] {
  if (!Array.isArray(data) || data.length > items.length) throw new FulfillmentError("unknown");
  const lots = data.map(row => {
    if (!isRecord(row)) throw new FulfillmentError("unknown");
    const { product_id, lot_code, quantity, pick_verified } = row;
    if (typeof product_id !== "string" || typeof lot_code !== "string" || !lot_code.trim() ||
        typeof quantity !== "number" || typeof pick_verified !== "boolean" ||
        !items.some(item => item.productId === product_id && item.quantity === quantity)) {
      throw new FulfillmentError("unknown");
    }
    return { productId: product_id, lotCode: lot_code, quantity, pickVerified: pick_verified };
  });
  if (new Set(lots.map(lot => lot.productId)).size !== lots.length) throw new FulfillmentError("unknown");
  return lots;
}

function parseHubFulfillment(data: unknown, paidPilot = false): HubFulfillment {
  if (!isRecord(data) || !Array.isArray(data.roles) || !Array.isArray(data.riders) || !Array.isArray(data.orders)) {
    throw new FulfillmentError("unknown");
  }

  const roles = data.roles.map((role) => {
    if (!isMember(role, hubRoles)) throw new FulfillmentError("unknown");
    return role;
  });
  const riders = data.riders.map((rider) => {
    if (!isRecord(rider) || typeof rider.rider_id !== "string" || !rider.rider_id || typeof rider.name !== "string") {
      throw new FulfillmentError("unknown");
    }
    return { id: rider.rider_id, name: rider.name };
  });
  const orders = data.orders.map((row) => {
    const update = parseFulfillmentUpdate(row);
    if (!isRecord(row)) throw new FulfillmentError("unknown");
    const { created_at, subtotal_paise, items, is_test_order, rider_name, latitude, longitude, delivery_address,
      allowed_actions, stock_discrepancy, can_report_stock_discrepancy, trace_lots, recall_hold, lot_date_hold } = row;
    const validPoint = (latitude === null && longitude === null) ||
      (typeof latitude === "number" && Number.isFinite(latitude) && Math.abs(latitude) <= 90 &&
        typeof longitude === "number" && Number.isFinite(longitude) && Math.abs(longitude) <= 180);
    if (typeof created_at !== "string" || !Number.isFinite(Date.parse(created_at)) ||
        typeof subtotal_paise !== "number" || !Number.isSafeInteger(subtotal_paise) || subtotal_paise <= 0 ||
        (paidPilot && (row.is_paid_pilot_order !== true || is_test_order !== false)) ||
        (is_test_order !== undefined && typeof is_test_order !== "boolean") ||
        (stock_discrepancy !== undefined && typeof stock_discrepancy !== "boolean") ||
        (can_report_stock_discrepancy !== undefined && typeof can_report_stock_discrepancy !== "boolean") ||
        (recall_hold !== undefined && typeof recall_hold !== "boolean") ||
        (lot_date_hold !== undefined && typeof lot_date_hold !== "boolean") ||
        (rider_name != null && typeof rider_name !== "string") ||
        (delivery_address != null && (latitude === null || longitude === null)) ||
        !validPoint || !Array.isArray(allowed_actions)) {
      throw new FulfillmentError("unknown");
    }
    const allowedActions = allowed_actions.map((action) => {
      if (!isMember(action, fulfillmentActions)) throw new FulfillmentError("unknown");
      return action;
    });
    const parsedItems = parseCheckoutItems(items, subtotal_paise);
    const traceLots = trace_lots === undefined ? undefined : parseTraceLots(trace_lots, parsedItems);
    if (paidPilot && traceLots?.length && !roles.includes("picker")) throw new FulfillmentError("unknown");
    const packBlocked = stock_discrepancy || traceLots?.some(lot => !lot.pickVerified);
    const fulfillmentHeld = recall_hold || lot_date_hold;
    return { ...update, createdAt: created_at, subtotalPaise: subtotal_paise, items: parsedItems,
      isTestOrder: is_test_order ?? false, riderName: rider_name?.trim() || null,
      ...(paidPilot && { isPaidPilotOrder: true }),
      latitude: typeof latitude === "number" ? latitude : null, longitude: typeof longitude === "number" ? longitude : null,
      deliveryAddress: parseDeliveryAddress(delivery_address),
      allowedActions: fulfillmentHeld ? [] : packBlocked ? allowedActions.filter(action => action !== "pack") : allowedActions,
      ...(stock_discrepancy !== undefined && { stockDiscrepancy: stock_discrepancy }),
      ...(can_report_stock_discrepancy !== undefined && {
        canReportStockDiscrepancy: !fulfillmentHeld && can_report_stock_discrepancy && (paidPilot || is_test_order === true) &&
          update.status === "picking" && roles.includes("picker")
      }),
      ...(traceLots !== undefined && { traceLots }),
      ...(recall_hold !== undefined && { recallHold: recall_hold }),
      ...(lot_date_hold !== undefined && { lotDateHold: lot_date_hold }) };
  });
  return { roles, riders, orders };
}

function isCount(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function isTimestamp(value: unknown): value is string {
  return typeof value === "string" && Number.isFinite(Date.parse(value));
}

function isCheckoutQuoteUuid(value: unknown): value is string {
  return typeof value === "string" && value.length === 36 && uuid.test(value);
}

function isCheckoutQuoteTimestamp(value: unknown): value is string {
  return isTimestamp(value) && value === value.trim() && isServiceDate(value.slice(0, 10)) &&
    /^\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value);
}

function compareCheckoutQuoteTimestamps(first: string, second: string) {
  const milliseconds = Date.parse(first) - Date.parse(second);
  if (milliseconds !== 0) return milliseconds;
  const remainingMicroseconds = (value: string) => {
    const fraction = /\.(\d{1,6})(?:Z|[+-]\d{2}:\d{2})$/.exec(value)?.[1] ?? "";
    return Number(fraction.padEnd(6, "0").slice(3));
  };
  return remainingMicroseconds(first) - remainingMicroseconds(second);
}

function isMissingRpc(status: number, data: unknown) {
  return status === 404 && isRecord(data) && data.code === "PGRST202";
}

function parseCheckoutWindowAvailability(data: unknown): CheckoutWindowAvailability {
  if (!isRecord(data) || !isMember(data.status, checkoutWindowStatuses)) throw new CheckoutWindowError("unknown");
  const { status, opens_at } = data;
  if (status === "scheduled") {
    if (!isTimestamp(opens_at)) throw new CheckoutWindowError("unknown");
    return { status, opensAt: opens_at };
  }
  if (opens_at !== null) throw new CheckoutWindowError("unknown");
  return { status, opensAt: null };
}

function parseHubCheckoutWindows(data: unknown): HubCheckoutWindows {
  if (!isRecord(data)) throw new CheckoutWindowError("unknown");
  const { observed_at, revision, enforcement_enabled, availability, windows, history } = data;
  if (!isTimestamp(observed_at) || typeof revision !== "string" || !uuid.test(revision) ||
      typeof enforcement_enabled !== "boolean" || !Array.isArray(windows) || windows.length > 50 || !Array.isArray(history)) {
    throw new CheckoutWindowError("unknown");
  }
  const parsedWindows = windows.map(row => {
    if (!isRecord(row)) throw new CheckoutWindowError("unknown");
    const { window_id, starts_at, ends_at, order_limit, accepted_count, held_count, can_cancel } = row;
    if (typeof window_id !== "string" || !uuid.test(window_id) || !isTimestamp(starts_at) || !isTimestamp(ends_at) ||
        Date.parse(starts_at) >= Date.parse(ends_at) || !isCount(order_limit) || order_limit < 1 ||
        order_limit > 2147483647 || !isCount(accepted_count) || !isCount(held_count) || typeof can_cancel !== "boolean") {
      throw new CheckoutWindowError("unknown");
    }
    return { windowId: window_id, startsAt: starts_at, endsAt: ends_at, orderLimit: order_limit,
      acceptedCount: accepted_count, heldCount: held_count, canCancel: can_cancel };
  });
  const parsedHistory = history.map(row => {
    if (!isRecord(row)) throw new CheckoutWindowError("unknown");
    const { event_id, action, reason, changed_at } = row;
    const length = typeof reason === "string" ? [...reason].length : 0;
    if (typeof event_id !== "string" || !uuid.test(event_id) || !isMember(action, checkoutWindowActions) ||
        typeof reason !== "string" || length < 3 || length > 160 || !isTimestamp(changed_at)) {
      throw new CheckoutWindowError("unknown");
    }
    return { eventId: event_id, action, reason, changedAt: changed_at };
  });
  if (new Set(parsedWindows.map(({ windowId }) => windowId)).size !== parsedWindows.length ||
      new Set(parsedHistory.map(({ eventId }) => eventId)).size !== parsedHistory.length) {
    throw new CheckoutWindowError("unknown");
  }
  return { observedAt: observed_at, revision, enforcementEnabled: enforcement_enabled,
    availability: parseCheckoutWindowAvailability(availability), windows: parsedWindows, history: parsedHistory };
}

function parseCaptureWorkerOverview(data: unknown, observedAt: string): CaptureWorkerOverview {
  if (!isRecord(data)) throw new Error("Invalid capture worker overview");
  const { pending_count, due_count, needs_review_count, oldest_pending_at, scheduler_state, last_successful_run_at } = data;
  if (!isCount(pending_count) || !isCount(due_count) || due_count > pending_count || !isCount(needs_review_count) ||
      !isMember(scheduler_state, captureWorkerSchedulerStates) ||
      (pending_count === 0 ? oldest_pending_at !== null : !isTimestamp(oldest_pending_at)) ||
      (last_successful_run_at !== null && (
        scheduler_state === "unavailable" || scheduler_state === "not_registered" ||
        !isTimestamp(last_successful_run_at) || Date.parse(last_successful_run_at) > Date.parse(observedAt)
      ))) {
    throw new Error("Invalid capture worker overview");
  }
  return {
    pendingCount: pending_count, dueCount: due_count, needsReviewCount: needs_review_count,
    oldestPendingAt: typeof oldest_pending_at === "string" ? oldest_pending_at : null,
    schedulerState: scheduler_state, lastSuccessfulRunAt: last_successful_run_at
  };
}

function parseOperationsOverview(data: unknown, hasCaptureWorker: boolean): HubOperationsOverview {
  if (!isRecord(data)) throw new Error("Invalid operations overview");
  const { observed_at, ordering_open, queues } = data;
  if (!isTimestamp(observed_at) || typeof ordering_open !== "boolean" ||
      !Array.isArray(queues) || queues.length !== operationsOverviewQueueKeys.length) {
    throw new Error("Invalid operations overview");
  }
  const rows = operationsOverviewQueueKeys.map((key, index) => {
    const row = queues[index];
    if (!isRecord(row) || row.key !== key || !isCount(row.count) ||
        (row.count === 0 ? row.oldest_at !== null : !isTimestamp(row.oldest_at))) {
      throw new Error("Invalid operations overview queue");
    }
    return { key, count: row.count, oldestAt: typeof row.oldest_at === "string" ? row.oldest_at : null };
  });
  return {
    observedAt: observed_at, orderingOpen: ordering_open, queues: rows,
    ...(hasCaptureWorker && { captureWorker: parseCaptureWorkerOverview(data.capture_worker, observed_at) })
  };
}

export function formatIstServiceDate(value: Date): string {
  const formatter = new Intl.DateTimeFormat("en-IN", {
    timeZone: "Asia/Kolkata", year: "numeric", month: "2-digit", day: "2-digit"
  });
  const parts = Object.fromEntries(formatter.formatToParts(value).map(({ type, value }) => [type, value]));
  return `${parts.year.padStart(4, "0")}-${parts.month}-${parts.day}`;
}

function isServiceDate(value: unknown): value is string {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value) || value.startsWith("0000")) return false;
  const midnight = `${value}T00:00:00Z`;
  return isTimestamp(midnight) && new Date(midnight).toISOString().slice(0, 10) === value;
}

function isDeliveryDeadlineTimestamp(value: unknown): value is string {
  return isTimestamp(value) && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(value);
}

function parseDeliveryDeadlineSample(data: unknown, mode: DeliveryDeadlineMode): DeliveryDeadlineSample {
  if (!isRecord(data) || Object.keys(data).length !== 8 || data.mode !== mode) {
    throw new Error("Invalid delivery deadline sample");
  }
  const { accepted, on_time, late, cancelled, open_overdue, open_within_window, unverified } = data;
  if (!isCount(accepted) || !isCount(on_time) || !isCount(late) || !isCount(cancelled) ||
      !isCount(open_overdue) || !isCount(open_within_window) || !isCount(unverified) ||
      accepted !== on_time + late + cancelled + open_overdue + open_within_window + unverified) {
    throw new Error("Invalid delivery deadline counts");
  }
  return { mode, accepted, onTime: on_time, late, cancelled, openOverdue: open_overdue, openWithinWindow: open_within_window, unverified };
}

function parseDeliveryDeadlineBacklog(data: unknown, observedAt: string): HubDeliveryDeadlines["overdue"] {
  if (!isRecord(data) || Object.keys(data).length !== 3) throw new Error("Invalid overdue deliveries");
  const { count, oldest_deadline_at, orders } = data;
  if (!isCount(count) || !Array.isArray(orders) || orders.length !== Math.min(count, 10) ||
      (count === 0 ? oldest_deadline_at !== null : !isDeliveryDeadlineTimestamp(oldest_deadline_at))) {
    throw new Error("Invalid overdue deliveries");
  }
  const observed = Date.parse(observedAt);
  const oldest = Date.parse(typeof oldest_deadline_at === "string" ? oldest_deadline_at : observedAt);
  const parsed = orders.map(data => {
    if (!isRecord(data) || Object.keys(data).length !== 4) throw new Error("Invalid overdue delivery");
    const { order_reference, mode, status, deadline_at } = data;
    if (typeof order_reference !== "string" || !/^[0-9A-F]{8}$/.test(order_reference) ||
        !isMember(mode, deliveryDeadlineModes) || !isMember(status, deliveryDeadlineOpenStatuses) ||
        !isDeliveryDeadlineTimestamp(deadline_at) || Date.parse(deadline_at) > observed || Date.parse(deadline_at) < oldest) {
      throw new Error("Invalid overdue delivery");
    }
    return { orderReference: order_reference, mode, status, deadlineAt: deadline_at };
  });
  if (parsed.length && Date.parse(parsed[0].deadlineAt) !== oldest) throw new Error("Invalid oldest delivery deadline");
  return { count, oldestDeadlineAt: typeof oldest_deadline_at === "string" ? oldest_deadline_at : null, orders: parsed };
}

function parseHubDeliveryDeadlines(data: unknown, selectedDate: string | null): HubDeliveryDeadlines {
  if (!isRecord(data) || Object.keys(data).length !== 6) throw new Error("Invalid delivery deadlines");
  const { observed_at, service_date, deadline_minutes, unmeasured_accepted, samples, overdue } = data;
  if (!isDeliveryDeadlineTimestamp(observed_at) || !isServiceDate(service_date) ||
      deadline_minutes !== 20 || !isCount(unmeasured_accepted) || !Array.isArray(samples) ||
      samples.length !== deliveryDeadlineModes.length) {
    throw new Error("Invalid delivery deadlines");
  }
  const observedDay = formatIstServiceDate(new Date(observed_at));
  if (service_date !== (selectedDate ?? observedDay) || service_date > observedDay) throw new Error("Invalid service date");
  return { observedAt: observed_at, serviceDate: service_date, deadlineMinutes: deadline_minutes,
    unmeasuredAccepted: unmeasured_accepted,
    samples: deliveryDeadlineModes.map((mode, index) => parseDeliveryDeadlineSample(samples[index], mode)),
    overdue: parseDeliveryDeadlineBacklog(overdue, observed_at) };
}

function parseCheckoutControl(data: unknown): HubCheckoutControl {
  if (!isRecord(data)) throw new CheckoutControlError("unknown");
  const { checkout_enabled, revision, can_reopen, history } = data;
  if (typeof checkout_enabled !== "boolean" || typeof revision !== "string" || !uuid.test(revision) ||
      typeof can_reopen !== "boolean" || !Array.isArray(history) || history.length > 10) {
    throw new CheckoutControlError("unknown");
  }
  const events = history.map(row => {
    if (!isRecord(row)) throw new CheckoutControlError("unknown");
    const { event_id, checkout_enabled, reason, changed_at } = row;
    const reasonLength = typeof reason === "string" ? [...reason].length : 0;
    if (typeof event_id !== "string" || !uuid.test(event_id) || typeof checkout_enabled !== "boolean" ||
        typeof reason !== "string" || reasonLength < 3 || reasonLength > 160 || !isTimestamp(changed_at)) {
      throw new CheckoutControlError("unknown");
    }
    return { eventId: event_id, checkoutEnabled: checkout_enabled, reason, changedAt: changed_at };
  });
  if (new Set(events.map(event => event.eventId)).size !== events.length) throw new CheckoutControlError("unknown");
  return { checkoutEnabled: checkout_enabled, revision, canReopen: can_reopen, history: events };
}

function parseSupportTicket(row: unknown): OrderSupportTicket {
  if (!isRecord(row)) throw new OrderAftercareError("unknown");
  const { ticket_id, order_id, category, status, created_at, resolved_at } = row;
  if (typeof ticket_id !== "string" || !uuid.test(ticket_id) || typeof order_id !== "string" || !uuid.test(order_id) ||
      !isMember(category, orderSupportCategories) || (status !== "open" && status !== "resolved") ||
      !isTimestamp(created_at) || (status === "open" ? resolved_at !== null :
        !isTimestamp(resolved_at) || Date.parse(resolved_at) < Date.parse(created_at))) {
    throw new OrderAftercareError("unknown");
  }
  return { ticketId: ticket_id, orderId: order_id, category, status, createdAt: created_at,
    resolvedAt: typeof resolved_at === "string" ? resolved_at : null };
}

function parseOrderReceipt(row: unknown, orderId: string, pilot: boolean): OrderReceipt {
  if (!isRecord(row)) throw new OrderAftercareError("unknown");
  const { order_id, status, created_at, kind, subtotal_paise, items, processed_refund_paise,
    pending_refund_paise, failed_refund_paise, tickets, fulfillment_notice } = row;
  if (order_id !== orderId || (!isMember(status, orderStatuses) && status !== "cancelled") || !isTimestamp(created_at) ||
      (pilot ? kind !== "razorpay_live" : kind !== "sandbox" && kind !== "razorpay_test") ||
      !isCount(subtotal_paise) || subtotal_paise < (pilot ? 1 : 100) ||
      !isCount(processed_refund_paise) || !isCount(pending_refund_paise) || !isCount(failed_refund_paise) ||
      !Array.isArray(tickets)) throw new OrderAftercareError("unknown");
  const support = tickets.map(parseSupportTicket);
  if (support.some(ticket => ticket.orderId !== orderId) || new Set(support.map(ticket => ticket.ticketId)).size !== support.length) {
    throw new OrderAftercareError("unknown");
  }
  const base = { orderId, status, createdAt: created_at, subtotalPaise: subtotal_paise,
    items: parseCheckoutItems(items, subtotal_paise), processedRefundPaise: processed_refund_paise,
    pendingRefundPaise: pending_refund_paise, failedRefundPaise: failed_refund_paise, tickets: support,
    ...((fulfillment_notice === "lot_date_hold" || (pilot && isMember(fulfillment_notice, fulfillmentNoticeKinds))) &&
      { fulfillmentNotice: fulfillment_notice }) } as const;
  if (kind === "sandbox" || kind === "razorpay_test") return { ...base, kind };

  const { currency, delivery_fee_paise, included_tax_paise, additional_tax_paise, paid_total_paise,
    review_refund_paise = 0 } = row;
  if (kind !== "razorpay_live" || currency !== "INR" || !isCount(delivery_fee_paise) ||
      !isCount(included_tax_paise) || !isCount(additional_tax_paise) || !isCount(paid_total_paise) ||
      paid_total_paise < 100 || subtotal_paise + delivery_fee_paise + additional_tax_paise !== paid_total_paise ||
      included_tax_paise > subtotal_paise + delivery_fee_paise ||
      !isCount(review_refund_paise) || processed_refund_paise + pending_refund_paise + review_refund_paise > paid_total_paise ||
      failed_refund_paise > paid_total_paise) {
    throw new OrderAftercareError("unknown");
  }
  return { ...base, kind, currency, deliveryFeePaise: delivery_fee_paise, includedTaxPaise: included_tax_paise,
    additionalTaxPaise: additional_tax_paise, paidTotalPaise: paid_total_paise,
    ...(row.review_refund_paise !== undefined && { reviewRefundPaise: review_refund_paise }) };
}

function parseReconciliationEntry(row: unknown): ReconciliationEntry {
  if (!isRecord(row)) throw new PaymentReconciliationError("unknown");
  const { case_id, order_id, received_at, kind, amount_paise, disposition, processed_refund_paise, pending_refund_paise,
    failed_refund_paise, needs_review } = row;
  if (typeof case_id !== "string" || !uuid.test(case_id) ||
      (order_id !== null && (typeof order_id !== "string" || !uuid.test(order_id))) ||
      !isTimestamp(received_at) || (kind !== "razorpay_test" && kind !== "sandbox") ||
      !isCount(amount_paise) || amount_paise < 100 ||
      (disposition !== "confirmed" && disposition !== "refund_required") ||
      !isCount(processed_refund_paise) || !isCount(pending_refund_paise) || !isCount(failed_refund_paise) ||
      typeof needs_review !== "boolean") throw new PaymentReconciliationError("unknown");
  return { caseId: case_id, orderId: order_id, receivedAt: received_at, kind, amountPaise: amount_paise, disposition,
    processedRefundPaise: processed_refund_paise, pendingRefundPaise: pending_refund_paise,
    failedRefundPaise: failed_refund_paise, needsReview: needs_review };
}

function parsePaymentReconciliation(data: unknown, day: string): PaymentReconciliation {
  if (!isRecord(data) || data.day !== day || !isTimestamp(data.as_of) || !isRecord(data.summary) ||
      !Array.isArray(data.entries) || data.entries.length > 25) throw new PaymentReconciliationError("unknown");
  const { test_capture_count, test_capture_paise, test_processed_refund_paise, test_pending_refund_paise,
    test_failed_refund_paise, sandbox_count, sandbox_nominal_paise, review_count } = data.summary;
  if (!isCount(test_capture_count) || !isCount(test_capture_paise) || !isCount(test_processed_refund_paise) ||
      !isCount(test_pending_refund_paise) || !isCount(test_failed_refund_paise) ||
      !isCount(sandbox_count) || !isCount(sandbox_nominal_paise) || !isCount(review_count) ||
      data.entries.length > test_capture_count + sandbox_count || review_count > test_capture_count + sandbox_count) {
    throw new PaymentReconciliationError("unknown");
  }
  const entries = data.entries.map(parseReconciliationEntry);
  if (new Set(entries.map(entry => entry.caseId)).size !== entries.length) throw new PaymentReconciliationError("unknown");
  return { day, asOf: data.as_of, summary: { testCaptureCount: test_capture_count, testCapturePaise: test_capture_paise,
    testProcessedRefundPaise: test_processed_refund_paise, testPendingRefundPaise: test_pending_refund_paise,
    testFailedRefundPaise: test_failed_refund_paise, sandboxCount: sandbox_count,
    sandboxNominalPaise: sandbox_nominal_paise, reviewCount: review_count }, entries };
}

function isSettlementId(value: unknown): value is string {
  return typeof value === "string" && value === value.trim() && /^setl_[A-Za-z0-9]{1,64}$/.test(value);
}

function isSignedPaise(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value);
}

function parsePilotSettlementRow(row: unknown): PilotSettlementRow {
  if (!isRecord(row)) throw new PilotSettlementError("unknown");
  const { kind, caseId, status, reason, grossPaise, feePaise, taxPaise, netPaise, settlementId } = row;
  if (!isMember(kind, pilotSettlementRowKinds) || !isCheckoutQuoteUuid(caseId) ||
      !isMember(status, pilotSettlementRowStatuses) ||
      (reason !== null && !isMember(reason, pilotSettlementReasons)) ||
      (status === "matched" ? reason !== null || settlementId === null : reason === null) ||
      (settlementId !== null && !isSettlementId(settlementId)) ||
      !isCount(grossPaise) || !isCount(feePaise) || !isCount(taxPaise) || !isSignedPaise(netPaise)) {
    throw new PilotSettlementError("unknown");
  }
  return { kind, caseId, status, reason, grossPaise, feePaise, taxPaise, netPaise, settlementId };
}

function parsePilotSettlementBatch(batch: unknown): PilotSettlementBatch {
  if (!isRecord(batch)) throw new PilotSettlementError("unknown");
  const { id, utr, status, merchantAmountPaise, pilotNetPaise, unattributedNetPaise, mismatch } = batch;
  if (!isSettlementId(id) ||
      (utr !== null && (typeof utr !== "string" || utr !== utr.trim() || !/^[A-Za-z0-9_-]{1,64}$/.test(utr))) ||
      !isMember(status, pilotSettlementBatchStatuses) || !isCount(merchantAmountPaise) ||
      !isSignedPaise(pilotNetPaise) || !isSignedPaise(unattributedNetPaise) || typeof mismatch !== "boolean" ||
      (status === "processed" && !mismatch && BigInt(merchantAmountPaise) !== BigInt(pilotNetPaise) + BigInt(unattributedNetPaise))) {
    throw new PilotSettlementError("unknown");
  }
  return { id, utr, status, merchantAmountPaise, pilotNetPaise, unattributedNetPaise, mismatch };
}

function parsePilotSettlementReport(data: unknown, day: string): PilotSettlementReport {
  if (!isRecord(data) || data.day !== day || data.currency !== "INR" ||
      !isCount(data.rowCount) || data.rowCount > 500 || !isCount(data.unattributedRowCount) ||
      !isSignedPaise(data.unattributedNetPaise) || !Array.isArray(data.rows) ||
      (data.rows.length === 0 && data.rowCount !== 0) || (data.unattributedRowCount === 0 && data.unattributedNetPaise !== 0) ||
      data.rows.length + data.unattributedRowCount !== data.rowCount ||
      !Array.isArray(data.batches) || data.batches.length > 20) throw new PilotSettlementError("unknown");

  const rows = data.rows.map(parsePilotSettlementRow);
  const batches = data.batches.map(parsePilotSettlementBatch);
  const batchesById = new Map(batches.map(batch => [batch.id, batch]));
  const linkedTotals = new Map<string, bigint>();
  for (const row of rows) {
    if (!row.settlementId) continue;
    const batch = batchesById.get(row.settlementId);
    if (!batch || (row.status === "matched" && (batch.status !== "processed" || !batch.utr || batch.mismatch))) {
      throw new PilotSettlementError("unknown");
    }
    linkedTotals.set(batch.id, (linkedTotals.get(batch.id) ?? 0n) + BigInt(row.netPaise));
  }
  if (batchesById.size !== batches.length ||
      batches.some(batch => linkedTotals.get(batch.id) !== BigInt(batch.pilotNetPaise)) ||
      batches.reduce((sum, batch) => sum + BigInt(batch.unattributedNetPaise), 0n) !== BigInt(data.unattributedNetPaise)) {
    throw new PilotSettlementError("unknown");
  }
  return { day, currency: "INR", rowCount: data.rowCount, unattributedRowCount: data.unattributedRowCount,
    unattributedNetPaise: data.unattributedNetPaise, rows, batches };
}

function parseInventoryLotDates(row: Record<string, unknown>) {
  const printedDates = parsePrintedLotDates(row);
  const { sell_through_on, date_evidence_reference, date_status, date_quarantined_units,
    date_quarantine_recorded_units, date_quarantine_reference } = row;
  if (!printedDates || !isMember(date_status, lotDateStatuses)) throw new ProductRecallError("unknown");

  const dateStatus = { dateStatus: date_status };
  if (!(printedDates.printedExpiry || printedDates.printedBestBefore)) {
    if ((date_status !== "untracked" && date_status !== "missing_dates") ||
        sell_through_on !== null || date_evidence_reference !== null ||
        date_quarantined_units !== null || date_quarantine_recorded_units !== null ||
        date_quarantine_reference !== null) throw new ProductRecallError("unknown");
    return dateStatus;
  }
  if (date_status === "untracked" || date_status === "missing_dates" ||
      !isPrintedLotDate(sell_through_on) || sell_through_on.length !== 10 ||
      !isInventoryLotDateReference(date_evidence_reference)) throw new ProductRecallError("unknown");

  const verified = { ...dateStatus, ...printedDates, sellThroughOn: sell_through_on, dateEvidenceReference: date_evidence_reference };
  if (date_status !== "quarantined") {
    if (date_quarantined_units !== null || date_quarantine_recorded_units !== null ||
        date_quarantine_reference !== null) throw new ProductRecallError("unknown");
    return verified;
  }
  if (!isCount(date_quarantined_units) || !isCount(date_quarantine_recorded_units) ||
      !isInventoryLotDateReference(date_quarantine_reference)) throw new ProductRecallError("unknown");
  return {
    ...verified, dateQuarantinedUnits: date_quarantined_units, dateQuarantineRecordedUnits: date_quarantine_recorded_units,
    dateQuarantineReference: date_quarantine_reference
  };
}

function parseInventoryLot(row: unknown, includeDates = false): InventoryLot {
  if (!isRecord(row)) throw new ProductRecallError("unknown");
  const {
    lot_id, product_id, product_name, lot_code, supplier, received_units, received_at, active,
    storefront_enabled, available_units, recall_id, recall_reason, recalled_at, quarantined_units
  } = row;
  if (typeof lot_id !== "string" || !uuid.test(lot_id) || typeof product_id !== "string" || !uuid.test(product_id) ||
      typeof product_name !== "string" || !product_name.trim() || typeof lot_code !== "string" || !lot_code.trim() ||
      typeof supplier !== "string" || !supplier.trim() || !isCount(received_units) || received_units === 0 ||
      !isTimestamp(received_at) || typeof active !== "boolean" || typeof storefront_enabled !== "boolean" ||
      !isCount(available_units)) throw new ProductRecallError("unknown");
  if (recall_id === null) {
    if (recall_reason !== null || recalled_at !== null || quarantined_units !== null) throw new ProductRecallError("unknown");
  } else if (typeof recall_id !== "string" || !uuid.test(recall_id) || typeof recall_reason !== "string" ||
      !recall_reason.trim() || !isTimestamp(recalled_at) || !isCount(quarantined_units)) {
    throw new ProductRecallError("unknown");
  }
  return { lotId: lot_id, productId: product_id, productName: product_name, lotCode: lot_code, supplier,
    receivedUnits: received_units, receivedAt: received_at, active, storefrontEnabled: storefront_enabled,
    availableUnits: available_units, recallId: recall_id, recallReason: recall_reason, recalledAt: recalled_at,
    quarantinedUnits: quarantined_units, ...(includeDates && parseInventoryLotDates(row)) };
}

function parseRecallOrders(data: unknown): RecallOrders {
  if (!isRecord(data) || !Array.isArray(data.orders) || data.orders.length > 25 ||
      !isCount(data.total_count) || !isCount(data.unverified_count) || data.orders.length > data.total_count) {
    throw new ProductRecallError("unknown");
  }
  const orders = data.orders.map((row): RecallOrder => {
    if (!isRecord(row)) throw new ProductRecallError("unknown");
    const { order_id, status, quantity, pick_verified } = row;
    if (typeof order_id !== "string" || !uuid.test(order_id) ||
        (!isMember(status, orderStatuses) && status !== "cancelled") || !isCount(quantity) || quantity === 0 ||
        typeof pick_verified !== "boolean") throw new ProductRecallError("unknown");
    return { orderId: order_id, status, quantity, pickVerified: pick_verified };
  });
  if (new Set(orders.map(order => order.orderId)).size !== orders.length) throw new ProductRecallError("unknown");
  return { orders, totalCount: data.total_count, unverifiedCount: data.unverified_count };
}

function parseStockDiscrepancy(row: unknown): StockDiscrepancy {
  if (!isRecord(row)) throw new StockDiscrepancyError("unknown");
  const { case_id, order_id, product_id, name_en, name_ta, missing_units, status, reported_at, resolved_at,
    stock_before_units, stock_after_units } = row;
  if (typeof case_id !== "string" || !uuid.test(case_id) || typeof order_id !== "string" || !uuid.test(order_id) ||
      typeof product_id !== "string" || !uuid.test(product_id) || typeof name_en !== "string" || !name_en.trim() ||
      typeof name_ta !== "string" || !name_ta.trim() || typeof missing_units !== "number" ||
      !Number.isInteger(missing_units) || missing_units < 1 || missing_units > 99 ||
      (status !== "open" && status !== "resolved") ||
      typeof reported_at !== "string" || !Number.isFinite(Date.parse(reported_at))) {
    throw new StockDiscrepancyError("unknown");
  }
  if (status === "open") {
    if (resolved_at !== null || stock_before_units !== null || stock_after_units !== null) {
      throw new StockDiscrepancyError("unknown");
    }
  } else if (typeof resolved_at !== "string" || !Number.isFinite(Date.parse(resolved_at)) ||
      Date.parse(resolved_at) < Date.parse(reported_at) ||
      typeof stock_before_units !== "number" || !Number.isSafeInteger(stock_before_units) ||
      typeof stock_after_units !== "number" || !Number.isSafeInteger(stock_after_units) || stock_after_units < 0 ||
      stock_before_units - stock_after_units !== missing_units) {
    throw new StockDiscrepancyError("unknown");
  }
  return { caseId: case_id, orderId: order_id, productId: product_id, nameEn: name_en, nameTa: name_ta,
    missingUnits: missing_units, status, reportedAt: reported_at, resolvedAt: resolved_at,
    stockBeforeUnits: stock_before_units, stockAfterUnits: stock_after_units };
}

function parseItemRefundFields(row: unknown) {
  if (!isRecord(row)) throw new ItemRefundError("unknown");
  const { refund_id, request_id, product_id, quantity, reason, status, amount_paise } = row;
  if (typeof refund_id !== "string" || !uuid.test(refund_id) ||
      typeof request_id !== "string" || !uuid.test(request_id) ||
      typeof product_id !== "string" || !uuid.test(product_id) ||
      typeof quantity !== "number" || !Number.isInteger(quantity) || quantity < 1 || quantity > 99 ||
      typeof amount_paise !== "number" || !Number.isSafeInteger(amount_paise) || amount_paise < 100) {
    throw new ItemRefundError("unknown");
  }
  return { refundId: refund_id, requestId: request_id, productId: product_id, quantity, reason, status, amountPaise: amount_paise };
}

function parseItemRefund(row: unknown): ItemRefund {
  const refund = parseItemRefundFields(row);
  if (!isMember(refund.reason, itemRefundReasons) || !isMember(refund.status, itemRefundStatuses)) {
    throw new ItemRefundError("unknown");
  }
  return { ...refund, reason: refund.reason, status: refund.status };
}

function parsePilotItemRefund(row: unknown): PilotItemRefund {
  const refund = parseItemRefundFields(row);
  if (!isMember(refund.reason, pilotItemRefundReasons) || !isMember(refund.status, pilotItemRefundStatuses)) {
    throw new ItemRefundError("unknown");
  }
  return { ...refund, reason: refund.reason, status: refund.status };
}

function parseItemRefundOrder(row: unknown): ItemRefundOrder {
  if (!isRecord(row)) throw new ItemRefundError("unknown");
  const { order_id, created_at, subtotal_paise, item_refunds } = row;
  if (typeof order_id !== "string" || !uuid.test(order_id) ||
      typeof created_at !== "string" || !Number.isFinite(Date.parse(created_at)) ||
      typeof subtotal_paise !== "number" || !Number.isSafeInteger(subtotal_paise) || subtotal_paise < 100 ||
      !Array.isArray(item_refunds)) throw new ItemRefundError("unknown");
  const items = parseCheckoutItems(row.items, subtotal_paise);
  const refunds = item_refunds.map(parseItemRefund);
  const counts = new Map<string, number>();
  for (const refund of refunds) {
    const item = items.find(({ productId }) => productId === refund.productId);
    if (!item || item.quantity < refund.quantity || item.unitPricePaise * refund.quantity !== refund.amountPaise ||
        refund.amountPaise >= subtotal_paise) throw new ItemRefundError("unknown");
    if (refund.status === "failed") continue;
    const count = (counts.get(item.productId) ?? 0) + refund.quantity;
    if (count > item.quantity) throw new ItemRefundError("unknown");
    counts.set(item.productId, count);
  }
  if (new Set(refunds.map(({ refundId }) => refundId)).size !== refunds.length ||
      new Set(refunds.map(({ requestId }) => requestId)).size !== refunds.length ||
      refunds.filter(({ status }) => status === "pending").length > 1) throw new ItemRefundError("unknown");
  return { orderId: order_id, createdAt: created_at, subtotalPaise: subtotal_paise, items, refunds };
}

function parsePilotItemRefundOrder(row: unknown): PilotItemRefundOrder {
  if (!isRecord(row)) throw new ItemRefundError("unknown");
  const { order_id, created_at, subtotal_paise, paid_total_paise, items: lines, item_refunds } = row;
  if (!isCheckoutQuoteUuid(order_id) || !isTimestamp(created_at) || !isCount(subtotal_paise) || subtotal_paise < 1 ||
      !isCount(paid_total_paise) || paid_total_paise < Math.max(100, subtotal_paise) ||
      !Array.isArray(lines) || !Array.isArray(item_refunds)) throw new ItemRefundError("unknown");
  const items = parseCheckoutItems(lines, subtotal_paise).map((item, index) => {
    const { refund_unit_price_paise, refund_reasons } = lines[index];
    if (!isCount(refund_unit_price_paise) || refund_unit_price_paise < item.unitPricePaise ||
        !Array.isArray(refund_reasons) || !refund_reasons.every(reason => isMember(reason, pilotItemRefundReasons)) ||
        new Set(refund_reasons).size !== refund_reasons.length) throw new ItemRefundError("unknown");
    return { ...item, refundUnitPricePaise: refund_unit_price_paise, refundReasons: refund_reasons };
  });
  const refunds = item_refunds.map(parsePilotItemRefund);
  const counts = new Map<string, number>();
  let committedPaise = 0;
  let unresolved = 0;
  for (const refund of refunds) {
    const item = items.find(({ productId }) => productId === refund.productId);
    if (!item || item.quantity < refund.quantity || item.refundUnitPricePaise * refund.quantity !== refund.amountPaise) {
      throw new ItemRefundError("unknown");
    }
    if (refund.status === "failed") continue;
    const count = (counts.get(item.productId) ?? 0) + refund.quantity;
    if (count > item.quantity) throw new ItemRefundError("unknown");
    counts.set(item.productId, count);
    committedPaise += refund.amountPaise;
    if (refund.status !== "processed") unresolved++;
  }
  if (items.reduce((sum, item) => sum + item.refundUnitPricePaise * item.quantity, 0) > paid_total_paise ||
      committedPaise > paid_total_paise || unresolved > 1 ||
      new Set(refunds.map(({ refundId }) => refundId)).size !== refunds.length ||
      new Set(refunds.map(({ requestId }) => requestId)).size !== refunds.length) throw new ItemRefundError("unknown");
  return { orderId: order_id, createdAt: created_at, subtotalPaise: subtotal_paise, paidTotalPaise: paid_total_paise, items, refunds };
}

export function createStorefrontClient({ url, publishableKey, pilotPaymentProjectUrl, pilotSettlementProjectUrl,
  pilotOrderAftercareProjectUrl, pilotOrderCancellationProjectUrl, pilotFulfillmentProjectUrl, pilotItemRefundProjectUrl,
  pilotCheckoutControlProjectUrl, pilotSafetyCancellationProjectUrl }: {
  url: string; publishableKey: string; pilotPaymentProjectUrl?: string; pilotSettlementProjectUrl?: string;
  pilotOrderAftercareProjectUrl?: string; pilotOrderCancellationProjectUrl?: string; pilotFulfillmentProjectUrl?: string;
  pilotItemRefundProjectUrl?: string; pilotCheckoutControlProjectUrl?: string;
  pilotSafetyCancellationProjectUrl?: string;
}) {
  const base = url.replace(/\/+$/, "");
  const usePilotOrderAftercare = url === url.trim() && isPilotCheckoutQuoteEnabled(url, pilotOrderAftercareProjectUrl);
  const usePilotOrderCancellation = usePilotOrderAftercare && isPilotCheckoutQuoteEnabled(url, pilotOrderCancellationProjectUrl);
  const usePilotSafetyCancellation = isPilotSafetyCancellationEnabled(url, pilotSafetyCancellationProjectUrl,
    /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey));
  const usePilotFulfillment = isPilotFulfillmentEnabled(url, pilotFulfillmentProjectUrl,
    /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey));
  const usePilotItemRefund = url === url.trim() && /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey) &&
    isPilotCheckoutQuoteEnabled(url, pilotItemRefundProjectUrl);
  const usePilotCheckoutControl = url === url.trim() && /^sb_publishable_[A-Za-z0-9_-]+$/.test(publishableKey) &&
    isPilotCheckoutQuoteEnabled(url, pilotCheckoutControlProjectUrl);

  async function postJson(path: string, params: Record<string, unknown>, accessToken?: string, timeoutMs = 8_000,
    redirect?: RequestRedirect) {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const response = await fetch(`${base}${path}`, {
        method: "POST",
        headers: {
          apikey: publishableKey,
          "Content-Type": "application/json",
          ...(accessToken ? { Authorization: `Bearer ${accessToken}` } : {})
        },
        body: JSON.stringify(params),
        signal: controller.signal,
        ...(redirect && { redirect })
      });
      const data: unknown = await response.json().catch(() => null);
      return { ok: response.ok, status: response.status, data };
    } finally {
      clearTimeout(timeout);
    }
  }

  async function pilotCancellationRequest(path: string, params: Record<string, unknown>, accessToken: string, timeoutMs?: number) {
    if (!usePilotOrderCancellation) throw new PilotOrderCancellationError("cancellation_disabled");
    if (!accessToken?.trim()) throw new PilotOrderCancellationError("unauthorized");
    try {
      const { ok, status, data } = await postJson(path, params, accessToken, timeoutMs, "error");
      if (ok) return data;
      const code = isRecord(data) ? data.code === "P0001" ? data.message : data.code : undefined;
      throw new PilotOrderCancellationError(isMember(code, pilotOrderCancellationErrors) ? code
        : status === 401 ? "unauthorized" : status === 403 ? "forbidden" : "unknown");
    } catch (error) {
      if (error instanceof PilotOrderCancellationError) throw error;
      throw new PilotOrderCancellationError("unknown");
    }
  }

  async function requestPilotOrderCancellation(action: "cancel" | "status", orderId: string, accessToken: string):
    Promise<PilotOrderCancellation> {
    const id = typeof orderId === "string" ? orderId.toLowerCase() : undefined;
    if (!isCheckoutQuoteUuid(id)) throw new PilotOrderCancellationError("invalid_request");
    const data = await pilotCancellationRequest("/functions/v1/pilot-order-cancellation", { action, orderId: id }, accessToken, 30_000);
    const summary = parsePilotOrderCancellationSummary(data, id);
    if (!summary) throw new PilotOrderCancellationError("unknown");
    return summary;
  }

  async function pilotSafetyCancellationRequest(path: string, params: Record<string, unknown>, accessToken: string,
    timeoutMs?: number, fallbackPaths: readonly string[] = []): Promise<{ data: unknown; resolvedPath: string }> {
    if (!usePilotSafetyCancellation) throw new PilotSafetyOrderCancellationError("cancellation_disabled");
    if (!accessToken?.trim()) throw new PilotSafetyOrderCancellationError("unauthorized");
    try {
      const { ok, status, data } = await postJson(path, params, accessToken, timeoutMs, "error");
      if (ok) return { data, resolvedPath: path };
      if (fallbackPaths.length > 0 && isMissingRpc(status, data)) {
        const [fallbackPath, ...remaining] = fallbackPaths;
        return await pilotSafetyCancellationRequest(fallbackPath, params, accessToken, timeoutMs, remaining);
      }
      const code = isRecord(data) ? data.code === "P0001" || data.code === "42501" ? data.message : data.code : undefined;
      throw new PilotSafetyOrderCancellationError(isMember(code, pilotSafetyOrderCancellationErrors) ? code
        : status === 401 ? "unauthorized" : status === 403 ? "forbidden" : "unknown");
    } catch (error) {
      if (error instanceof PilotSafetyOrderCancellationError) throw error;
      throw new PilotSafetyOrderCancellationError("unknown");
    }
  }

  async function requestPilotSafetyOrderCancellation(
    request: { action: "status" | "retry"; orderId: string } | ({ action: "cancel" } & PilotSafetyOrderCancellationRequest),
    accessToken: string
  ): Promise<PilotOrderCancellation> {
    const orderId = typeof request.orderId === "string" ? request.orderId.toLowerCase() : undefined;
    if (!isCheckoutQuoteUuid(orderId)) throw new PilotSafetyOrderCancellationError("invalid_request");
    let params: Record<string, unknown> = { action: request.action, orderId };
    const path = "/functions/v1/pilot-safety-order-cancellation";
    if (request.action === "cancel") {
      const requestId = typeof request.requestId === "string" ? request.requestId.toLowerCase() : undefined;
      const incidentReference = typeof request.incidentReference === "string"
        ? request.incidentReference.replace(/^ +| +$/g, "") : undefined;
      const { holdKind } = request;
      if (!isCheckoutQuoteUuid(requestId) || !isInventoryLotDateReference(incidentReference) ||
          (holdKind !== undefined && !isMember(holdKind, pilotSafetyHoldKinds))) {
        throw new PilotSafetyOrderCancellationError("invalid_request");
      }
      params = { ...params, requestId, incidentReference, ...(holdKind !== undefined && { holdKind }) };
      if (holdKind === "stock_shortage") {
        const stockCaseId = typeof request.stockCaseId === "string" ? request.stockCaseId.toLowerCase() : undefined;
        if (!isCheckoutQuoteUuid(stockCaseId) || !isCheckoutQuoteTimestamp(request.expectedUpdatedAt)) {
          throw new PilotSafetyOrderCancellationError("invalid_request");
        }
        params = { ...params, stockCaseId, expectedUpdatedAt: request.expectedUpdatedAt };
      } else if (request.stockCaseId !== undefined || request.expectedUpdatedAt !== undefined) {
        throw new PilotSafetyOrderCancellationError("invalid_request");
      }
    }
    const { data } = await pilotSafetyCancellationRequest(path, params, accessToken, 30_000);
    const summary = parsePilotOrderCancellationSummary(data, orderId);
    if (!summary) throw new PilotSafetyOrderCancellationError("unknown");
    return summary;
  }

  async function rpc(name: string, params: Record<string, unknown>, accessToken?: string): Promise<unknown> {
    const { ok, data } = await postJson(`/rest/v1/rpc/${name}`, params, accessToken);
    if (ok) return data;
    if (!accessToken) throw new Error("ZooGet storefront request failed");
    const code = isRecord(data) && data.code === "P0001"
      ? knownCheckoutErrors.find((candidate) => candidate === data.message)
      : undefined;
    throw new CheckoutError(code ?? "unknown");
  }

  async function checkoutRpc(name: string, params: Record<string, unknown>, accessToken: string) {
    if (!accessToken) throw new CheckoutError("unknown");
    try {
      return await rpc(name, params, accessToken);
    } catch (error) {
      if (error instanceof CheckoutError) throw error;
      throw new CheckoutError("unknown");
    }
  }

  async function checkoutQuoteRpc(
    name: "customer_checkout_quote_v1" | "accept_checkout_quote_v1",
    reservationId: string,
    accessToken: string,
    quoteId?: string
  ) {
    if (!accessToken) throw new CheckoutQuoteError("forbidden");
    if (typeof reservationId !== "string" || (quoteId !== undefined && typeof quoteId !== "string")) {
      throw new CheckoutQuoteError("unknown");
    }
    const canonicalReservationId = reservationId.toLowerCase();
    const canonicalQuoteId = quoteId?.toLowerCase();
    if (!isCheckoutQuoteUuid(canonicalReservationId) ||
        (name === "accept_checkout_quote_v1" && !isCheckoutQuoteUuid(canonicalQuoteId))) {
      throw new CheckoutQuoteError("unknown");
    }
    const params = { p_reservation_id: canonicalReservationId,
      ...(canonicalQuoteId !== undefined && { p_quote_id: canonicalQuoteId }) };
    try {
      const { ok, data } = await postJson(`/rest/v1/rpc/${name}`, params, accessToken);
      if (ok) return parseCheckoutQuote(data, canonicalReservationId, canonicalQuoteId);
      if (isRecord(data) && data.code === "42501") throw new CheckoutQuoteError("forbidden");
      throw new CheckoutQuoteError(isRecord(data) && data.code === "P0001" &&
        isMember(data.message, checkoutQuoteErrors) ? data.message : "unknown");
    } catch (error) {
      if (error instanceof CheckoutQuoteError) throw error;
      throw new CheckoutQuoteError("unknown");
    }
  }

  async function paymentRequest(action: string, params: CheckoutPaymentConfirmation | { reservationId: string }, accessToken: string) {
    if (!accessToken) throw new CheckoutPaymentError("unknown");
    try {
      const { ok, data } = await postJson("/functions/v1/checkout-payment", { action, ...params }, accessToken, 30_000);
      if (ok) return parsePayment(data, params.reservationId);
      const code = isRecord(data) ? knownPaymentErrors.find((candidate) => candidate === data.code) : undefined;
      throw new CheckoutPaymentError(code ?? "unknown");
    } catch (error) {
      if (error instanceof CheckoutPaymentError) throw error;
      throw new CheckoutPaymentError("unknown");
    }
  }

  async function pilotPaymentRequest(
    action: "start" | "status" | "confirm", scope: PilotCheckoutPaymentScope, accessToken: string,
    confirmation?: CheckoutPaymentConfirmation
  ): Promise<PilotCheckoutPayment> {
    if (url !== url.trim() || !isPilotCheckoutQuoteEnabled(url, pilotPaymentProjectUrl)) {
      throw new CheckoutPaymentError("payment_disabled");
    }
    if (!accessToken) throw new CheckoutPaymentError("unauthorized");
    const reservationId = typeof scope?.reservationId === "string" ? scope.reservationId.toLowerCase() : undefined;
    const quoteId = typeof scope?.quoteId === "string" ? scope.quoteId.toLowerCase() : undefined;
    if (!isCheckoutQuoteUuid(reservationId) || !isCheckoutQuoteUuid(quoteId) ||
        !Number.isSafeInteger(scope.payablePaise) || scope.payablePaise < 100) {
      throw new CheckoutPaymentError("invalid_request");
    }

    const body: Record<string, string> = { action, reservationId, quoteId };
    if (action === "confirm") {
      if (typeof confirmation?.reservationId !== "string" || confirmation.reservationId.toLowerCase() !== reservationId ||
          typeof confirmation.providerOrderId !== "string" || typeof confirmation.providerPaymentId !== "string" ||
          typeof confirmation.providerSignature !== "string" ||
          !/^order_[A-Za-z0-9]{1,64}$/.test(confirmation.providerOrderId) ||
          !/^pay_[A-Za-z0-9]{1,64}$/.test(confirmation.providerPaymentId) ||
          !/^[A-Fa-f0-9]{64}$/.test(confirmation.providerSignature)) throw new CheckoutPaymentError("invalid_request");
      body.providerOrderId = confirmation.providerOrderId;
      body.providerPaymentId = confirmation.providerPaymentId;
      body.providerSignature = confirmation.providerSignature;
    }

    try {
      const { ok, status, data } = await postJson("/functions/v1/pilot-checkout-payment", body, accessToken, 30_000, "error");
      if (!ok) {
        const code = isRecord(data) && isMember(data.code, pilotPaymentErrors) ? data.code : undefined;
        throw new CheckoutPaymentError(code ?? (status === 401 ? "unauthorized" : "unknown"), status);
      }
      if (!isRecord(data) || data.mode !== "live" || data.quoteId !== quoteId || data.amountPaise !== scope.payablePaise) {
        throw new CheckoutPaymentError("unknown");
      }
      const payment = parsePayment(data, reservationId, true);
      if ((payment.gateway !== null) !== (action === "start" && payment.status === "pending") ||
          (payment.status === "confirmed" && !isCheckoutQuoteUuid(payment.orderId))) throw new CheckoutPaymentError("unknown");
      return { ...payment, mode: "live", quoteId };
    } catch (error) {
      if (error instanceof CheckoutPaymentError) throw error;
      throw new CheckoutPaymentError("unknown");
    }
  }

  async function accountDeletionRequest(
    action: "delete" | "status",
    { requestId, receiptSecret }: StagingAccountDeletionReceipt,
    accessToken?: string
  ) {
    if (base !== stagingProjectUrl) throw new AccountDeletionError("unavailable");
    if (!uuid.test(requestId) || !/^[0-9a-f]{64}$/.test(receiptSecret)) {
      throw new AccountDeletionError("invalid_request");
    }
    if (action === "delete" && !accessToken) throw new AccountDeletionError("unauthorized");
    try {
      const { ok, status, data } = await postJson("/functions/v1/staging-account-deletion", {
        action, request_id: requestId, receipt_secret: receiptSecret
      }, accessToken, 30_000);
      if (ok && isRecord(data) && data.status === "deleted") return "deleted" as const;
      if (action === "status" && status === 404 && isRecord(data) && data.error === "receipt_unavailable") {
        return "receipt_unavailable" as const;
      }
      throw new AccountDeletionError(!ok && isRecord(data) && isMember(data.error, accountDeletionErrors)
        ? data.error
        : "unknown");
    } catch (error) {
      if (error instanceof AccountDeletionError) throw error;
      throw new AccountDeletionError("unknown");
    }
  }

  async function fulfillmentRpc(name: string, params: Record<string, unknown>, accessToken: string) {
    if (!accessToken) throw new FulfillmentError("forbidden");
    try {
      const { ok, data } = await postJson(`/rest/v1/rpc/${name}`, params, accessToken, 8_000,
        usePilotFulfillment ? "error" : undefined);
      if (ok) return data;
      if (isRecord(data) && data.code === "42501") throw new FulfillmentError("forbidden");
      const code = isRecord(data) && data.code === "P0001" && isMember(data.message, fulfillmentErrors) ? data.message : "unknown";
      throw new FulfillmentError(code);
    } catch (error) {
      if (error instanceof FulfillmentError) throw error;
      throw new FulfillmentError("unknown");
    }
  }

  async function reassignDelivery(request: DeliveryReassignmentRequest, accessToken: string, paidPilot: boolean) {
    if (!accessToken) throw new FulfillmentError("forbidden");
    if (paidPilot ? !usePilotFulfillment : base !== stagingProjectUrl) {
      throw new FulfillmentError(paidPilot ? "fulfillment_disabled" : "forbidden");
    }
    const reason = request.reason.trim();
    const reasonLength = [...reason].length;
    if (![request.orderId, request.expectedRiderId, request.newRiderId, request.requestId].every(value => uuid.test(value)) ||
        reasonLength < 3 || reasonLength > 160 || /\p{Cc}/u.test(reason)) throw new FulfillmentError("invalid_request");
    if (request.expectedRiderId === request.newRiderId) throw new FulfillmentError("invalid_rider");
    const data = await fulfillmentRpc(paidPilot ? "reassign_pilot_delivery_v1" : "reassign_staging_delivery_v1", {
      p_order_id: request.orderId, p_expected_rider_id: request.expectedRiderId, p_new_rider_id: request.newRiderId,
      p_request_id: request.requestId, p_reason: reason
    }, accessToken);
    const updated = parseFulfillmentUpdate(data);
    if (updated.id !== request.orderId || updated.status !== "out_for_delivery" || updated.riderId !== request.newRiderId) {
      throw new FulfillmentError("unknown");
    }
    return updated;
  }

  async function getHubFulfillment(accessToken: string, paidPilot: boolean) {
    if (paidPilot && !usePilotFulfillment) throw new FulfillmentError("fulfillment_disabled");
    const name = paidPilot ? "hub_pilot_fulfillment_v1" : "hub_fulfillment_v1";
    const data = await fulfillmentRpc(name, { p_hub_slug: cityCenterHubSlug }, accessToken);
    try {
      return parseHubFulfillment(data, paidPilot);
    } catch (error) {
      if (error instanceof FulfillmentError) throw error;
      throw new FulfillmentError("unknown");
    }
  }

  async function itemRefundRequest(
    body: ({ action: "refund" } & ItemRefundRequest) | ({ action: "status" } & Pick<ItemRefundRequest, "orderId" | "requestId">),
    accessToken: string
  ) {
    if (!accessToken) throw new ItemRefundError("forbidden");
    if (base !== stagingProjectUrl) throw new ItemRefundError("item_refund_disabled");
    try {
      const { ok, data } = await postJson("/functions/v1/staging-item-refund", body, accessToken, 30_000);
      if (!ok) throw new ItemRefundError(isRecord(data) && isMember(data.code, itemRefundErrors) ? data.code : "unknown");
      if (!isRecord(data) || data.orderId !== body.orderId || data.requestId !== body.requestId) throw new ItemRefundError("unknown");
      const refund = parseItemRefund({
        refund_id: data.refundId, request_id: data.requestId, product_id: data.productId,
        quantity: data.quantity, reason: data.reason, status: data.status, amount_paise: data.amountPaise
      });
      if (body.action === "refund" && (refund.productId !== body.productId || refund.quantity !== body.quantity ||
          refund.reason !== body.reason)) throw new ItemRefundError("unknown");
      return refund;
    } catch (error) {
      if (error instanceof ItemRefundError) throw error;
      throw new ItemRefundError("unknown");
    }
  }

  async function pilotItemRefundRequest(
    action: "refund" | "status", request: PilotItemRefundRequest | Pick<PilotItemRefundRequest, "orderId" | "requestId">,
    accessToken: string
  ) {
    if (!usePilotItemRefund) throw new ItemRefundError("item_refund_disabled");
    if (!accessToken?.trim()) throw new ItemRefundError("forbidden");
    const { orderId, requestId } = request;
    if (!isCheckoutQuoteUuid(orderId) || !isCheckoutQuoteUuid(requestId)) throw new ItemRefundError("invalid_request");
    const body: Record<string, unknown> = { action, orderId, requestId };
    if (action === "refund") {
      if (!("productId" in request) || !isCheckoutQuoteUuid(request.productId) ||
          !Number.isSafeInteger(request.quantity) || request.quantity < 1 || request.quantity > 99 ||
          !isMember(request.reason, pilotItemRefundReasons)) throw new ItemRefundError("invalid_request");
      Object.assign(body, { productId: request.productId, quantity: request.quantity, reason: request.reason });
    }
    try {
      const { ok, status, data } = await postJson("/functions/v1/pilot-item-refund", body, accessToken, 30_000, "error");
      if (!ok) throw new ItemRefundError(isRecord(data) && isMember(data.code, itemRefundErrors) ? data.code
        : status === 401 ? "unauthorized" : status === 403 ? "forbidden" : "unknown");
      if (!isRecord(data) || data.orderId !== orderId || data.requestId !== requestId) throw new ItemRefundError("unknown");
      const refund = parsePilotItemRefund({
        refund_id: data.refundId, request_id: data.requestId, product_id: data.productId,
        quantity: data.quantity, reason: data.reason, status: data.status, amount_paise: data.amountPaise
      });
      if (action === "refund" && (refund.productId !== body.productId || refund.quantity !== body.quantity ||
          refund.reason !== body.reason)) throw new ItemRefundError("unknown");
      return refund;
    } catch (error) {
      if (error instanceof ItemRefundError) throw error;
      throw new ItemRefundError("unknown");
    }
  }

  async function captureRefundRequest(
    action: "refund" | "status", capture: Pick<CaptureReview, "caseId" | "amountPaise">, accessToken: string
  ) {
    if (!accessToken) throw new CaptureRefundError("forbidden");
    if (base !== stagingProjectUrl) throw new CaptureRefundError("capture_refund_disabled");
    try {
      const { caseId, amountPaise } = capture;
      const { ok, data } = await postJson("/functions/v1/staging-capture-refund", { action, caseId }, accessToken, 30_000);
      if (!ok) throw new CaptureRefundError(isRecord(data) && isMember(data.code, captureRefundErrors) ? data.code : "unknown");
      if (!isRecord(data) || data.caseId !== caseId || data.amountPaise !== amountPaise ||
          !isMember(data.status, itemRefundStatuses)) throw new CaptureRefundError("unknown");
      return { caseId, amountPaise, status: data.status };
    } catch (error) {
      if (error instanceof CaptureRefundError) throw error;
      throw new CaptureRefundError("unknown");
    }
  }

  async function stockDiscrepancyRpc(name: string, pilotName: string, params: Record<string, unknown>, accessToken: string) {
    if (!accessToken) throw new StockDiscrepancyError("forbidden");
    if (base !== stagingProjectUrl && !usePilotFulfillment) throw new StockDiscrepancyError("wrong_environment");
    try {
      const { ok, data } = await postJson(`/rest/v1/rpc/${usePilotFulfillment ? pilotName : name}`, params,
        accessToken, 8_000, usePilotFulfillment ? "error" : undefined);
      if (!ok) {
        if (isRecord(data) && data.code === "42501") throw new StockDiscrepancyError("forbidden");
        const code = isRecord(data) && data.code === "P0001" ? data.message : undefined;
        throw new StockDiscrepancyError(code === "fulfillment_disabled" ? "wrong_environment"
          : isMember(code, stockDiscrepancyErrors) ? code : "unknown");
      }
      if (!Array.isArray(data)) throw new StockDiscrepancyError("unknown");
      return data.map(parseStockDiscrepancy);
    } catch (error) {
      if (error instanceof StockDiscrepancyError) throw error;
      throw new StockDiscrepancyError("unknown");
    }
  }

  async function productRecallRpc(name: string, pilotName: string, params: Record<string, unknown>, accessToken: string,
    fallback?: { name: string; pilotName: string; params: Record<string, unknown> } | "require_version"
  ): Promise<{ data: unknown; legacy: boolean }> {
    if (!accessToken) throw new ProductRecallError("forbidden");
    if (base !== stagingProjectUrl && !usePilotFulfillment) throw new ProductRecallError("wrong_environment");
    try {
      const { ok, status, data } = await postJson(`/rest/v1/rpc/${usePilotFulfillment ? pilotName : name}`, params,
        accessToken, 8_000, usePilotFulfillment ? "error" : undefined);
      if (ok) return { data, legacy: false };
      if (fallback && isMissingRpc(status, data)) {
        if (fallback === "require_version") throw new ProductRecallError("lot_dates_unavailable");
        const response = await productRecallRpc(fallback.name, fallback.pilotName, fallback.params, accessToken);
        return { data: response.data, legacy: true };
      }
      if (isRecord(data) && data.code === "42501") throw new ProductRecallError("forbidden");
      throw new ProductRecallError(isRecord(data) && data.code === "P0001" &&
        isMember(data.message, productRecallErrors) ? data.message : "unknown");
    } catch (error) {
      if (error instanceof ProductRecallError) throw error;
      throw new ProductRecallError("unknown");
    }
  }

  async function orderAftercareRpc(name: string, params: Record<string, unknown>, accessToken: string, pilotName?: string) {
    if (!accessToken) throw new OrderAftercareError("forbidden");
    const pilot = usePilotOrderAftercare && pilotName !== undefined;
    if (base !== stagingProjectUrl && !pilot) throw new OrderAftercareError("aftercare_disabled");
    try {
      const { ok, status, data } = await postJson(
        `/rest/v1/rpc/${pilot ? pilotName : name}`, params, accessToken, 8_000, pilot ? "error" : undefined
      );
      if (ok) return data;
      if (isRecord(data) && data.code === "42501") throw new OrderAftercareError("forbidden");
      if (pilot && (status === 401 || status === 403)) throw new OrderAftercareError("forbidden");
      const code = isRecord(data) && data.code === "P0001" && isMember(data.message, orderAftercareErrors) ?
        data.message : "unknown";
      throw new OrderAftercareError(code);
    } catch (error) {
      if (error instanceof OrderAftercareError) throw error;
      throw new OrderAftercareError("unknown");
    }
  }

  async function checkoutControlRpc(name: "hub_checkout_control_v1" | "hub_set_checkout_control_v1",
    params: Record<string, unknown>, accessToken: string) {
    if (!accessToken?.trim()) throw new CheckoutControlError("forbidden");
    if (base !== stagingProjectUrl && !usePilotCheckoutControl) throw new CheckoutControlError("wrong_environment");
    try {
      const { ok, status, data } = await postJson(`/rest/v1/rpc/${name}`,
        { p_hub_slug: cityCenterHubSlug, ...params }, accessToken, 8_000, usePilotCheckoutControl ? "error" : undefined);
      if (ok) return parseCheckoutControl(data);
      if (isRecord(data) && data.code === "42501") throw new CheckoutControlError("forbidden");
      if (usePilotCheckoutControl && (status === 401 || status === 403)) throw new CheckoutControlError("forbidden");
      throw new CheckoutControlError(isRecord(data) && data.code === "P0001" &&
        isMember(data.message, checkoutControlErrors) ? data.message : "unknown");
    } catch (error) {
      if (error instanceof CheckoutControlError) throw error;
      throw new CheckoutControlError("unknown");
    }
  }

  async function checkoutWindowsRpc(name: string, params: Record<string, unknown>, accessToken: string) {
    if (!accessToken || base !== stagingProjectUrl) throw new CheckoutWindowError("forbidden");
    try {
      const { ok, data } = await postJson(`/rest/v1/rpc/${name}`, { p_hub_slug: cityCenterHubSlug, ...params }, accessToken);
      if (ok) return parseHubCheckoutWindows(data);
      if (isRecord(data) && data.code === "42501") throw new CheckoutWindowError("forbidden");
      throw new CheckoutWindowError(isRecord(data) && data.code === "P0001" &&
        isMember(data.message, checkoutWindowErrors) ? data.message : "unknown");
    } catch (error) {
      if (error instanceof CheckoutWindowError) throw error;
      throw new CheckoutWindowError("unknown");
    }
  }

  async function getCheckoutAvailability() {
    if (base !== stagingProjectUrl) throw new CheckoutControlError("wrong_environment");
    const { ok, data } = await postJson("/rest/v1/rpc/storefront_checkout_status_v1", { p_hub_slug: cityCenterHubSlug });
    if (!ok || typeof data !== "boolean") throw new CheckoutControlError("unknown");
    return data;
  }

  return {
    async deleteStagingAccount(receipt: StagingAccountDeletionReceipt, accessToken: string) {
      await accountDeletionRequest("delete", receipt, accessToken);
    },

    async getStagingAccountDeletionStatus(receipt: StagingAccountDeletionReceipt) {
      return accountDeletionRequest("status", receipt);
    },

    async getCatalog() {
      const args = { p_hub_slug: cityCenterHubSlug };
      for (const version of [5, 4, 3, 2, 1] as const) {
        const { ok, status, data } = await postJson(`/rest/v1/rpc/storefront_catalog_v${version}`, args);
        if (ok) {
          if (!Array.isArray(data)) throw new Error("Invalid catalog response");
          return data.map(row => parseProduct(row, version));
        }
        if (!isMissingRpc(status, data)) break;
      }
      throw new Error("ZooGet storefront request failed");
    },

    async checkServiceability(latitude: number, longitude: number) {
      if (!Number.isFinite(latitude) || Math.abs(latitude) > 90 ||
          !Number.isFinite(longitude) || Math.abs(longitude) > 180) return false;

      const rows = await rpc("check_serviceability_v1", { p_latitude: latitude, p_longitude: longitude });
      if (!Array.isArray(rows) || rows.length !== 1 || !isRecord(rows[0]) || typeof rows[0].serviceable !== "boolean") {
        throw new Error("Invalid delivery coverage response");
      }
      return rows[0].serviceable;
    },

    async reserveCheckout(request: CheckoutRequest, accessToken: string) {
      const data = await checkoutRpc("reserve_checkout_v1", reservationParameters(request), accessToken);
      return parseReservation(reservationRow(data));
    },

    async reserveCheckoutWithAddress(request: CheckoutRequestWithAddress, accessToken: string): Promise<CheckoutReservationWithAddress> {
      const address = normalizeDeliveryAddress(request.deliveryAddress.addressLine, request.deliveryAddress.landmark);
      if (!address) throw new CheckoutError("unknown");
      const row = reservationRow(await checkoutRpc("reserve_checkout_v2", {
        ...reservationParameters(request), p_address_line: address.addressLine, p_landmark: address.landmark
      }, accessToken));

      const reservation = parseReservation(row);
      const deliveryAddress = parseCheckoutDeliveryAddress(row);
      const quantities = new Map(request.items.map(({ productId, quantity }) => [productId, quantity]));
      if (!deliveryAddress || deliveryAddress.addressLine !== address.addressLine || deliveryAddress.landmark !== address.landmark ||
          request.items.length !== quantities.size || reservation.items.length !== quantities.size ||
          reservation.items.some(({ productId, quantity }) => quantities.get(productId) !== quantity)) {
        throw new CheckoutError("unknown");
      }
      return { ...reservation, deliveryAddress };
    },

    async releaseCheckout(reservationId: string, accessToken: string) {
      const released = await checkoutRpc("release_checkout_v1", { p_reservation_id: reservationId }, accessToken);
      if (typeof released !== "boolean") throw new CheckoutError("unknown");
      return released;
    },

    getCheckoutQuote(reservationId: string, accessToken: string) {
      return checkoutQuoteRpc("customer_checkout_quote_v1", reservationId, accessToken);
    },

    acceptCheckoutQuote(reservationId: string, quoteId: string, accessToken: string) {
      return checkoutQuoteRpc("accept_checkout_quote_v1", reservationId, accessToken, quoteId);
    },

    startPayment(reservationId: string, accessToken: string) {
      return paymentRequest("start", { reservationId }, accessToken);
    },

    confirmPayment(confirmation: CheckoutPaymentConfirmation, accessToken: string) {
      return paymentRequest("confirm", confirmation, accessToken);
    },

    getPaymentStatus(reservationId: string, accessToken: string) {
      return paymentRequest("status", { reservationId }, accessToken);
    },

    startPilotCheckoutPayment(scope: PilotCheckoutPaymentScope, accessToken: string) {
      return pilotPaymentRequest("start", scope, accessToken);
    },

    getPilotCheckoutPayment(scope: PilotCheckoutPaymentScope, accessToken: string) {
      return pilotPaymentRequest("status", scope, accessToken);
    },

    confirmPilotCheckoutPayment(scope: PilotCheckoutPaymentScope, confirmation: CheckoutPaymentConfirmation, accessToken: string) {
      return pilotPaymentRequest("confirm", scope, accessToken, confirmation);
    },

    async getOrders(accessToken: string) {
      const rows = await checkoutRpc("customer_orders_v2", {}, accessToken);
      if (!Array.isArray(rows) || rows.length > 25) throw new CheckoutError("unknown");
      return rows.map(parseCustomerOrder);
    },

    async getOrdersWithAddress(accessToken: string): Promise<CustomerOrderWithAddress[]> {
      const rows = await checkoutRpc("customer_orders_v3", {}, accessToken);
      return parseAddressedOrders(rows, parseCustomerOrder);
    },

    getHubFulfillment(accessToken: string) {
      return getHubFulfillment(accessToken, false);
    },

    getHubPilotFulfillment(accessToken: string) {
      return getHubFulfillment(accessToken, true);
    },

    async getHubCancellationRefunds(accessToken: string): Promise<CancellationRefund[]> {
      const rows = await fulfillmentRpc("hub_cancellation_refunds_v1", { p_hub_slug: cityCenterHubSlug }, accessToken);
      if (!Array.isArray(rows) || rows.length > 25) throw new FulfillmentError("unknown");
      const refunds = rows.map((row) => {
        if (!isRecord(row)) throw new FulfillmentError("unknown");
        const { order_id, cancelled_at, refund_status, refund_amount_paise } = row;
        if (typeof order_id !== "string" || !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(order_id) ||
            typeof cancelled_at !== "string" || !Number.isFinite(Date.parse(cancelled_at)) ||
            !isMember(refund_status, cancellationRefundStatuses) || typeof refund_amount_paise !== "number" ||
            !Number.isSafeInteger(refund_amount_paise) ||
            (refund_status === "not_required" ? refund_amount_paise !== 0 : refund_amount_paise < 100)) {
          throw new FulfillmentError("unknown");
        }
        return { orderId: order_id, cancelledAt: cancelled_at, status: refund_status, amountPaise: refund_amount_paise };
      });
      if (new Set(refunds.map(({ orderId }) => orderId)).size !== refunds.length) throw new FulfillmentError("unknown");
      return refunds;
    },

    async getHubItemRefundOrders(accessToken: string): Promise<ItemRefundOrder[]> {
      const data = await fulfillmentRpc("hub_item_refund_orders_v1", { p_hub_slug: cityCenterHubSlug }, accessToken);
      if (!Array.isArray(data) || data.length > 25) throw new ItemRefundError("unknown");
      const orders = data.map(parseItemRefundOrder);
      if (new Set(orders.map(({ orderId }) => orderId)).size !== orders.length) throw new ItemRefundError("unknown");
      return orders;
    },

    refundOrderItem(request: ItemRefundRequest, accessToken: string) {
      return itemRefundRequest({ action: "refund", ...request }, accessToken);
    },

    checkItemRefund(orderId: string, requestId: string, accessToken: string) {
      return itemRefundRequest({ action: "status", orderId, requestId }, accessToken);
    },

    async getHubPilotItemRefundOrders(accessToken: string): Promise<PilotItemRefundOrder[]> {
      if (!usePilotItemRefund) throw new ItemRefundError("item_refund_disabled");
      if (!accessToken?.trim()) throw new ItemRefundError("forbidden");
      try {
        const { ok, status, data } = await postJson("/rest/v1/rpc/hub_pilot_item_refund_orders_v1",
          { p_hub_slug: cityCenterHubSlug }, accessToken, 8_000, "error");
        if (!ok) {
          if (isRecord(data) && data.code === "P0001" && isMember(data.message, itemRefundErrors)) {
            throw new ItemRefundError(data.message);
          }
          throw new ItemRefundError(status === 401 ? "unauthorized" : status === 403 ? "forbidden" : "unknown");
        }
        if (!Array.isArray(data) || data.length > 25) throw new ItemRefundError("unknown");
        const orders = data.map(parsePilotItemRefundOrder);
        if (new Set(orders.map(order => order.orderId)).size !== orders.length) throw new ItemRefundError("unknown");
        return orders;
      } catch (error) {
        if (error instanceof ItemRefundError) throw error;
        throw new ItemRefundError("unknown");
      }
    },

    refundPilotOrderItem(request: PilotItemRefundRequest, accessToken: string) {
      return pilotItemRefundRequest("refund", request, accessToken);
    },

    checkPilotItemRefund(orderId: string, requestId: string, accessToken: string) {
      return pilotItemRefundRequest("status", { orderId, requestId }, accessToken);
    },

    async getHubCaptureRefunds(accessToken: string): Promise<CaptureReview[]> {
      const data = await fulfillmentRpc("hub_capture_refunds_v1", { p_hub_slug: cityCenterHubSlug }, accessToken);
      if (!Array.isArray(data) || data.length > 25) throw new CaptureRefundError("unknown");
      const reviews = data.map(row => {
        if (!isRecord(row)) throw new CaptureRefundError("unknown");
        const { case_id, received_at, amount_paise, status, order_id } = row;
        if (typeof case_id !== "string" || !uuid.test(case_id) ||
            typeof received_at !== "string" || !Number.isFinite(Date.parse(received_at)) ||
            typeof amount_paise !== "number" || !Number.isSafeInteger(amount_paise) || amount_paise < 100 ||
            !isMember(status, captureReviewStatuses) ||
            (order_id !== null && (typeof order_id !== "string" || !uuid.test(order_id)))) {
          throw new CaptureRefundError("unknown");
        }
        return { caseId: case_id, receivedAt: received_at, amountPaise: amount_paise, status, orderId: order_id };
      });
      if (new Set(reviews.map(({ caseId }) => caseId)).size !== reviews.length) throw new CaptureRefundError("unknown");
      return reviews;
    },

    refundCapturedPayment(capture: Pick<CaptureReview, "caseId" | "amountPaise">, accessToken: string) {
      return captureRefundRequest("refund", capture, accessToken);
    },

    checkCaptureRefund(capture: Pick<CaptureReview, "caseId" | "amountPaise">, accessToken: string) {
      return captureRefundRequest("status", capture, accessToken);
    },

    getHubStockDiscrepancies(accessToken: string) {
      return stockDiscrepancyRpc("hub_stock_discrepancies_v1", "hub_pilot_stock_discrepancies_v1",
        { p_hub_slug: cityCenterHubSlug }, accessToken);
    },

    async reportStockDiscrepancy({ orderId, productId, missingUnits, requestId }: StockDiscrepancyRequest, accessToken: string) {
      const rows = await stockDiscrepancyRpc("report_stock_discrepancy_v1", "report_pilot_stock_discrepancy_v1", {
        p_order_id: orderId, p_product_id: productId, p_missing_units: missingUnits, p_request_id: requestId
      }, accessToken);
      const [row] = rows;
      if (rows.length !== 1 || row.orderId !== orderId || row.productId !== productId || row.missingUnits !== missingUnits) {
        throw new StockDiscrepancyError("unknown");
      }
      return row;
    },

    async resolveStockDiscrepancy(caseId: string, accessToken: string) {
      const rows = await stockDiscrepancyRpc("resolve_stock_discrepancy_v1", "resolve_pilot_stock_discrepancy_v1",
        { p_case_id: caseId }, accessToken);
      const [row] = rows;
      if (rows.length !== 1 || row.caseId !== caseId || row.status !== "resolved") {
        throw new StockDiscrepancyError("unknown");
      }
      return row;
    },

    async getHubRecallLots(accessToken: string): Promise<InventoryLot[]> {
      const params = { p_hub_slug: cityCenterHubSlug };
      const { data: rows, legacy } = await productRecallRpc("hub_recall_lots_v2", "hub_pilot_recall_lots_v2", params,
        accessToken, { name: "hub_recall_lots_v1", pilotName: "hub_pilot_recall_lots_v1", params });
      if (!Array.isArray(rows) || rows.length > 50) throw new ProductRecallError("unknown");
      return rows.map(row => parseInventoryLot(row, !legacy));
    },

    async receiveInventoryLot({
      productId, lotCode, supplier, units, expiryKind, printedExpiry, printedBestBefore, sellThroughOn, dateEvidenceReference
    }: InventoryLotReceipt, accessToken: string) {
      const params = {
        p_hub_slug: cityCenterHubSlug, p_product_id: productId, p_lot_code: lotCode.trim(), p_supplier: supplier.trim(),
        p_units: units
      };
      const reference = dateEvidenceReference?.replace(/^ +| +$/g, "");
      const hasDateInputs = [expiryKind, printedExpiry, printedBestBefore, sellThroughOn, reference].some(value => value != null);
      const { data: rows, legacy } = await productRecallRpc("receive_inventory_lot_v2", "receive_pilot_inventory_lot_v2", {
        ...params, p_expiry_kind: expiryKind ?? null, p_printed_expiry: printedExpiry ?? null,
        p_printed_best_before: printedBestBefore ?? null, p_sell_through_on: sellThroughOn ?? null,
        p_date_evidence_reference: reference ?? null
      }, accessToken, hasDateInputs ? "require_version"
        : { name: "receive_inventory_lot_v1", pilotName: "receive_pilot_inventory_lot_v1", params });
      if (!Array.isArray(rows) || rows.length !== 1) throw new ProductRecallError("unknown");
      const lot = parseInventoryLot(rows[0], !legacy);
      if (lot.productId !== productId || lot.lotCode !== params.p_lot_code || lot.supplier !== params.p_supplier ||
          lot.receivedUnits !== units || lot.expiryKind !== (expiryKind ?? undefined) ||
          lot.printedExpiry !== (printedExpiry ?? undefined) || lot.printedBestBefore !== (printedBestBefore ?? undefined) ||
          lot.sellThroughOn !== (sellThroughOn ?? undefined) || lot.dateEvidenceReference !== reference) {
        throw new ProductRecallError("unknown");
      }
      return lot;
    },

    async quarantineInventoryLot({ lotId, countedUnits, reference }: InventoryLotQuarantine, accessToken: string) {
      const name = "quarantine_inventory_lot_v1";
      const evidence = reference.replace(/^ +| +$/g, "");
      const { data: rows } = await productRecallRpc(name, name, {
        p_hub_slug: cityCenterHubSlug, p_lot_id: lotId, p_counted_units: countedUnits, p_reference: evidence
      }, accessToken, "require_version");
      if (!Array.isArray(rows) || rows.length !== 1) throw new ProductRecallError("unknown");
      const lot = parseInventoryLot(rows[0], true);
      if (lot.lotId !== lotId || lot.dateStatus !== "quarantined" || lot.storefrontEnabled ||
          lot.dateQuarantinedUnits !== countedUnits || lot.dateQuarantineReference !== evidence) throw new ProductRecallError("unknown");
      return lot;
    },

    async confirmPickedLot({ orderId, productId, lotCode }: PickedLotConfirmation, accessToken: string) {
      const { data: confirmed } = await productRecallRpc("confirm_picked_lot_v1", "confirm_pilot_picked_lot_v1", {
        p_order_id: orderId, p_product_id: productId, p_lot_code: lotCode.trim()
      }, accessToken);
      if (confirmed !== true) throw new ProductRecallError("unknown");
    },

    async startProductRecall(lotId: string, reason: string, accessToken: string) {
      const { data: rows } = await productRecallRpc("start_product_recall_v1", "start_pilot_product_recall_v1", {
        p_lot_id: lotId, p_reason: reason.trim()
      }, accessToken);
      if (!Array.isArray(rows) || rows.length !== 1) throw new ProductRecallError("unknown");
      const lot = parseInventoryLot(rows[0]);
      if (lot.lotId !== lotId || lot.recallId === null || lot.recallReason !== reason.trim() || lot.storefrontEnabled) {
        throw new ProductRecallError("unknown");
      }
      return lot;
    },

    async getHubRecallOrders(recallId: string, offset: number, accessToken: string) {
      if (!isCount(offset) || offset > 2147483647) throw new ProductRecallError("invalid_request");
      const { data } = await productRecallRpc("hub_recall_orders_v1", "hub_pilot_recall_orders_v1", {
        p_recall_id: recallId, p_offset: offset
      }, accessToken);
      return parseRecallOrders(data);
    },

    async getHubPaymentReconciliation(day: string, offset: number, accessToken: string) {
      if (!accessToken) throw new PaymentReconciliationError("forbidden");
      if (base !== stagingProjectUrl) throw new PaymentReconciliationError("reconciliation_disabled");
      const midnight = `${day}T00:00:00Z`;
      if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !isTimestamp(midnight) ||
          new Date(midnight).toISOString().slice(0, 10) !== day || !isCount(offset) || offset > 2147483647) {
        throw new PaymentReconciliationError("invalid_request");
      }
      try {
        const { ok, data } = await postJson("/rest/v1/rpc/hub_payment_reconciliation_v1", {
          p_hub_slug: cityCenterHubSlug, p_day: day, p_offset: offset
        }, accessToken);
        if (!ok) {
          if (isRecord(data) && data.code === "42501") throw new PaymentReconciliationError("forbidden");
          throw new PaymentReconciliationError(isRecord(data) && data.code === "P0001" &&
            isMember(data.message, reconciliationErrors) ? data.message : "unknown");
        }
        return parsePaymentReconciliation(data, day);
      } catch (error) {
        if (error instanceof PaymentReconciliationError) throw error;
        throw new PaymentReconciliationError("unknown");
      }
    },

    async verifyReconciliationCapture(caseId: string, accessToken: string): Promise<ReconciliationCheck> {
      if (!accessToken) throw new PaymentReconciliationError("forbidden");
      if (base !== stagingProjectUrl) throw new PaymentReconciliationError("reconciliation_disabled");
      if (!uuid.test(caseId)) throw new PaymentReconciliationError("invalid_request");
      try {
        const { ok, data } = await postJson("/functions/v1/staging-payment-reconciliation", { caseId }, accessToken, 30_000);
        if (!ok) throw new PaymentReconciliationError(isRecord(data) && isMember(data.code, reconciliationErrors) ?
          data.code : "unknown");
        if (!isRecord(data) || data.caseId !== caseId || !isMember(data.status, reconciliationCheckStatuses) ||
            !isTimestamp(data.checkedAt)) throw new PaymentReconciliationError("unknown");
        return { caseId, status: data.status, checkedAt: data.checkedAt };
      } catch (error) {
        if (error instanceof PaymentReconciliationError) throw error;
        throw new PaymentReconciliationError("unknown");
      }
    },

    async getPilotSettlementReport(day: string, accessToken: string): Promise<PilotSettlementReport> {
      if (!accessToken) throw new PilotSettlementError("unauthorized");
      if (url !== url.trim() || !isPilotCheckoutQuoteEnabled(url, pilotSettlementProjectUrl)) {
        throw new PilotSettlementError("settlement_disabled");
      }
      if (!isServiceDate(day)) throw new PilotSettlementError("invalid_request");
      try {
        const { ok, status, data } = await postJson("/functions/v1/pilot-settlement-reconciliation", { day },
          accessToken, 30_000, "error");
        if (!ok) {
          if (status === 401) throw new PilotSettlementError("unauthorized");
          throw new PilotSettlementError(isRecord(data) && isMember(data.code, pilotSettlementErrors) ?
            data.code : "unknown");
        }
        return parsePilotSettlementReport(data, day);
      } catch (error) {
        if (error instanceof PilotSettlementError) throw error;
        throw new PilotSettlementError("unknown");
      }
    },

    async getAftercareOrders(accessToken: string): Promise<AftercareOrder[]> {
      const rows = await orderAftercareRpc("customer_orders_v4", {}, accessToken, "customer_orders_v4");
      if (!Array.isArray(rows)) throw new OrderAftercareError("unknown");
      return rows.map(parseAftercareOrder);
    },

    async getAftercareOrdersWithAddress(accessToken: string): Promise<AftercareOrderWithAddress[]> {
      const rows = await orderAftercareRpc("customer_orders_v4", {}, accessToken, "customer_orders_v4");
      try {
        return parseAddressedOrders(rows, parseAftercareOrder);
      } catch {
        throw new OrderAftercareError("unknown");
      }
    },

    async getPilotCancellationOrdersWithAddress(accessToken: string): Promise<PilotCancellationOrderWithAddress[]> {
      const rows = await pilotCancellationRequest("/rest/v1/rpc/customer_pilot_orders_v1", {}, accessToken);
      try {
        return parseAddressedOrders(rows, parsePilotCancellationOrder);
      } catch {
        throw new PilotOrderCancellationError("unknown");
      }
    },

    cancelPilotOrder(orderId: string, accessToken: string) {
      return requestPilotOrderCancellation("cancel", orderId, accessToken);
    },

    getPilotOrderCancellationStatus(orderId: string, accessToken: string) {
      return requestPilotOrderCancellation("status", orderId, accessToken);
    },

    cancelPilotSafetyOrder(request: PilotSafetyOrderCancellationRequest, accessToken: string) {
      return requestPilotSafetyOrderCancellation({ ...request, action: "cancel" }, accessToken);
    },

    getPilotSafetyOrderCancellationStatus(orderId: string, accessToken: string) {
      return requestPilotSafetyOrderCancellation({ action: "status", orderId }, accessToken);
    },

    retryPilotSafetyOrderCancellation(orderId: string, accessToken: string) {
      return requestPilotSafetyOrderCancellation({ action: "retry", orderId }, accessToken);
    },

    async getHubPilotSafetyHeldOrders(accessToken: string): Promise<HubPilotSafetyHeldOrder[]> {
      const paths = ["/rest/v1/rpc/hub_pilot_safety_held_orders_v3", "/rest/v1/rpc/hub_pilot_safety_held_orders_v2",
        "/rest/v1/rpc/hub_pilot_safety_held_orders_v1"] as const;
      const { data: rows, resolvedPath } = await pilotSafetyCancellationRequest(paths[0],
        { p_hub_slug: cityCenterHubSlug }, accessToken, undefined, paths.slice(1));
      if (!Array.isArray(rows) || rows.length > 50) throw new PilotSafetyOrderCancellationError("unknown");
      const version = resolvedPath === paths[0] ? 3 : resolvedPath === paths[1] ? 2 : 1;
      const orders = rows.map(row => parsePilotSafetyHeldOrder(row, version));
      if (new Set(orders.map(order => order.orderId)).size !== orders.length) throw new PilotSafetyOrderCancellationError("unknown");
      return orders;
    },

    async getHubPilotSafetyRefundRecovery(accessToken: string): Promise<HubPilotSafetyRefundRecovery[]> {
      const { data: rows } = await pilotSafetyCancellationRequest("/rest/v1/rpc/hub_pilot_safety_refund_recovery_v1",
        { p_hub_slug: cityCenterHubSlug }, accessToken);
      if (!Array.isArray(rows) || rows.length > 25) throw new PilotSafetyOrderCancellationError("unknown");
      const refunds = rows.map((row): HubPilotSafetyRefundRecovery => {
        if (!isRecord(row) || !isCheckoutQuoteUuid(row.order_id) || row.safety_cancellation !== true ||
            typeof row.retryable !== "boolean" || (row.retryable && row.refund_status !== "pending")) {
          throw new PilotSafetyOrderCancellationError("unknown");
        }
        const summary = parsePilotOrderCancellationSummary({
          orderId: row.order_id, status: "cancelled", cancelledAt: row.cancelled_at,
          refundStatus: row.refund_status, refundAmountPaise: row.amount_paise
        }, row.order_id);
        if (!summary) throw new PilotSafetyOrderCancellationError("unknown");
        return { ...summary, retryable: row.retryable };
      });
      if (new Set(refunds.map(refund => refund.orderId)).size !== refunds.length) {
        throw new PilotSafetyOrderCancellationError("unknown");
      }
      return refunds;
    },

    async getHubPilotCancellationRefunds(accessToken: string): Promise<HubPilotCancellationRefund[]> {
      const rows = await pilotCancellationRequest("/rest/v1/rpc/hub_pilot_cancellation_refunds_v1",
        { p_hub_slug: cityCenterHubSlug }, accessToken);
      if (!Array.isArray(rows) || rows.length > 25) throw new PilotOrderCancellationError("unknown");
      const refunds = rows.map(parseHubPilotCancellationRefund);
      if (new Set(refunds.map(refund => refund.orderId)).size !== refunds.length) {
        throw new PilotOrderCancellationError("unknown");
      }
      return refunds;
    },

    async getOrderReceipt(orderId: string, accessToken: string): Promise<OrderReceipt | null> {
      if (!isCheckoutQuoteUuid(orderId)) throw new OrderAftercareError("invalid_request");
      const id = orderId.toLowerCase();
      const row = await orderAftercareRpc("customer_order_receipt_v1", { p_order_id: id }, accessToken,
        "customer_pilot_order_receipt_v1");
      if (row === null) return null;
      try {
        return parseOrderReceipt(row, id, usePilotOrderAftercare);
      } catch (error) {
        if (error instanceof OrderAftercareError) throw error;
        throw new OrderAftercareError("unknown");
      }
    },

    async openOrderSupport({ orderId, category, requestId }: OrderSupportRequest, accessToken: string): Promise<OrderSupportTicket> {
      if (!isCheckoutQuoteUuid(orderId) || !isCheckoutQuoteUuid(requestId) || !isMember(category, orderSupportCategories)) {
        throw new OrderAftercareError("invalid_request");
      }
      const id = orderId.toLowerCase();
      const rows = await orderAftercareRpc("customer_open_order_support_v1", {
        p_order_id: id, p_category: category, p_request_id: requestId.toLowerCase()
      }, accessToken, "customer_open_pilot_order_support_v1");
      if (!Array.isArray(rows) || rows.length !== 1) throw new OrderAftercareError("unknown");
      const ticket = parseSupportTicket(rows[0]);
      if (ticket.orderId !== id || ticket.category !== category) throw new OrderAftercareError("unknown");
      return ticket;
    },

    async getHubOrderSupport(offset: number, accessToken: string): Promise<HubOrderSupport> {
      if (!isCount(offset) || offset > 2147483647) throw new OrderAftercareError("invalid_request");
      const data = await orderAftercareRpc("hub_order_support_v1", { p_hub_slug: cityCenterHubSlug, p_offset: offset },
        accessToken, "hub_pilot_order_support_v1");
      if (!isRecord(data) || !Array.isArray(data.tickets) || data.tickets.length > 25 ||
          !isCount(data.total_count) || data.total_count < data.tickets.length) throw new OrderAftercareError("unknown");
      const tickets = data.tickets.map(parseSupportTicket);
      if (new Set(tickets.map(ticket => ticket.ticketId)).size !== tickets.length) throw new OrderAftercareError("unknown");
      return { tickets, totalCount: data.total_count };
    },

    async resolveOrderSupport(ticketId: string, accessToken: string): Promise<OrderSupportTicket> {
      if (!isCheckoutQuoteUuid(ticketId)) throw new OrderAftercareError("invalid_request");
      const id = ticketId.toLowerCase();
      const rows = await orderAftercareRpc("resolve_order_support_v1", { p_ticket_id: id }, accessToken,
        "resolve_pilot_order_support_v1");
      if (!Array.isArray(rows) || rows.length !== 1) throw new OrderAftercareError("unknown");
      const ticket = parseSupportTicket(rows[0]);
      if (ticket.ticketId !== id || ticket.status !== "resolved") throw new OrderAftercareError("unknown");
      return ticket;
    },

    getHubCheckoutControl(accessToken: string) {
      return checkoutControlRpc("hub_checkout_control_v1", {}, accessToken);
    },

    async getHubOperationsOverview(accessToken: string): Promise<HubOperationsOverview> {
      if (!accessToken || base !== stagingProjectUrl) throw new Error("Operations overview unavailable");
      const args = { p_hub_slug: cityCenterHubSlug };
      const current = await postJson("/rest/v1/rpc/hub_operations_overview_v2", args, accessToken);
      if (current.ok) return parseOperationsOverview(current.data, true);
      if (!isMissingRpc(current.status, current.data)) {
        throw new Error("Operations overview request failed");
      }
      const legacy = await postJson("/rest/v1/rpc/hub_operations_overview_v1", args, accessToken);
      if (!legacy.ok) throw new Error("Operations overview request failed");
      return parseOperationsOverview(legacy.data, false);
    },

    async getHubDeliveryDeadlines(serviceDate: string | null, accessToken: string): Promise<HubDeliveryDeadlines> {
      if (!accessToken || base !== stagingProjectUrl) throw new Error("Delivery deadlines unavailable");
      if (serviceDate !== null && !isServiceDate(serviceDate)) throw new Error("Invalid service date");
      const { ok, data } = await postJson("/rest/v1/rpc/hub_delivery_deadlines_v1", {
        p_hub_slug: cityCenterHubSlug, p_service_date: serviceDate
      }, accessToken);
      if (!ok) throw new Error("Delivery deadlines request failed");
      return parseHubDeliveryDeadlines(data, serviceDate);
    },

    async setHubCheckoutControl(request: CheckoutControlRequest, accessToken: string) {
      const { checkoutEnabled, expectedRevision, requestId, reason } = request ?? {};
      const trimmedReason = typeof reason === "string" ? reason.trim() : "";
      const reasonLength = [...trimmedReason].length;
      if (typeof checkoutEnabled !== "boolean" || !isCheckoutQuoteUuid(expectedRevision) || !isCheckoutQuoteUuid(requestId) ||
          reasonLength < 3 || reasonLength > 160 || /\p{Cc}/u.test(trimmedReason)) {
        throw new CheckoutControlError("invalid_request");
      }
      return checkoutControlRpc("hub_set_checkout_control_v1", {
        p_checkout_enabled: checkoutEnabled, p_expected_revision: expectedRevision, p_request_id: requestId, p_reason: trimmedReason
      }, accessToken);
    },

    getHubCheckoutWindows(accessToken: string) {
      return checkoutWindowsRpc("hub_checkout_windows_v1", {}, accessToken);
    },

    updateHubCheckoutWindows(request: CheckoutWindowRequest, accessToken: string) {
      return checkoutWindowsRpc("hub_update_checkout_windows_v1", {
        p_action: request.action, p_expected_revision: request.expectedRevision, p_request_id: request.requestId,
        p_reason: request.reason.trim(), p_starts_at: request.action === "schedule" ? request.startsAt : null,
        p_ends_at: request.action === "schedule" ? request.endsAt : null,
        p_order_limit: request.action === "schedule" ? request.orderLimit : null,
        p_window_id: request.action === "cancel" ? request.windowId : null
      }, accessToken);
    },

    async getCheckoutWindowAvailability(): Promise<CheckoutWindowAvailability> {
      if (base !== stagingProjectUrl) throw new CheckoutWindowError("forbidden");
      const snapshot = await postJson("/rest/v1/rpc/storefront_checkout_window_status_v1", { p_hub_slug: cityCenterHubSlug });
      if (snapshot.ok) return parseCheckoutWindowAvailability(snapshot.data);
      if (!isMissingRpc(snapshot.status, snapshot.data)) throw new CheckoutWindowError("unknown");
      return { status: await getCheckoutAvailability() ? "open" : "paused", opensAt: null };
    },

    getCheckoutAvailability,

    async advanceFulfillment(request: FulfillmentRequest, accessToken: string) {
      const rows = await fulfillmentRpc("advance_order_fulfillment_v1", {
        p_order_id: request.orderId,
        p_action: request.action,
        p_request_id: request.requestId,
        p_rider_id: request.riderId ?? null,
        p_delivery_pin: request.deliveryPin ?? null
      }, accessToken);
      const row = Array.isArray(rows) && rows.length === 1 ? rows[0] : undefined;
      if (!isRecord(row) || row.order_id !== request.orderId) throw new FulfillmentError("unknown");
      if (row.error_code !== null) {
        throw new FulfillmentError(isMember(row.error_code, fulfillmentErrors) ? row.error_code : "unknown");
      }
      return parseFulfillmentUpdate(row);
    },

    reassignStagingDelivery(request: DeliveryReassignmentRequest, accessToken: string) {
      return reassignDelivery(request, accessToken, false);
    },

    reassignPilotDelivery(request: DeliveryReassignmentRequest, accessToken: string) {
      return reassignDelivery(request, accessToken, true);
    },

    async getDeliveryPin(orderId: string, accessToken: string) {
      const pin = await fulfillmentRpc("get_order_delivery_pin_v1", { p_order_id: orderId }, accessToken);
      if (pin === null || (typeof pin === "string" && /^\d{6}$/.test(pin))) return pin;
      throw new FulfillmentError("unknown");
    }
  };
}
