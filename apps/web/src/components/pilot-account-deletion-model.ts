import { isPilotCheckoutQuoteEnabled } from "@zooget/core";

const stagingWebOrigin = "https://zoo-get.vercel.app";
const receiptStorageKey = "zooget-pilot-account-deletion-receipt";
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const secret = /^[0-9a-f]{64}$/;
const timestamp = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/;

type Settings = { databaseUrl?: string; pilotUrl?: string; publishableKey?: string; webOrigin?: string; enabled?: string };
export type PilotDeletionConfig = { databaseUrl: string; publishableKey: string; webOrigin: string };
export type PilotDeletionReceipt = { requestId: string; receiptSecret: string };
export type PilotDeletionStatus = "requested" | "under_review" | "ready_for_erasure";
export type PilotDeletionAcknowledgement = { status: PilotDeletionStatus; requestedAt: string };

const faults = ["invalid_request", "verification_failed", "verification_rate_limited", "deletion_unavailable",
  "account_unavailable", "recent_sign_in_required", "request_conflict", "already_requested", "receipt_unavailable", "unavailable"] as const;
export type PilotDeletionFailure = (typeof faults)[number] | "unknown";

export class PilotDeletionError extends Error {
  readonly code: PilotDeletionFailure;

  constructor(code: PilotDeletionFailure) {
    super(code);
    this.code = code;
  }
}

export function getPilotDeletionConfig({ databaseUrl, pilotUrl, publishableKey, webOrigin, enabled }: Settings): PilotDeletionConfig | null {
  if (enabled !== "true" || !databaseUrl || databaseUrl !== pilotUrl || !isPilotCheckoutQuoteEnabled(databaseUrl, pilotUrl) ||
      !publishableKey || /^sb_publishable_[A-Za-z0-9_-]+$/.exec(publishableKey)?.[0] !== publishableKey ||
      !webOrigin || webOrigin === stagingWebOrigin) return null;
  try {
    const site = new URL(webOrigin);
    if (site.protocol !== "https:" || site.origin !== webOrigin || site.port ||
        !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(site.hostname) ||
        /\.(?:localhost|internal|local|test|invalid|example)$/.test(site.hostname)) return null;
    return { databaseUrl, publishableKey, webOrigin };
  } catch {
    return null;
  }
}

export const pilotDeletionConfig = getPilotDeletionConfig({
  databaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
  pilotUrl: process.env.NEXT_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL,
  publishableKey: process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY,
  webOrigin: process.env.NEXT_PUBLIC_ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN,
  enabled: process.env.NEXT_PUBLIC_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS
});

function object(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : null;
}

function parseReceipt(value: unknown): PilotDeletionReceipt | null {
  const record = object(value);
  const requestId = record?.requestId;
  const receiptSecret = record?.receiptSecret;
  return typeof requestId === "string" && uuid.exec(requestId)?.[0] === requestId &&
    typeof receiptSecret === "string" && secret.exec(receiptSecret)?.[0] === receiptSecret ? { requestId, receiptSecret } : null;
}

export function createPilotDeletionReceipt(): PilotDeletionReceipt {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return { requestId: crypto.randomUUID(), receiptSecret: Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("") };
}

export function readPilotDeletionReceipt() {
  try {
    return parseReceipt(JSON.parse(sessionStorage.getItem(receiptStorageKey) ?? "null"));
  } catch {
    return null;
  }
}

export function savePilotDeletionReceipt(receipt: PilotDeletionReceipt) {
  try {
    sessionStorage.setItem(receiptStorageKey, JSON.stringify(receipt));
  } catch {
    // The current tab can still use the in-memory receipt.
  }
}

export function normalizePilotDeletionPhone(value: string) {
  const national = value.replace(/[\s-]/g, "").replace(/^\+91/, "");
  return /^[6-9][0-9]{9}$/.test(national) ? `+91${national}` : null;
}

export async function requestPilotAccountDeletion({ databaseUrl, publishableKey }: PilotDeletionConfig, receipt: PilotDeletionReceipt,
  proof?: { phone: string; code: string }, fetcher: typeof fetch = fetch): Promise<PilotDeletionAcknowledgement> {
  if (!parseReceipt(receipt) || (proof && (normalizePilotDeletionPhone(proof.phone) !== proof.phone ||
      proof.code.length !== 6 || !/^[0-9]{6}$/.test(proof.code)))) throw new PilotDeletionError("invalid_request");
  const body = { action: proof ? "request" : "status", request_id: receipt.requestId, receipt_secret: receipt.receiptSecret,
    ...(proof ? { phone: proof.phone, code: proof.code } : {}) };
  try {
    const response = await fetcher(`${databaseUrl}/functions/v1/pilot-account-deletion`, {
      method: "POST", credentials: "omit", cache: "no-store", redirect: "error", referrerPolicy: "no-referrer",
      headers: { apikey: publishableKey, "Content-Type": "application/json" }, body: JSON.stringify(body),
      signal: AbortSignal.timeout(20_000)
    });
    const data = object(await response.json());
    if (data && response.ok && Object.keys(data).length === 2 &&
        (data.status === "requested" || data.status === "under_review" || data.status === "ready_for_erasure") &&
        typeof data.requested_at === "string" && timestamp.exec(data.requested_at)?.[0] === data.requested_at &&
        Number.isFinite(Date.parse(data.requested_at))) return { status: data.status, requestedAt: data.requested_at };
    const fault = data && !response.ok && Object.keys(data).length === 1 && faults.find(code => code === data.error);
    if (fault === "receipt_unavailable" && (proof || response.status !== 404)) throw new PilotDeletionError("unknown");
    throw new PilotDeletionError(fault || "unknown");
  } catch (error) {
    if (error instanceof PilotDeletionError) throw error;
    throw new PilotDeletionError("unknown");
  }
}
