import { record } from './payment-http.ts';

type Environment = (key: string) => string | undefined;

function defaultApiKey(keys: string | undefined, format: RegExp) {
  if (!keys) return undefined;
  try {
    const key = record(JSON.parse(keys)).default;
    return typeof key === 'string' && format.test(key) ? key : undefined;
  } catch {
    return undefined;
  }
}

export function supabasePublishableKey(env: Environment) {
  return defaultApiKey(env('SUPABASE_PUBLISHABLE_KEYS'), /^sb_publishable_[A-Za-z0-9_-]+$/) ?? env('SUPABASE_ANON_KEY');
}

export function supabaseServiceRoleKey(env: Environment) {
  return defaultApiKey(env('SUPABASE_SECRET_KEYS'), /^sb_secret_[A-Za-z0-9_-]+$/) ?? env('SUPABASE_SERVICE_ROLE_KEY');
}
