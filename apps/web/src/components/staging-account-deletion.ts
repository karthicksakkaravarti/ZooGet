import type { StagingAccountDeletionReceipt } from "@zooget/core";

const url = process.env.NEXT_PUBLIC_SUPABASE_URL?.trim();
const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim();
export const stagingAccountDeletionConfig = url === "https://ylmsejecbgavymaqscjt.supabase.co" && publishableKey &&
  process.env.NEXT_PUBLIC_ENABLE_STAGING_CUSTOMER_EMAIL === "true" ? { url, publishableKey } : null;

const resetKey = "zooget-staging-storefront-reset";
const receiptKey = "zooget-staging-account-deletion-receipt";

export function readStagingDeletionReceipt(): StagingAccountDeletionReceipt | null {
  try {
    const value = sessionStorage.getItem(receiptKey);
    if (!value) return null;
    const { requestId, receiptSecret } = JSON.parse(value) as Partial<StagingAccountDeletionReceipt>;
    if (typeof requestId === "string" && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(requestId) &&
        typeof receiptSecret === "string" && /^[0-9a-f]{64}$/.test(receiptSecret)) {
      return { requestId, receiptSecret };
    }
  } catch {
    // A blocked or invalid storage entry has no recoverable receipt.
  }
  return null;
}

export function saveStagingDeletionReceipt(receipt: StagingAccountDeletionReceipt | null) {
  try {
    if (receipt) sessionStorage.setItem(receiptKey, JSON.stringify(receipt));
    else sessionStorage.removeItem(receiptKey);
  } catch {
    // The open page can still check or retry with its in-memory receipt.
  }
}

export function readStagingStorefrontReset() {
  try {
    return sessionStorage.getItem(resetKey);
  } catch {
    return null;
  }
}

export function markStagingStorefrontReset() {
  try {
    sessionStorage.setItem(resetKey, String(Date.now()));
  } catch {
    // Returning through the storefront link still starts a fresh in-memory session.
  }
}
