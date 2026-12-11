import { failure, fetchJson, json, parseJson, PaymentFault, readBody, uuid } from './payment-http.ts';

const stagingOrigin = 'https://ylmsejecbgavymaqscjt.supabase.co';

type StagingCheckoutConfig = {
  anonKey: string;
  serviceRoleKey: string;
};

export function stagingCheckoutConfig(env: (key: string) => string | undefined): StagingCheckoutConfig | null {
  const databaseUrl = env('SUPABASE_URL')?.trim().replace(/\/+$/, '');
  const anonKey = env('SUPABASE_ANON_KEY')?.trim();
  const serviceRoleKey = env('SUPABASE_SERVICE_ROLE_KEY')?.trim();
  if (databaseUrl !== stagingOrigin || env('ZOOGET_ENABLE_STAGING_TEST_CHECKOUT') !== '1' ||
      !anonKey || !serviceRoleKey) return null;
  return { anonKey, serviceRoleKey };
}

function object(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

function orderFailure(status: number, data: unknown): PaymentFault {
  const { code, message } = object(data);
  if (status === 400 && code === 'P0001') {
    if (message === 'forbidden') return new PaymentFault(403, message);
    if (message === 'checkout_closed' || message === 'outside_zone' || message === 'reservation_expired' ||
        message === 'payment_conflict' || message === 'stock_unavailable' || message === 'payment_amount_below_minimum') {
      return new PaymentFault(409, message);
    }
  }
  return new PaymentFault(503, 'payment_pending');
}

export function stagingCheckoutHandler(config: StagingCheckoutConfig | null, fetcher: typeof fetch = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== 'POST') return json({ code: 'invalid_request' }, 405, { Allow: 'POST' });
    if (!config) return json({ code: 'payment_disabled' }, 503);

    try {
      const authorization = request.headers.get('authorization');
      if (!authorization || !/^Bearer [^\s]+$/i.test(authorization)) throw new PaymentFault(401, 'unauthorized');
      const body = parseJson(await readBody(request, 1024));
      if (Object.keys(body).length !== 1 || typeof body.reservationId !== 'string' || !uuid.test(body.reservationId)) {
        throw new PaymentFault(400, 'invalid_request');
      }
      const reservationId = body.reservationId.toLowerCase();

      const identity = await fetchJson(fetcher, `${stagingOrigin}/auth/v1/user`, {
        headers: { apikey: config.anonKey, Authorization: authorization }
      });
      if (identity.response.status === 401 || identity.response.status === 403) throw new PaymentFault(401, 'unauthorized');
      const { id } = object(identity.data);
      if (!identity.response.ok || typeof id !== 'string' || !uuid.test(id)) throw new PaymentFault(503, 'payment_pending');

      const result = await fetchJson(fetcher, `${stagingOrigin}/rest/v1/rpc/place_staging_test_order_v1`, {
        method: 'POST',
        headers: {
          apikey: config.serviceRoleKey,
          Authorization: `Bearer ${config.serviceRoleKey}`,
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({ p_user_id: id, p_reservation_id: reservationId })
      });
      if (!result.response.ok) throw orderFailure(result.response.status, result.data);

      const row = Array.isArray(result.data) && result.data.length === 1 ? object(result.data[0]) : {};
      const { reservation_id, order_id, amount_paise, currency } = row;
      if (reservation_id !== reservationId || typeof order_id !== 'string' || !uuid.test(order_id) ||
          typeof amount_paise !== 'number' || !Number.isSafeInteger(amount_paise) || amount_paise < 100 || currency !== 'INR') {
        throw new PaymentFault(503, 'payment_pending');
      }
      return json({ reservationId, orderId: order_id, amountPaise: amount_paise, currency, test: true });
    } catch (error) {
      return failure(error);
    }
  };
}
