import type { Session, SupabaseClient } from '@supabase/supabase-js';
import { useEffect, useState } from 'react';
import { AppState, Platform } from 'react-native';

import { activeCustomerSession } from './customerAuth';

type Auth = SupabaseClient['auth'];

export function useCustomerSession(auth: Auth | null, stagingEmail: boolean) {
  const [snapshot, setSnapshot] = useState<{ auth: Auth; session: Session | null } | null>(null);
  const session = snapshot?.auth === auth ? activeCustomerSession(snapshot.session, stagingEmail) : null;

  useEffect(() => {
    if (!auth) return;

    const { data: { subscription } } = auth.onAuthStateChange((_event, nextSession) => {
      setSnapshot({ auth, session: nextSession });
    });
    if (Platform.OS === 'web') return () => subscription.unsubscribe();

    const refreshInForeground = (state: typeof AppState.currentState) => {
      if (state === 'active') void auth.startAutoRefresh();
      else void auth.stopAutoRefresh();
    };
    const listener = AppState.addEventListener('change', refreshInForeground);
    refreshInForeground(AppState.currentState);
    return () => {
      subscription.unsubscribe();
      listener.remove();
      void auth.stopAutoRefresh();
    };
  }, [auth]);

  useEffect(() => {
    if (!session?.expires_at) return;
    const timeUntilExpiry = session.expires_at * 1_000 - Date.now();
    const timer = setTimeout(() => {
      setSnapshot((current) => current?.session === session ? { ...current, session: null } : current);
    }, Math.max(0, timeUntilExpiry));
    return () => clearTimeout(timer);
  }, [session]);

  return { session, restoring: auth !== null && snapshot?.auth !== auth };
}
