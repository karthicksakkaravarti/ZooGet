import type { Session } from '@supabase/supabase-js';

const stagingSupabaseUrl = 'https://ylmsejecbgavymaqscjt.supabase.co';
const accountId = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;

export function isStagingSupabaseProject(url: string) {
  return url.replace(/\/+$/, '') === stagingSupabaseUrl;
}

export function isStagingEmailSignInEnabled(url: string, optedIn: boolean) {
  return optedIn && isStagingSupabaseProject(url);
}

export function activeCustomerSession(session: Session | null, stagingEmail: boolean, now = Date.now()) {
  if (!session?.access_token || !accountId.test(session.user?.id ?? '')) return null;
  if (typeof session.expires_at !== 'number' || !Number.isFinite(session.expires_at) || session.expires_at * 1_000 <= now) {
    return null;
  }
  const signInIdentifier = stagingEmail ? session.user.email : session.user.phone;
  return signInIdentifier?.trim() ? session : null;
}
