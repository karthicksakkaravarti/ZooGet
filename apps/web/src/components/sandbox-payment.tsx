import { useEffect, useRef, useState } from "react";
import {
  CheckoutPaymentError, type CheckoutPayment, type CheckoutReservation, type Language, type createStorefrontClient
} from "@zooget/core";
import { copy } from "./copy";

type Labels = (typeof copy)[Language];
type PaymentError = keyof Labels["paymentErrors"];
type Attempt = {
  reservationId: string;
  status?: CheckoutPayment["status"];
  orderId?: string | null;
  error?: PaymentError;
  notice?: "paymentClosed" | "paymentFailed";
};

type RazorpayReceipt = { razorpay_order_id?: string; razorpay_payment_id?: string; razorpay_signature?: string };
type RazorpayOptions = {
  key: string;
  order_id: string;
  amount: number;
  currency: "INR";
  name: string;
  description: string;
  timeout: number;
  handler: (receipt: RazorpayReceipt) => void;
  modal: { ondismiss: () => void };
};
export type RazorpayCheckout = { open(): void; close?(): void; on(event: "payment.failed", report: () => void): void };
type RazorpayConstructor = new (options: RazorpayOptions) => RazorpayCheckout;

let razorpayLoading: Promise<RazorpayConstructor> | undefined;

export function loadRazorpay(): Promise<RazorpayConstructor> {
  const browser = window as Window & { Razorpay?: RazorpayConstructor };
  if (browser.Razorpay) return Promise.resolve(browser.Razorpay);
  if (razorpayLoading) return razorpayLoading;

  razorpayLoading = new Promise<RazorpayConstructor>((resolve, reject) => {
    const script = document.createElement("script");
    script.src = "https://checkout.razorpay.com/v1/checkout.js";
    script.async = true;
    const unavailable = () => {
      clearTimeout(timeout);
      script.remove();
      reject(new Error("Test checkout unavailable"));
    };
    const timeout = setTimeout(unavailable, 8_000);
    script.onload = () => {
      if (!browser.Razorpay) return unavailable();
      clearTimeout(timeout);
      resolve(browser.Razorpay);
    };
    script.onerror = unavailable;
    document.head.append(script);
  }).catch((error: unknown) => {
    razorpayLoading = undefined;
    throw error;
  });

  return razorpayLoading;
}

function paymentError(error: unknown): PaymentError {
  if (!(error instanceof CheckoutPaymentError)) return "unknown";
  return (["forbidden", "payment_disabled", "payment_pending", "reservation_expired"] as const)
    .find(code => code === error.code) ?? "unknown";
}

export function SandboxPayment({ reservation, releasePending, client, accessToken, labels, lockPayment, onConfirmed }: {
  reservation: CheckoutReservation | null;
  releasePending: boolean;
  client: ReturnType<typeof createStorefrontClient>;
  accessToken: string;
  labels: Labels;
  lockPayment: () => (() => void) | undefined;
  onConfirmed: (reservationId: string) => void;
}) {
  const [attempt, setAttempt] = useState<Attempt>();
  const [working, setWorking] = useState(false);
  const mounted = useRef(false);
  const endOperation = useRef<(() => void) | undefined>(undefined);
  const modal = useRef<RazorpayCheckout | undefined>(undefined);
  const current = reservation && attempt?.reservationId !== reservation.id ? undefined : attempt;

  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      endOperation.current?.();
      modal.current?.close?.();
    };
  }, []);

  function beginOperation() {
    const unlock = lockPayment();
    if (!unlock) return undefined;
    setWorking(true);
    const finish = () => {
      if (endOperation.current !== finish) return;
      endOperation.current = undefined;
      unlock();
      if (mounted.current) setWorking(false);
    };
    endOperation.current = finish;
    return finish;
  }

  function showError(reservationId: string, error: unknown) {
    if (mounted.current) setAttempt({ reservationId, error: paymentError(error) });
  }

  function showResult(reservationId: string, result: CheckoutPayment) {
    if (!mounted.current) return;
    if (result.reservationId !== reservationId || (result.status === "confirmed" && !result.orderId)) {
      throw new Error("Invalid checkout status");
    }
    setAttempt({ reservationId, status: result.status, orderId: result.orderId });
    if (result.status === "confirmed") onConfirmed(reservationId);
  }

  async function refreshPayment() {
    if (!current) return;
    const finish = beginOperation();
    if (!finish) return;
    try {
      showResult(current.reservationId, await client.getPaymentStatus(current.reservationId, accessToken));
    } catch (error) {
      showError(current.reservationId, error);
    } finally {
      finish();
    }
  }

  async function openPayment() {
    if (!reservation || releasePending || Date.parse(reservation.expiresAt) <= Date.now()) return;
    const finish = beginOperation();
    if (!finish) return;
    const { id, expiresAt } = reservation;
    setAttempt({ reservationId: id });

    try {
      const payment = await client.startPayment(id, accessToken);
      showResult(id, payment);
      if (!mounted.current || payment.status !== "pending") {
        finish();
        return;
      }

      const gateway = payment.gateway;
      if (!gateway) {
        finish();
        return;
      }
      if (!/^rzp_test_[A-Za-z0-9]+$/.test(gateway.keyId) ||
          payment.currency !== "INR" || payment.amountPaise !== reservation.subtotalPaise) {
        throw new CheckoutPaymentError("payment_disabled");
      }
      const Razorpay = await loadRazorpay();
      if (!mounted.current) return;
      const remainingMs = Date.parse(expiresAt) - Date.now();
      if (remainingMs <= 0) throw new CheckoutPaymentError("reservation_expired");

      let dismissed = false;
      let confirming = false;
      const checkout = new Razorpay({
        key: gateway.keyId,
        order_id: gateway.orderId,
        amount: payment.amountPaise,
        currency: payment.currency,
        name: "ZooGet",
        description: labels.testPayment,
        timeout: Math.max(1, Math.floor(remainingMs / 1000)),
        handler: (receipt) => {
          if (!mounted.current || confirming) return;
          confirming = true;
          const finishConfirmation = dismissed ? beginOperation() : finish;
          if (!finishConfirmation) return;
          const { razorpay_order_id, razorpay_payment_id, razorpay_signature } = receipt ?? {};
          if (razorpay_order_id !== gateway.orderId || !razorpay_payment_id || !razorpay_signature) {
            showError(id, new Error("Checkout callback incomplete"));
            finishConfirmation();
            return;
          }
          void client.confirmPayment({
            reservationId: id,
            providerOrderId: razorpay_order_id,
            providerPaymentId: razorpay_payment_id,
            providerSignature: razorpay_signature
          }, accessToken).then((result) => showResult(id, result)).catch((error: unknown) => showError(id, error))
            .finally(finishConfirmation);
        },
        modal: { ondismiss: () => {
          dismissed = true;
          if (modal.current === checkout) modal.current = undefined;
          if (confirming) return;
          if (mounted.current) setAttempt({ reservationId: id, status: "pending", notice: "paymentClosed" });
          finish();
        } }
      });
      modal.current = checkout;
      checkout.on("payment.failed", () => {
        if (mounted.current && !dismissed && !confirming) {
          setAttempt({ reservationId: id, status: "pending", notice: "paymentFailed" });
        }
      });
      checkout.open();
    } catch (error) {
      modal.current = undefined;
      showError(id, error);
      finish();
    }
  }

  if (!reservation && !current) return null;
  const completed = current?.status === "confirmed" || current?.status === "refund_required";

  return <div className="payment-actions" aria-busy={working}>
    {reservation && !completed && <>
      <p>{labels.testPaymentNote}</p>
      <button className="primary" onClick={openPayment} disabled={working || releasePending}>
        {working ? labels.working : labels.testPayment}
      </button>
    </>}
    {current?.error && <p className="error" role="alert">{labels.paymentErrors[current.error]}</p>}
    {current?.notice && <p role="status">{labels[current.notice]}</p>}
    {current?.status === "pending" && !current.notice && <p role="status">{labels.paymentPending}</p>}
    {current?.status === "refund_required" && <p role="status">{labels.paymentRefundRequired}</p>}
    {current?.status === "confirmed" && <p role="status">
      <strong>{labels.paymentConfirmed}</strong><br /><span className="order-id">{current.orderId}</span>
    </p>}
    {current && !completed && <button className="quiet" onClick={refreshPayment} disabled={working || releasePending}>
      {labels.refreshPayment}
    </button>}
  </div>;
}
