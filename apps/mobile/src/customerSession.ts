import type { Session, SupabaseClient } from '@supabase/supabase-js';
import { useEffect, useRef, useState } from 'react';
import { AppState, Linking, Platform } from 'react-native';

import { activeCustomerSession, checkStagingDeletionReturn, openStagingDeletionPage, stagingDeletionOwner } from './customerAuth';
import { customerAuthStorage } from './customerAuthStorage';

type Auth = SupabaseClient['auth'];
type Snapshot = { auth: Auth; session: Session | null };
type DeletionRecovery = 'checking' | 'waiting' | 'retry' | null;
type DeletionActions = {
  open: (owner: string, language: 'en' | 'ta') => Promise<boolean>;
  retry: () => void;
};

export function useCustomerSession(auth: Auth | null, stagingEmail: boolean, stagingDeletion: boolean) {
  const [snapshot, setSnapshot] = useState<Snapshot | null>(null);
  const [deletionRecovery, setDeletionRecovery] = useState<DeletionRecovery>(null);
  const deletionActions = useRef<DeletionActions | null>(null);
  const retainedSession = snapshot?.auth === auth ? snapshot.session : null;
  const session = activeCustomerSession(retainedSession, stagingEmail);

  useEffect(() => {
    if (!auth || stagingDeletion) return;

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
  }, [auth, stagingDeletion]);

  useEffect(() => {
    const storage = customerAuthStorage;
    if (!auth || !stagingDeletion || !storage) return;

    let alive = true;
    let foreground = AppState.currentState === 'active';
    let checking = false;
    let opening = false;
    let returnedDuringOpen = false;
    let expectedOwner: string | null = null;
    let duringCheck: Snapshot | null = null;
    let subscription: ReturnType<Auth['onAuthStateChange']>['data']['subscription'] | undefined;

    async function checkReturn() {
      if (!alive || !auth || !storage || checking || opening) return;
      checking = true;
      duringCheck = null;
      setDeletionRecovery((current) => current === null ? null : 'checking');
      try {
        await auth.stopAutoRefresh();
        const result = await checkStagingDeletionReturn(storage, auth, expectedOwner);
        if (!alive) return;
        if (result.kind === 'retry') {
          setDeletionRecovery('retry');
          return;
        }

        if (result.kind === 'session') setSnapshot({ auth, session: result.session });
        if (result.kind === 'none' && duringCheck) setSnapshot(duringCheck);
        expectedOwner = null;
        setDeletionRecovery(null);
        // The SDK may refresh while emitting INITIAL_SESSION. Subscribe only after the cold check.
        subscription ??= auth.onAuthStateChange((_event, nextSession) => {
          const next = { auth, session: nextSession };
          if (checking) duringCheck = next;
          else setSnapshot(next);
        }).data.subscription;
        if (foreground) void auth.startAutoRefresh();
      } catch {
        if (alive) setDeletionRecovery('retry');
      } finally {
        checking = false;
      }
    }

    deletionActions.current = {
      retry: () => { void checkReturn(); },
      open: async (owner, language) => {
        if (opening || checking || expectedOwner) return false;
        opening = true;
        returnedDuringOpen = false;
        try {
          await auth.stopAutoRefresh();
          // Wait for a refresh that was already in flight and check the current owner before writing the marker.
          const { data, error } = await auth.getSession();
          const current = activeCustomerSession(data.session, true);
          if (!alive || error || stagingDeletionOwner(current) !== owner) return false;

          expectedOwner = owner;
          const outcome = await openStagingDeletionPage(storage, owner, language, (url) => Linking.openURL(url));
          if (!alive) return false;
          if (outcome === 'unavailable') {
            expectedOwner = null;
            return false;
          }
          setDeletionRecovery(outcome === 'opened' ? 'waiting' : 'retry');
          return outcome === 'opened';
        } catch {
          return false;
        } finally {
          opening = false;
          if (alive && foreground) {
            if (returnedDuringOpen) void checkReturn();
            else if (!expectedOwner) void auth.startAutoRefresh();
          }
        }
      },
    };

    const listener = AppState.addEventListener('change', (state) => {
      const wasForeground = foreground;
      foreground = state === 'active';
      if (!foreground) void auth.stopAutoRefresh();
      else if (!wasForeground) {
        if (opening) returnedDuringOpen = true;
        else void checkReturn();
      }
    });
    void checkReturn();
    return () => {
      alive = false;
      deletionActions.current = null;
      subscription?.unsubscribe();
      listener.remove();
      void auth.stopAutoRefresh();
    };
  }, [auth, stagingDeletion]);

  useEffect(() => {
    if (!session?.expires_at || deletionRecovery) return;
    const timeUntilExpiry = session.expires_at * 1_000 - Date.now();
    const timer = setTimeout(() => {
      setSnapshot((current) => current?.session === session ? { ...current, session: null } : current);
    }, Math.max(0, timeUntilExpiry));
    return () => clearTimeout(timer);
  }, [session, deletionRecovery]);

  return {
    session, retainedSession, deletionRecovery,
    restoring: auth !== null && snapshot?.auth !== auth,
    openDeletion: (owner: string, language: 'en' | 'ta') => deletionActions.current?.open(owner, language) ?? Promise.resolve(false),
    retryDeletion: () => deletionActions.current?.retry(),
  };
}
