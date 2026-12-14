import 'react-native-url-polyfill/auto';

import { createClient, processLock, type SupabaseClient } from '@supabase/supabase-js';
import { createStorefrontClient } from '@zooget/core';

import { isStagingAccountDeletionEnabled, isStagingEmailSignInEnabled, isStagingSupabaseProject, stagingAuthStorageKey } from './customerAuth';
import { customerAuthStorage } from './customerAuthStorage';

type Services =
  | { kind: 'preview' }
  | { kind: 'unavailable' }
  | {
      kind: 'connected';
      auth: SupabaseClient['auth'];
      storefront: ReturnType<typeof createStorefrontClient>;
      isStaging: boolean;
      stagingEmailSignIn: boolean;
      stagingAccountDeletionEnabled: boolean;
      deliveryAddressEnabled: boolean;
      stagingRazorpayCheckoutEnabled: boolean;
    };

function configureServices(): Services {
  const url = process.env.EXPO_PUBLIC_SUPABASE_URL?.trim();
  const publishableKey = process.env.EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim();

  if (!url && !publishableKey) return { kind: 'preview' };
  if (!url || !publishableKey) return { kind: 'unavailable' };

  try {
    const isStaging = isStagingSupabaseProject(url);
    const stagingEmailSignIn = isStagingEmailSignInEnabled(url, process.env.EXPO_PUBLIC_ENABLE_STAGING_EMAIL_SIGN_IN === '1');
    const stagingAccountDeletionEnabled = isStagingAccountDeletionEnabled(
      url, Boolean(customerAuthStorage), stagingEmailSignIn, process.env.EXPO_PUBLIC_ENABLE_STAGING_ACCOUNT_DELETION === '1',
    );
    const deliveryAddressEnabled = isStaging && process.env.EXPO_PUBLIC_ENABLE_DELIVERY_ADDRESS === '1';
    const storefront = createStorefrontClient({ url, publishableKey });
    const { auth } = createClient(url, publishableKey, {
      auth: {
        autoRefreshToken: !stagingAccountDeletionEnabled,
        ...(stagingAccountDeletionEnabled ? { storageKey: stagingAuthStorageKey, lock: processLock } : {}),
        detectSessionInUrl: false,
        storage: customerAuthStorage,
        persistSession: Boolean(customerAuthStorage),
      },
    });

    return {
      kind: 'connected', auth, storefront, isStaging, stagingEmailSignIn, stagingAccountDeletionEnabled, deliveryAddressEnabled,
      stagingRazorpayCheckoutEnabled: deliveryAddressEnabled && stagingEmailSignIn &&
        process.env.EXPO_PUBLIC_ENABLE_STAGING_RAZORPAY_CHECKOUT === '1',
    };
  } catch {
    return { kind: 'unavailable' };
  }
}

export const services = configureServices();
