import 'react-native-url-polyfill/auto';

import { createClient, processLock, type SupabaseClient } from '@supabase/supabase-js';
import { createStorefrontClient, isPilotCheckoutQuoteEnabled } from '@zooget/core';

import { isStagingAccountDeletionEnabled, isStagingEmailSignInEnabled, isStagingSupabaseProject, pilotAccountDeletionPage, stagingAuthStorageKey } from './customerAuth';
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
      pilotDeletionPage: string | null;
      deliveryAddressEnabled: boolean;
      pilotCheckoutQuoteEnabled: boolean;
      pilotRazorpayProjectUrl: string | null;
      pilotOrderAftercareEnabled: boolean;
      pilotOrderCancellationEnabled: boolean;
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
    const pilotDeletionPage = pilotAccountDeletionPage(
      process.env.EXPO_PUBLIC_SUPABASE_URL,
      process.env.EXPO_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL,
      process.env.EXPO_PUBLIC_ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN,
      Boolean(customerAuthStorage),
      process.env.EXPO_PUBLIC_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS === '1',
    );
    const stagingAddressEnabled = isStaging && process.env.EXPO_PUBLIC_ENABLE_DELIVERY_ADDRESS === '1';
    const pilotCheckoutQuoteEnabled = isPilotCheckoutQuoteEnabled(url, process.env.EXPO_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL);
    const pilotRazorpayProjectUrl = pilotCheckoutQuoteEnabled && customerAuthStorage &&
      process.env.EXPO_PUBLIC_ENABLE_RAZORPAY_PILOT_CHECKOUT === '1' ? url : null;
    const pilotOrderAftercareEnabled = pilotCheckoutQuoteEnabled && process.env.EXPO_PUBLIC_ENABLE_PILOT_ORDER_AFTERCARE === '1';
    const pilotOrderCancellationEnabled = pilotOrderAftercareEnabled &&
      process.env.EXPO_PUBLIC_ENABLE_PILOT_ORDER_CANCELLATIONS === '1';
    const storefront = createStorefrontClient({
      url, publishableKey, pilotPaymentProjectUrl: pilotRazorpayProjectUrl ?? undefined,
      pilotOrderAftercareProjectUrl: pilotOrderAftercareEnabled ? url : undefined,
      pilotOrderCancellationProjectUrl: pilotOrderCancellationEnabled ? url : undefined,
    });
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
      kind: 'connected', auth, storefront, isStaging, stagingEmailSignIn, stagingAccountDeletionEnabled, pilotDeletionPage,
      pilotCheckoutQuoteEnabled, pilotRazorpayProjectUrl, pilotOrderAftercareEnabled, pilotOrderCancellationEnabled,
      deliveryAddressEnabled: stagingAddressEnabled || pilotCheckoutQuoteEnabled,
      stagingRazorpayCheckoutEnabled: stagingAddressEnabled && stagingEmailSignIn &&
        process.env.EXPO_PUBLIC_ENABLE_STAGING_RAZORPAY_CHECKOUT === '1',
    };
  } catch {
    return { kind: 'unavailable' };
  }
}

export const services = configureServices();
