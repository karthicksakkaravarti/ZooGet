export const cityCenterHubSlug = "ramanathapuram-city-center";

export type Language = "en" | "ta";
export type CatalogProduct = {
  id: string;
  slug: string;
  nameEn: string;
  nameTa: string;
  packSize: string;
  pricePaise: number;
  category: "pantry" | "produce" | "household";
};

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

export type CustomerOrder = {
  id: string;
  reservationId: string;
  status: "confirmed";
  subtotalPaise: number;
  createdAt: string;
  items: CheckoutReservation["items"];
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

const knownPaymentErrors = ["payment_disabled", "reservation_expired", "payment_pending"] as const;
export type CheckoutPaymentErrorCode = (typeof knownPaymentErrors)[number] | "unknown";

export class CheckoutPaymentError extends Error {
  readonly code: CheckoutPaymentErrorCode;

  constructor(code: CheckoutPaymentErrorCode) {
    super(code);
    this.name = "CheckoutPaymentError";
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

function parseProduct(row: unknown): CatalogProduct {
  if (!isRecord(row)) throw new Error("Invalid catalog response");

  const { id, slug, name_en, name_ta, pack_size, price_paise, category } = row;
  if (
    typeof id !== "string" || typeof slug !== "string" ||
    typeof name_en !== "string" || typeof name_ta !== "string" ||
    typeof pack_size !== "string" || typeof price_paise !== "number" ||
    !Number.isSafeInteger(price_paise) || price_paise <= 0 ||
    (category !== "pantry" && category !== "produce" && category !== "household")
  ) {
    throw new Error("Invalid catalog response");
  }

  return { id, slug, nameEn: name_en, nameTa: name_ta, packSize: pack_size, pricePaise: price_paise, category };
}

function parseReservation(data: unknown): CheckoutReservation {
  const row = Array.isArray(data) && data.length === 1 ? data[0] : undefined;
  if (!isRecord(row)) throw new CheckoutError("unknown");

  const { reservation_id, expires_at, subtotal_paise, items } = row;
  if (typeof reservation_id !== "string" || !reservation_id || typeof expires_at !== "string" ||
      !Number.isFinite(Date.parse(expires_at)) || typeof subtotal_paise !== "number" ||
      !Number.isSafeInteger(subtotal_paise) || subtotal_paise <= 0) {
    throw new CheckoutError("unknown");
  }
  return { id: reservation_id, expiresAt: expires_at, subtotalPaise: subtotal_paise, items: parseCheckoutItems(items, subtotal_paise) };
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

function parsePayment(data: unknown, expectedReservation: string): CheckoutPayment {
  if (!isRecord(data)) throw new CheckoutPaymentError("unknown");
  const { reservationId, status, orderId, amountPaise, currency, gateway } = data;
  if (reservationId !== expectedReservation || currency !== "INR" || typeof amountPaise !== "number" ||
      !Number.isSafeInteger(amountPaise) || amountPaise < 100 ||
      (status !== "pending" && status !== "confirmed" && status !== "refund_required") ||
      (status === "confirmed" ? typeof orderId !== "string" || !orderId : orderId !== null)) {
    throw new CheckoutPaymentError("unknown");
  }
  let sandboxGateway: CheckoutPayment["gateway"] = null;
  if (gateway !== null) {
    if (status !== "pending" || !isRecord(gateway) ||
        typeof gateway.keyId !== "string" || !/^rzp_test_[A-Za-z0-9]+$/.test(gateway.keyId) ||
        typeof gateway.orderId !== "string" || !/^order_[A-Za-z0-9]+$/.test(gateway.orderId)) {
      throw new CheckoutPaymentError("unknown");
    }
    sandboxGateway = { keyId: gateway.keyId, orderId: gateway.orderId };
  }
  return {
    reservationId: expectedReservation, status, orderId: typeof orderId === "string" ? orderId : null, amountPaise, currency,
    gateway: sandboxGateway
  };
}

function parseCustomerOrder(row: unknown): CustomerOrder {
  if (!isRecord(row)) throw new CheckoutError("unknown");
  const { order_id, reservation_id, status, subtotal_paise, created_at, items } = row;
  if (typeof order_id !== "string" || !order_id || typeof reservation_id !== "string" || !reservation_id ||
      status !== "confirmed" || typeof subtotal_paise !== "number" || !Number.isSafeInteger(subtotal_paise) ||
      subtotal_paise <= 0 || typeof created_at !== "string" || !Number.isFinite(Date.parse(created_at))) {
    throw new CheckoutError("unknown");
  }
  return { id: order_id, reservationId: reservation_id, status, subtotalPaise: subtotal_paise, createdAt: created_at,
    items: parseCheckoutItems(items, subtotal_paise) };
}

export function createStorefrontClient({ url, publishableKey }: { url: string; publishableKey: string }) {
  const base = url.replace(/\/+$/, "");

  async function postJson(path: string, params: Record<string, unknown>, accessToken?: string, timeoutMs = 8_000) {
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
        signal: controller.signal
      });
      const data: unknown = await response.json().catch(() => null);
      return { ok: response.ok, data };
    } finally {
      clearTimeout(timeout);
    }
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

  return {
    async getCatalog() {
      const rows = await rpc("storefront_catalog_v1", { p_hub_slug: cityCenterHubSlug });
      if (!Array.isArray(rows)) throw new Error("Invalid catalog response");
      return rows.map(parseProduct);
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
      const data = await checkoutRpc("reserve_checkout_v1", {
        p_latitude: request.latitude,
        p_longitude: request.longitude,
        p_items: request.items.map(({ productId, quantity }) => ({ product_id: productId, quantity })),
        p_request_id: request.requestId
      }, accessToken);
      return parseReservation(data);
    },

    async releaseCheckout(reservationId: string, accessToken: string) {
      const released = await checkoutRpc("release_checkout_v1", { p_reservation_id: reservationId }, accessToken);
      if (typeof released !== "boolean") throw new CheckoutError("unknown");
      return released;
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

    async getOrders(accessToken: string) {
      const rows = await checkoutRpc("customer_orders_v1", {}, accessToken);
      if (!Array.isArray(rows) || rows.length > 25) throw new CheckoutError("unknown");
      return rows.map(parseCustomerOrder);
    }
  };
}
