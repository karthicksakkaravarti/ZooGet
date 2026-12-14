import { useEffect, useRef, useState } from "react";
import {
  CheckoutPaymentError, formatPrice, type CheckoutQuote, type Language, type PilotCheckoutPayment,
  type PilotCheckoutPaymentScope, type createStorefrontClient
} from "@zooget/core";
import { loadRazorpay, type RazorpayCheckout } from "./sandbox-payment";

const paymentCopy = {
  en: {
    title: "Pilot payment", previous: "Previous payment", payable: "Accepted total", pay: "Pay with Razorpay",
    resume: "Resume Razorpay payment", check: "Check payment status", working: "Checking payment…",
    method: "Razorpay payment for your order",
    pending: "Payment is awaiting confirmation.",
    closed: "Razorpay checkout closed. Check your payment before trying again.",
    failed: "Razorpay reported a payment failure. Check the payment status.",
    uncertain: "The payment outcome could not be verified. Check the status of this payment.",
    unavailable: "Payment is currently unavailable.", expired: "The stock hold has expired. Check any payment you already made.",
    confirmed: "Order confirmed.", refundRequired: "The payment needs refund review. Contact support with the payment reference.",
    invalid: "The payment details could not be verified.",
    storage: "This browser couldn’t save payment recovery details. Enable site storage before paying."
  },
  ta: {
    title: "முன்னோட்டக் கட்டணம்", previous: "முந்தைய கட்டணம்", payable: "ஏற்றுக்கொண்ட மொத்தம்", pay: "Razorpay மூலம் செலுத்து",
    resume: "Razorpay கட்டணத்தைத் தொடரவும்", check: "கட்டண நிலையைச் சரிபார்", working: "கட்டணம் சரிபார்க்கப்படுகிறது…",
    method: "உங்கள் ஆர்டருக்கான Razorpay கட்டணம்",
    pending: "கட்டண உறுதிப்படுத்தல் நிலுவையில் உள்ளது.",
    closed: "Razorpay கட்டணச் சாளரம் மூடப்பட்டது. மீண்டும் முயல்வதற்கு முன் கட்டண நிலையைச் சரிபார்க்கவும்.",
    failed: "கட்டணம் தோல்வியடைந்ததாக Razorpay தெரிவித்தது. கட்டண நிலையைச் சரிபார்க்கவும்.",
    uncertain: "கட்டண முடிவை உறுதி செய்ய முடியவில்லை. இந்தக் கட்டணத்தின் நிலையைச் சரிபார்க்கவும்.",
    unavailable: "கட்டண வசதி தற்போது கிடைக்கவில்லை.", expired: "இருப்பு ஒதுக்கீடு காலாவதியானது. ஏற்கனவே செலுத்திய கட்டணத்தைச் சரிபார்க்கவும்.",
    confirmed: "ஆர்டர் உறுதி செய்யப்பட்டது.", refundRequired: "கட்டணத்தைத் திருப்பித் தருவது பற்றி ஆய்வு தேவை. கட்டணக் குறிப்புடன் உதவி மையத்தை அணுகவும்.",
    invalid: "கட்டண விவரங்களை உறுதிசெய்ய முடியவில்லை.",
    storage: "கட்டணத்தை மீட்டறிய வேண்டிய விவரங்களை உலாவியால் சேமிக்க முடியவில்லை. செலுத்தும் முன் தளச் சேமிப்பை அனுமதிக்கவும்."
  }
};

type Attempt = {
  scope: PilotCheckoutPaymentScope;
  expiresAt: string;
  status?: PilotCheckoutPayment["status"] | "expired";
  gatewayOrderId?: string;
  orderId?: string | null;
  notice?: "closed" | "failed";
  error?: "uncertain" | "unavailable" | "expired" | "invalid" | "storage";
};

type PilotPaymentProps = {
  client: ReturnType<typeof createStorefrontClient>;
  projectUrl: string;
  userId: string;
  accessToken: string;
  language: Language;
  quote?: CheckoutQuote;
  reservationId?: string;
  operationPending: boolean;
  isOwnerCurrent: () => boolean;
  lockPayment: () => (() => void) | undefined;
  onConfirmed: (scope: PilotCheckoutPaymentScope) => void;
};

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const gatewayOrderId = /^order_[a-zA-Z0-9]{1,64}$/;

function identity({ scope }: Attempt) {
  return `${scope.reservationId}:${scope.quoteId}`;
}

function recoveryAttempt(raw: string | null): Attempt | undefined {
  const row = JSON.parse(raw ?? "null");
  if (!row || typeof row !== "object" || !row.scope || typeof row.scope !== "object") return undefined;
  const { reservationId, quoteId, payablePaise } = row.scope;
  if (typeof reservationId !== "string" || !uuid.test(reservationId) || typeof quoteId !== "string" ||
      !uuid.test(quoteId) || typeof payablePaise !== "number" || !Number.isSafeInteger(payablePaise) || payablePaise < 100 ||
      typeof row.expiresAt !== "string" || !Number.isFinite(Date.parse(row.expiresAt))) return undefined;
  const order = row.gatewayOrderId;
  if (order !== undefined && (typeof order !== "string" || !gatewayOrderId.test(order))) return undefined;
  return {
    scope: { reservationId, quoteId, payablePaise }, expiresAt: row.expiresAt, gatewayOrderId: order, status: "pending"
  };
}

function restoreAttempts(prefix: string): Attempt[] {
  const attempts: Attempt[] = [];
  try {
    for (let index = 0; index < localStorage.length; index++) {
      const key = localStorage.key(index);
      if (!key?.startsWith(prefix)) continue;
      try {
        const attempt = recoveryAttempt(localStorage.getItem(key));
        if (attempt && key === prefix + identity(attempt)) attempts.push(attempt);
      } catch {
        // Keep other recoverable payments when this entry is malformed.
      }
    }
  } catch {
    return [];
  }
  return attempts.sort((a, b) => Date.parse(b.expiresAt) - Date.parse(a.expiresAt));
}

function paymentError(error: unknown): Attempt["error"] {
  if (!(error instanceof CheckoutPaymentError)) return "uncertain";
  switch (error.code) {
    case "payment_disabled":
    case "checkout_closed":
      return "unavailable";
    case "reservation_expired":
      return "expired";
    case "quote_required":
    case "quote_mismatch":
    case "payment_mismatch":
    case "invalid_request":
      return "invalid";
    default:
      return "uncertain";
  }
}

export function PilotPayment(props: PilotPaymentProps) {
  const { projectUrl, userId, quote, isOwnerCurrent, language } = props;
  const labels = paymentCopy[language];
  const storagePrefix = `zooget-pilot-payment:${projectUrl}:${userId}:`;
  const [attempts, setAttempts] = useState(() => restoreAttempts(storagePrefix));
  const remembered = useRef(attempts);
  const draft: Attempt | undefined = quote && quote.acceptedAt !== null ? {
    scope: { reservationId: quote.reservationId, quoteId: quote.quoteId, payablePaise: quote.payablePaise }, expiresAt: quote.expiresAt
  } : undefined;
  const current = draft && (attempts.find(candidate => identity(candidate) === identity(draft)) ?? draft);
  const previous = attempts.filter(candidate => !current || identity(candidate) !== identity(current));

  function update(attempt: Attempt) {
    if (!isOwnerCurrent()) return false;
    const key = storagePrefix + identity(attempt);
    let saved = false;
    try {
      const stored = recoveryAttempt(localStorage.getItem(key));
      if (attempt.status === "pending") {
        if (stored && identity(stored) !== identity(attempt)) return false;
        if (stored && (stored.scope.payablePaise !== attempt.scope.payablePaise || stored.expiresAt !== attempt.expiresAt ||
            (stored.gatewayOrderId && attempt.gatewayOrderId && stored.gatewayOrderId !== attempt.gatewayOrderId))) {
          return false;
        }
        const { scope, expiresAt } = attempt;
        const order = attempt.gatewayOrderId ?? stored?.gatewayOrderId;
        localStorage.setItem(key, JSON.stringify({ scope, expiresAt, gatewayOrderId: order }));
      } else if (attempt.status === "confirmed" || attempt.status === "refund_required" ||
          (attempt.status === "expired" && !stored?.gatewayOrderId)) {
        localStorage.removeItem(key);
      }
      saved = true;
    } catch {
      // Storage failure must stop payment handoff. The tab can still check an existing attempt.
    }
    const next = [attempt, ...remembered.current.filter(candidate =>
      identity(candidate) !== identity(attempt) &&
      (candidate.status === "pending" || attempt.status === "pending"))];
    remembered.current = next;
    setAttempts(next);
    return saved;
  }

  if (!current && previous.length === 0) return null;
  return <section className="payment-actions pilot-payment" aria-label={labels.title}>
    {current && <PaymentAttempt key={identity(current)} attempt={current} previous={false} onUpdate={update} {...props} />}
    {previous.map(attempt => <PaymentAttempt key={identity(attempt)} attempt={attempt} previous onUpdate={update} {...props} />)}
  </section>;
}

function PaymentAttempt({
  attempt, previous, client, accessToken, reservationId, operationPending, isOwnerCurrent, lockPayment, onConfirmed, onUpdate, language
}: Pick<PilotPaymentProps, "client" | "accessToken" | "reservationId" | "operationPending" | "isOwnerCurrent" |
  "lockPayment" | "onConfirmed" | "language"> & { attempt: Attempt; previous: boolean; onUpdate: (attempt: Attempt) => boolean }) {
  const [working, setWorking] = useState(false);
  const mounted = useRef(false);
  const operation = useRef<(() => void) | undefined>(undefined);
  const modal = useRef<RazorpayCheckout | undefined>(undefined);
  const labels = paymentCopy[language];
  const { scope } = attempt;

  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      const checkout = modal.current;
      modal.current = undefined;
      operation.current?.();
      checkout?.close?.();
    };
  }, []);

  function begin() {
    if (!mounted.current || !isOwnerCurrent() || operation.current) return undefined;
    const unlock = lockPayment();
    if (!unlock) return undefined;
    setWorking(true);
    const finish = () => {
      if (operation.current !== finish) return;
      operation.current = undefined;
      unlock();
      if (mounted.current) setWorking(false);
    };
    operation.current = finish;
    return finish;
  }

  function active(finish: () => void) {
    return mounted.current && isOwnerCurrent() && operation.current === finish;
  }

  function applyResult(result: PilotCheckoutPayment, expected: Attempt) {
    const order = result.gateway?.orderId;
    if (result.mode !== "live" || result.currency !== "INR" || result.reservationId !== scope.reservationId ||
        result.quoteId !== scope.quoteId || result.amountPaise !== scope.payablePaise ||
        (order && expected.gatewayOrderId && order !== expected.gatewayOrderId) ||
        (result.status === "confirmed" && !result.orderId)) throw new CheckoutPaymentError("payment_mismatch");
    const current = { ...expected, status: result.status, orderId: result.orderId,
      gatewayOrderId: order ?? expected.gatewayOrderId, error: undefined, notice: undefined };
    const persisted = onUpdate(current);
    if (result.status === "confirmed") onConfirmed(scope);
    return { current, persisted };
  }

  function showError(error: unknown, expected: Attempt, checking = false) {
    const code = paymentError(error);
    const expired = checking && error instanceof CheckoutPaymentError && error.code === "reservation_expired" &&
      error.httpStatus === 404 && Date.now() >= Date.parse(expected.expiresAt) && !expected.gatewayOrderId;
    onUpdate({ ...expected, status: expired ? "expired" : "pending", error: code, notice: undefined });
  }

  async function check() {
    const finish = begin();
    if (!finish) return;
    try {
      const result = await client.getPilotCheckoutPayment(scope, accessToken);
      if (active(finish)) applyResult(result, attempt);
    } catch (error) {
      if (active(finish)) showError(error, attempt, true);
    } finally {
      finish();
    }
  }

  async function pay() {
    const expiresAt = Date.parse(attempt.expiresAt);
    if (Date.now() >= expiresAt || (reservationId && (previous || reservationId !== scope.reservationId))) return;
    const finish = begin();
    if (!finish) return;
    let current: Attempt = { ...attempt, status: "pending", error: undefined, notice: undefined };
    let awaitingCheckout = false;
    try {
      if (!onUpdate(current)) {
        onUpdate({ ...attempt, error: "storage" });
        return;
      }
      const result = await client.startPilotCheckoutPayment(scope, accessToken);
      if (!active(finish)) return;
      const saved = applyResult(result, current);
      current = saved.current;
      if (result.status !== "pending") return;
      if (!saved.persisted) {
        onUpdate({ ...current, error: "storage" });
        return;
      }
      const gateway = result.gateway;
      if (!gateway || !/^rzp_live_[a-zA-Z0-9]+$/.test(gateway.keyId) || !gatewayOrderId.test(gateway.orderId)) {
        throw new CheckoutPaymentError("payment_mismatch");
      }
      const Razorpay = await loadRazorpay();
      if (!active(finish)) return;
      const remaining = Math.floor((expiresAt - Date.now()) / 1000);
      if (remaining < 1) throw new CheckoutPaymentError("reservation_expired");
      let confirming = false;
      const checkout = new Razorpay({
        key: gateway.keyId, order_id: gateway.orderId, amount: result.amountPaise, currency: "INR",
        name: "ZooGet", description: labels.method, timeout: remaining,
        handler: (receipt) => {
          if (modal.current !== checkout || !active(finish) || confirming) return;
          confirming = true;
          modal.current = undefined;
          const { razorpay_order_id, razorpay_payment_id, razorpay_signature } = receipt ?? {};
          if (razorpay_order_id !== gateway.orderId || typeof razorpay_payment_id !== "string" ||
              typeof razorpay_signature !== "string") {
            showError(new CheckoutPaymentError("payment_mismatch"), current);
            finish();
            return;
          }
          void client.confirmPilotCheckoutPayment(scope, {
            reservationId: scope.reservationId, providerOrderId: razorpay_order_id,
            providerPaymentId: razorpay_payment_id, providerSignature: razorpay_signature
          }, accessToken).then((confirmation) => {
            if (active(finish)) applyResult(confirmation, current);
          }).catch((error: unknown) => {
            if (active(finish)) showError(error, current);
          }).finally(finish);
        },
        modal: { ondismiss: () => {
          if (modal.current !== checkout) return;
          modal.current = undefined;
          if (active(finish)) onUpdate({ ...current, notice: "closed" });
          finish();
        } }
      });
      modal.current = checkout;
      checkout.on("payment.failed", () => {
        if (modal.current === checkout && active(finish)) onUpdate({ ...current, notice: "failed" });
      });
      checkout.open();
      awaitingCheckout = true;
    } catch (error) {
      modal.current = undefined;
      if (active(finish)) showError(error, current);
    } finally {
      if (!awaitingCheckout) finish();
    }
  }

  const done = attempt.status === "confirmed" || attempt.status === "refund_required" || attempt.status === "expired";
  const mayPay = !done && Date.now() < Date.parse(attempt.expiresAt) &&
    (!reservationId || (!previous && reservationId === scope.reservationId));

  return <div className="pilot-payment-attempt" aria-busy={working}>
    {previous && <p><strong>{labels.previous}</strong> <span className="order-id">#{scope.reservationId.slice(0, 8).toUpperCase()}</span></p>}
    <div className="order-total"><span>{labels.payable}</span><strong>{formatPrice(scope.payablePaise, language)}</strong></div>
    {working && <p role="status">{labels.working}</p>}
    {attempt.error && <p className="error" role="alert">{labels[attempt.error]}</p>}
    {attempt.notice && <p role="status">{labels[attempt.notice]}</p>}
    {attempt.status === "pending" && !attempt.notice && !attempt.error && <p role="status">{labels.pending}</p>}
    {attempt.status === "confirmed" && <p role="status">{labels.confirmed} <span className="order-id">{attempt.orderId}</span></p>}
    {attempt.status === "refund_required" && <p role="status">{labels.refundRequired} <span className="order-id">{scope.reservationId}</span></p>}
    {mayPay && <button className="primary" type="button" onClick={() => void pay()} disabled={operationPending || working}>
      {attempt.status === "pending" ? labels.resume : labels.pay}
    </button>}
    {attempt.status === "pending" && <button className="quiet" type="button" onClick={() => void check()}
      disabled={operationPending || working}>{labels.check}</button>}
  </div>;
}
