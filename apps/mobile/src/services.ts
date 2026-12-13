import 'react-native-url-polyfill/auto';

import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { createStorefrontClient } from '@zooget/core';

type Services =
  | { kind: 'preview' }
  | { kind: 'unavailable' }
  | {
      kind: 'connected';
      auth: SupabaseClient['auth'];
      storefront: ReturnType<typeof createStorefrontClient>;
      isStaging: boolean;
    };

function configureServices(): Services {
  const url = process.env.EXPO_PUBLIC_SUPABASE_URL?.trim();
  const publishableKey = process.env.EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim();

  if (!url && !publishableKey) return { kind: 'preview' };
  if (!url || !publishableKey) return { kind: 'unavailable' };

  try {
    const storefront = createStorefrontClient({ url, publishableKey });
    const { auth } = createClient(url, publishableKey, {
      auth: {
        autoRefreshToken: true,
        detectSessionInUrl: false,
        // The prototype keeps session tokens in memory between foreground events.
        persistSession: false,
      },
    });

    return {
      kind: 'connected', auth, storefront,
      isStaging: url.replace(/\/+$/, '') === 'https://ylmsejecbgavymaqscjt.supabase.co',
    };
  } catch {
    return { kind: 'unavailable' };
  }
}

export const services = configureServices();
