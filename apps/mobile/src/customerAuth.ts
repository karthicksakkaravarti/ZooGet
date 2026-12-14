import type { Session, SupabaseClient } from '@supabase/supabase-js';
import { isPilotCheckoutQuoteEnabled } from '@zooget/core';

const stagingSupabaseUrl = 'https://ylmsejecbgavymaqscjt.supabase.co';
const stagingWebOrigin = 'https://zoo-get.vercel.app';
const deletionPath = '/account/delete';
const canonicalWebOrigin = /^https:\/\/(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;
const nonPublicWebSuffix = /\.(?:localhost|internal|local|test|invalid|example)$/;
const accountId = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const deletionFixture = /^zooget-deletion-[a-f0-9]{16,32}@example\.com$/;
const deletionReturnKey = 'zooget.staging-account-deletion.return-owner';
const revokedRefreshCodes = new Set([
  'invalid_grant', 'refresh_token_not_found', 'refresh_token_already_used',
  'session_not_found', 'session_expired', 'user_not_found', 'user_banned',
]);
// Keep the existing Supabase storage key when enabling the opt-in on an installed build.
export const stagingAuthStorageKey = 'sb-ylmsejecbgavymaqscjt-auth-token';

type Auth = Pick<SupabaseClient['auth'], 'refreshSession' | 'signOut'>;
type Storage = {
  getItem: (key: string) => Promise<string | null>;
  setItem: (key: string, value: string) => Promise<void>;
  removeItem: (key: string) => Promise<void>;
};
type DeletionReturn =
  | { kind: 'none' | 'retry' }
  | { kind: 'session'; session: Session | null };

export function isStagingSupabaseProject(url: string) {
  return url.replace(/\/+$/, '') === stagingSupabaseUrl;
}

export function isStagingEmailSignInEnabled(url: string, optedIn: boolean) {
  return optedIn && isStagingSupabaseProject(url);
}

export function isStagingAccountDeletionEnabled(url: string, native: boolean, stagingEmail: boolean, optedIn: boolean) {
  return native && stagingEmail && optedIn && isStagingSupabaseProject(url);
}

export function pilotAccountDeletionPage(
  databaseUrl: string | undefined,
  approvedProject: string | undefined,
  approvedWebOrigin: string | undefined,
  native: boolean,
  optedIn: boolean,
) {
  if (!native || !optedIn || databaseUrl !== databaseUrl?.trim() || approvedProject !== approvedProject?.trim() ||
      !isPilotCheckoutQuoteEnabled(databaseUrl, approvedProject) || !approvedWebOrigin ||
      approvedWebOrigin === stagingWebOrigin || canonicalWebOrigin.exec(approvedWebOrigin)?.[0] !== approvedWebOrigin ||
      nonPublicWebSuffix.test(approvedWebOrigin)) return null;
  return `${approvedWebOrigin}${deletionPath}`;
}

export async function openPilotAccountDeletionPage(
  session: Session | null,
  page: string,
  language: 'en' | 'ta',
  openUrl: (url: string) => Promise<unknown>,
) {
  if (!hasConfirmedCustomerPhone(session)) return false;
  await openUrl(language === 'ta' ? `${page}#ta` : page);
  return true;
}

export function hasConfirmedCustomerPhone(session: Session | null) {
  const user = activeCustomerSession(session, false)?.user;
  return Boolean(user && !user.is_anonymous && typeof user.phone_confirmed_at === 'string' &&
    Number.isFinite(Date.parse(user.phone_confirmed_at)));
}

export function isCustomerOwnerId(value: unknown): value is string {
  return typeof value === 'string' && accountId.test(value);
}

export function activeCustomerSession(session: Session | null, stagingEmail: boolean, now = Date.now()) {
  if (!session?.access_token || !isCustomerOwnerId(session.user?.id)) return null;
  if (typeof session.expires_at !== 'number' || !Number.isFinite(session.expires_at) || session.expires_at * 1_000 <= now) {
    return null;
  }
  const signInIdentifier = stagingEmail ? session.user.email : session.user.phone;
  return signInIdentifier?.trim() ? session : null;
}

export function stagingDeletionOwner(session: Session | null) {
  const user = session?.user;
  if (!isCustomerOwnerId(user?.id) || !user.email || user.email !== user.email.trim() ||
      !deletionFixture.test(user.email) || !user.email_confirmed_at || user.phone || user.is_anonymous ||
      user.app_metadata?.provider !== 'email' || user.app_metadata.zooget_deletion_rehearsal !== true) return null;
  return user.id;
}

async function clearDeletionReturn(storage: Storage, owner: string) {
  if (await storage.getItem(deletionReturnKey) === owner) await storage.removeItem(deletionReturnKey);
}

export async function openStagingDeletionPage(
  storage: Storage,
  owner: string,
  language: 'en' | 'ta',
  openUrl: (url: string) => Promise<unknown>,
) {
  try {
    await storage.setItem(deletionReturnKey, owner);
    const page = `${stagingWebOrigin}${deletionPath}`;
    await openUrl(language === 'ta' ? `${page}#ta` : page);
    return 'opened';
  } catch {
    try {
      await clearDeletionReturn(storage, owner);
      return 'unavailable';
    } catch {
      return 'retry';
    }
  }
}

export async function checkStagingDeletionReturn(storage: Storage, auth: Auth, expectedOwner: string | null): Promise<DeletionReturn> {
  try {
    const owner = await storage.getItem(deletionReturnKey);
    if (!isCustomerOwnerId(owner) && !expectedOwner) return { kind: 'none' };

    const raw = await storage.getItem(stagingAuthStorageKey);
    const saved: Session | null = raw ? JSON.parse(raw) : null;
    if (!isCustomerOwnerId(owner) || (expectedOwner && owner !== expectedOwner)) {
      return { kind: 'session', session: saved };
    }
    if (stagingDeletionOwner(saved) !== owner) {
      // A stale marker must not block a signed-out device or a newer account. Never refresh its session here.
      await clearDeletionReturn(storage, owner).catch(() => undefined);
      return { kind: 'session', session: saved };
    }

    // Use the current token in SDK storage, which may have rotated before the browser opened.
    const { data, error } = await auth.refreshSession();
    if (error) {
      if (!error.code || !revokedRefreshCodes.has(error.code) || ![400, 401, 403, 404].includes(error.status ?? 0)) {
        return { kind: 'retry' };
      }
      // A live access token can survive an invalid refresh in the SDK. Explicitly clear its local session.
      const current = await storage.getItem(stagingAuthStorageKey);
      if (current) {
        const persisted: Session = JSON.parse(current);
        if (persisted.user?.id !== owner) return { kind: 'retry' };
        await auth.signOut({ scope: 'local' }).catch(() => undefined);
        // Local sign-out may report an error from the remote revoke after successfully clearing storage.
        if (await storage.getItem(stagingAuthStorageKey)) return { kind: 'retry' };
      }
      await clearDeletionReturn(storage, owner).catch(() => undefined);
      return { kind: 'session', session: null };
    }
    const verified = activeCustomerSession(data.session, true);
    if (!verified || verified.user.id !== owner) return { kind: 'retry' };
    await clearDeletionReturn(storage, owner);
    return { kind: 'session', session: verified };
  } catch {
    return { kind: 'retry' };
  }
}
