#!/usr/bin/env node
import assert from 'node:assert/strict';
import { createHmac, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { setTimeout as delay } from 'node:timers/promises';
import { parseArgs } from 'node:util';
import { checkoutPaymentHandler, paymentConfig, razorpayWebhookHandler } from '../../supabase/functions/_shared/checkout-payment.ts';
import { zooGetStagingOrigin } from '../../supabase/functions/_shared/payment-http.ts';
import { amountPaise, connectFixture, coordinates, dal, hub, lastUnit, rice } from './checkout-http-postgres.mjs';

const checkout = '/functions/v1/checkout-payment';
const webhook = '/functions/v1/razorpay-webhook';
const rpcPath = '/rest/v1/rpc/';
const catalogName = 'storefront_catalog_v5';
const serviceabilityName = 'check_serviceability_v1';
const readRoutes = new Set([catalogName, serviceabilityName]);
const buyerRoutes = new Set(['reserve_checkout_v2', 'release_checkout_v1', 'customer_orders_v3']);
const edgeRoutes = new Set([
  'staging_razorpay_checkout_attempt_v1', 'bind_checkout_payment_v1',
  'enqueue_staging_razorpay_capture_v1', 'record_staging_razorpay_capture_v1'
]);
const items = [{ product_id: rice, quantity: 1 }, { product_id: dal, quantity: 2 }];
const paths = ['release', 'status', 'confirm', 'webhook', 'webhook', 'late-webhook'];
const fixtureAddress = 'Synthetic checkout address';
const fixtureLandmark = 'Synthetic landmark';

function cli() {
  const { values } = parseArgs({
    options: {
      'pg-bin': { type: 'string' }, 'socket-dir': { type: 'string' }, port: { type: 'string' },
      'sustained-rps': { type: 'string', default: '2' }, 'sustained-seconds': { type: 'string', default: '8' },
      'burst-rps': { type: 'string', default: '8' }, 'burst-seconds': { type: 'string', default: '2' },
      help: { type: 'boolean' }
    }
  });
  if (values.help) {
    console.log('Node 24: rehearse-checkout-http.mjs --pg-bin /private/bin --socket-dir /private/socket --port 54993\n' +
      'Optional: --sustained-rps 2 --sustained-seconds 8 --burst-rps 8 --burst-seconds 2');
    return;
  }
  function integer(key, min, max) {
    const result = Number(values[key]);
    assert.ok(/^\d+$/.test(values[key] ?? '') && Number.isInteger(result) && result >= min && result <= max,
      `--${key} must be an integer from ${min} through ${max}`);
    return result;
  }
  const phases = [
    { name: 'sustained', rate: integer('sustained-rps', 1, 20), seconds: integer('sustained-seconds', 2, 60) },
    { name: 'burst', rate: integer('burst-rps', 2, 40), seconds: integer('burst-seconds', 1, 10) }
  ];
  const total = phases.reduce((sum, { rate, seconds }) => sum + rate * seconds, 0);
  assert.ok(phases[1].rate > phases[0].rate && total <= 200, 'Use a faster burst and at most 200 total arrivals');
  assert.ok(phases.every(({ rate, seconds }) => rate * seconds >= paths.length),
    'Each phase must have at least six arrivals to cover every flow');
  return {
    phases, binaries: values['pg-bin'] ?? '', socketDir: values['socket-dir'] ?? '', port: integer('port', 1024, 65535)
  };
}

function mockProvider(config) {
  const orders = new Map();
  const payments = new Map();
  const credentials = `Basic ${btoa(`${config.razorpay.keyId}:${config.razorpay.keySecret}`)}`;
  return {
    request(url, init, headers) {
      assert.equal(headers.get('authorization'), credentials, 'Only synthetic provider credentials may be used');
      if (url.pathname === '/v1/orders') {
        if (init.method === 'POST') {
          const input = JSON.parse(init.body);
          assert.match(input.receipt, /^ZG-[0-9a-f]{32}$/);
          assert.equal(input.amount, amountPaise);
          assert.equal(input.currency, 'INR');
          assert.equal(input.partial_payment, false);
          assert.ok(!orders.has(input.receipt), 'Duplicate synthetic provider order creation');
          const order = { ...input, id: `order_HTTP${orders.size + 1}` };
          orders.set(order.receipt, order);
          return Response.json(order);
        }
        assert.equal(init.method, 'GET');
        const order = orders.get(url.searchParams.get('receipt'));
        return Response.json({ items: order ? [order] : [] });
      }
      assert.equal(init.method, 'GET');
      const list = /^\/v1\/orders\/(order_HTTP\d+)\/payments$/.exec(url.pathname);
      if (list) return Response.json({ items: payments.has(list[1]) ? [payments.get(list[1])] : [] });
      const lookup = /^\/v1\/payments\/(pay_HTTP\d+)$/.exec(url.pathname);
      const payment = lookup && payments.get(lookup[1].replace('pay_', 'order_'));
      assert.ok(payment, 'Unexpected synthetic provider request');
      return Response.json(payment);
    },
    capture(gateway) {
      assert.equal(gateway.keyId, config.razorpay.keyId);
      assert.ok([...orders.values()].some(order => order.id === gateway.orderId) && !payments.has(gateway.orderId),
        'Expected one synthetic capture for a known bound order');
      const payment = {
        id: gateway.orderId.replace('order_', 'pay_'), order_id: gateway.orderId, amount: amountPaise,
        currency: 'INR', status: 'captured', captured: true
      };
      payments.set(gateway.orderId, payment);
      return payment;
    },
    counts() { return { orders: orders.size, captures: payments.size }; }
  };
}

function localCheckout(database, buyers, observe) {
  const settings = {
    SUPABASE_URL: zooGetStagingOrigin, SUPABASE_ANON_KEY: randomUUID(), SUPABASE_SERVICE_ROLE_KEY: randomUUID(),
    ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '1', ZOOGET_ENABLE_RAZORPAY_WEBHOOK_QUEUE: '1',
    RAZORPAY_TEST_KEY_ID: 'rzp_test_localfixture',
    RAZORPAY_TEST_KEY_SECRET: randomUUID(), RAZORPAY_TEST_WEBHOOK_SECRET: randomUUID()
  };
  const config = paymentConfig(key => settings[key]);
  assert.ok(config, 'The checkout handlers must accept the synthetic Test Mode configuration');
  const provider = mockProvider(config);
  const identities = new Map(buyers.map(buyer => [`Bearer ${buyer.token}`, buyer.id]));
  async function mockDependency(input, init) {
    const url = new URL(input);
    const headers = new Headers(init.headers);
    if (url.origin === 'https://api.razorpay.com') return provider.request(url, init, headers);
    assert.equal(url.origin, zooGetStagingOrigin, 'Outbound HTTP is disabled');
    if (url.pathname === '/auth/v1/user') {
      assert.equal(headers.get('apikey'), config.anonKey);
      const id = identities.get(headers.get('authorization'));
      return id ? Response.json({ id }) : Response.json({}, { status: 401 });
    }
    const name = url.pathname.slice(rpcPath.length);
    assert.ok(url.pathname.startsWith(rpcPath) && edgeRoutes.has(name) && init.method === 'POST');
    assert.equal(headers.get('authorization'), `Bearer ${config.serviceRoleKey}`);
    assert.equal(headers.get('apikey'), config.serviceRoleKey);
    return Response.json(await database.rpc(name, 'service_role', JSON.parse(init.body)));
  }
  async function fetchStub(input, init) {
    try {
      return await mockDependency(input, init);
    } catch (error) {
      console.error(`Local checkout dependency: ${error.message}`);
      throw error;
    }
  }
  const paymentHandler = checkoutPaymentHandler(config, fetchStub, () => {});
  const webhookHandler = razorpayWebhookHandler(config, fetchStub, () => {});
  let origin;
  const server = createServer(async (request, response) => {
    async function route() {
      if (request.headers.host !== new URL(origin).host || request.headers.apikey !== config.anonKey) {
        return Response.json({ code: 'unauthorized' }, { status: 401 });
      }
      if (request.method !== 'POST') return Response.json({ code: 'method_not_allowed' }, { status: 405 });
      let size = 0;
      const chunks = [];
      for await (const chunk of request) {
        size += chunk.length;
        if (size > 8192) return Response.json({ code: 'request_too_large' }, { status: 413 });
        chunks.push(chunk);
      }
      const body = Buffer.concat(chunks);
      if (request.url === checkout || request.url === webhook) {
        const forwarded = new Request(`${origin}${request.url}`, { method: 'POST', headers: request.headers, body });
        return (request.url === checkout ? paymentHandler : webhookHandler)(forwarded);
      }
      const name = request.url.slice(rpcPath.length);
      if (!request.url.startsWith(rpcPath) || (!readRoutes.has(name) && !buyerRoutes.has(name))) {
        return Response.json({ code: 'unknown_route' }, { status: 404 });
      }
      const params = JSON.parse(body.toString('utf8'));
      if (readRoutes.has(name)) return Response.json(await database.rpc(name, 'anon', params));
      const id = identities.get(request.headers.authorization);
      return id ? Response.json(await database.rpc(name, 'authenticated', params, id)) :
        Response.json({ code: 'unauthorized' }, { status: 401 });
    }
    try {
      const result = await route();
      response.writeHead(result.status, Object.fromEntries(result.headers));
      response.end(Buffer.from(await result.arrayBuffer()));
    } catch (error) {
      console.error(`Local checkout adapter: ${error.message}`);
      response.writeHead(500, { 'Content-Type': 'application/json' });
      response.end('{"code":"fixture_error"}');
    }
  });
  return {
    async listen() {
      server.listen(0, '127.0.0.1');
      await once(server, 'listening');
      origin = `http://127.0.0.1:${server.address().port}`;
    },
    async close() {
      if (server.listening) await new Promise((resolve, reject) => server.close(error => error ? reject(error) : resolve()));
    },
    async post(step, route, params, token, headers = {}) {
      assert.ok(route.startsWith('/') && !route.startsWith('//'));
      const start = performance.now();
      try {
        const response = await fetch(`${origin}${route}`, {
          method: 'POST', redirect: 'error', signal: AbortSignal.timeout(10_000),
          headers: {
            'Content-Type': 'application/json', apikey: config.anonKey,
            ...(token && { Authorization: `Bearer ${token}` }), ...headers
          },
          body: typeof params === 'string' ? params : JSON.stringify(params)
        });
        const data = await response.json();
        assert.ok(response.ok, `${step} received HTTP ${response.status} (${data.code ?? 'unknown_error'})`);
        return data;
      } finally {
        observe(step, performance.now() - start);
      }
    },
    provider, config
  };
}

function sign(secret, body) {
  return createHmac('sha256', secret).update(body).digest('hex');
}

function buyerWorkflow(local, database, observe) {
  let queueWork = Promise.resolve();
  return async buyer => {
    const rpc = (name, params, step = name) => local.post(step, `${rpcPath}${name}`, params, buyer.token);
    const catalog = await rpc(catalogName, { p_hub_slug: hub });
    assert.ok(catalog.some(row => row.id === rice && row.price_paise === 2500) &&
      catalog.some(row => row.id === dal && row.price_paise === 1700), 'Fixture products must remain listed');
    assert.deepEqual(await rpc(serviceabilityName, coordinates), [{ serviceable: true }]);
    const params = { ...coordinates, p_items: items, p_request_id: buyer.request,
      p_address_line: fixtureAddress, p_landmark: fixtureLandmark };
    const hold = await rpc('reserve_checkout_v2', params);
    assert.equal(hold.length, 1);
    const { reservation_id: reservationId, subtotal_paise: total, delivery_address: deliveryAddress } = hold[0];
    assert.equal(total, amountPaise);
    assert.deepEqual(hold, await rpc('reserve_checkout_v2', params, 'reserve_replay'));
    const reservation = { reservationId };
    const release = async step => assert.equal(await rpc('release_checkout_v1', { p_reservation_id: reservationId }, step), true);
    const pay = (action, fields = {}, step = `payment_${action}`) =>
      local.post(step, checkout, { action, ...reservation, ...fields }, buyer.token);
    if (buyer.path === 'release') {
      await release();
      await release('release_replay');
      assert.deepEqual(await rpc('customer_orders_v3', {}), []);
      return { reservationId };
    }
    const attempt = await pay('start');
    assert.equal(attempt.reservationId, reservationId);
    assert.equal(attempt.amountPaise, amountPaise);
    assert.equal(attempt.status, 'pending');
    assert.deepEqual(await pay('start', {}, 'payment_start_replay'), attempt);
    if (buyer.path === 'late-webhook') await release();

    const started = performance.now();
    const payment = local.provider.capture(attempt.gateway);
    let settled;
    if (buyer.path === 'confirm') {
      settled = await pay('confirm', {
        providerOrderId: payment.order_id, providerPaymentId: payment.id,
        providerSignature: sign(local.config.razorpay.keySecret, `${payment.order_id}|${payment.id}`)
      });
    } else if (buyer.path === 'status') {
      // Recover a captured payment whose webhook was never delivered.
      settled = await pay('status');
    } else {
      const body = JSON.stringify({
        event: 'payment.captured', created_at: Math.floor(Date.now() / 1000),
        payload: { payment: { entity: payment } }
      });
      const header = { 'x-razorpay-signature': sign(local.config.razorpay.webhookSecret, body) };
      assert.deepEqual(await local.post('webhook_ack', webhook, body, null, header), { received: true });
      assert.deepEqual(await local.post('webhook_replay', webhook, body, null, header), { received: true });
      queueWork = queueWork.then(async () => {
        const counts = await database.processQueue();
        assert.equal(counts.retry_scheduled + counts.needs_review + counts.discarded, 0, 'Unexpected queue recovery work');
      });
      await queueWork;
      settled = await pay('status', {}, 'payment_status_after_webhook');
    }
    observe('capture_to_settled_status', performance.now() - started);
    assert.equal(settled.status, buyer.path === 'late-webhook' ? 'refund_required' : 'confirmed');
    assert.equal(settled.amountPaise, amountPaise);
    assert.deepEqual(await pay('status', {}, 'payment_status_replay'), settled);
    const orders = await rpc('customer_orders_v3', {});
    if (settled.status === 'confirmed') {
      assert.equal(orders.length, 1);
      assert.equal(orders[0].order_id, settled.orderId);
      assert.deepEqual(orders[0].delivery_address, deliveryAddress);
    } else {
      assert.equal(settled.orderId, null);
      assert.deepEqual(orders, []);
    }
    return { reservationId, orderId: settled.orderId, providerOrder: payment.order_id, providerPayment: payment.id };
  };
}

const round = value => Math.round(100 * value) / 100;

function summaries(samples) {
  return Object.fromEntries(Object.entries(samples).sort(([a], [b]) => a.localeCompare(b)).map(([step, values]) => {
    const sorted = values.toSorted((a, b) => a - b);
    const percentile = n => round(sorted[Math.ceil(n * sorted.length) - 1]);
    return [step, { count: sorted.length, p50Ms: percentile(.5), p95Ms: percentile(.95), maxMs: percentile(1) }];
  }));
}

async function runPhase(phase, buyers, workflow, observe, stopSignal) {
  const start = performance.now();
  const offsets = [];
  const fault = new AbortController();
  const admission = AbortSignal.any([stopSignal, fault.signal]);
  let active = 0;
  let maxActive = 0;
  const results = await Promise.allSettled(buyers.map(async (buyer, index) => {
    const scheduled = start + index * 1000 / phase.rate;
    try {
      await delay(Math.max(0, scheduled - performance.now()), undefined, { signal: admission });
      assert.ok(active < 32, 'In-flight cap exceeded at planned arrival');
      const arrival = performance.now();
      offsets.push(arrival - start);
      observe('arrival_schedule_delay', Math.max(0, arrival - scheduled));
      active++;
      maxActive = Math.max(maxActive, active);
      try {
        return await workflow(buyer);
      } finally {
        active--;
        observe('whole_workflow', performance.now() - arrival);
      }
    } catch (error) {
      if (!admission.aborted) fault.abort(error);
      throw error;
    }
  }));
  admission.throwIfAborted();
  assert.equal(offsets.length, phase.rate * phase.seconds);
  const arrivalSpan = Math.max(...offsets) - Math.min(...offsets);
  return {
    completed: results.map(result => result.value),
    arrivals: {
      targetRps: phase.rate, durationSeconds: phase.seconds, scheduled: buyers.length, completed: results.length,
      observedRps: round((offsets.length - 1) * 1000 / arrivalSpan), arrivalSpanMs: round(arrivalSpan), maxActive
    }
  };
}

function reconcile(ledger, stock, buyers, completed, providerCounts) {
  const released = buyers.filter(buyer => buyer.path === 'release').length;
  const refunds = buyers.filter(buyer => buyer.path === 'late-webhook').length;
  const paid = buyers.length - released;
  const orders = paid - refunds;
  assert.deepEqual(ledger.counts, {
    reservations: buyers.length, addresses: buyers.length, reservationItems: 2 * buyers.length,
    openReservations: 0, payments: paid, captures: paid, orders, refundReviews: refunds
  });
  assert.deepEqual(providerCounts, { orders: paid, captures: paid });
  assert.deepEqual(ledger.stock, { [rice]: stock[rice] - orders, [dal]: stock[dal] - 2 * orders, [lastUnit]: stock[lastUnit] });
  const inbox = {};
  let capturedPaise = 0;
  let orderPaise = 0;
  for (const [index, buyer] of buyers.entries()) {
    const result = completed[index];
    const record = ledger.reservations[buyer.request];
    const paid = buyer.path !== 'release';
    const outcome = !paid ? null : buyer.path === 'late-webhook' ? 'refund_required' : 'confirmed';
    const accepted = outcome === 'confirmed';
    assert.deepEqual(record, {
      reservationId: result.reservationId, customer: buyer.id, amountPaise,
      address: fixtureAddress, landmark: fixtureLandmark,
      coordinates: [coordinates.p_latitude, coordinates.p_longitude], closed: true,
      items: { [rice]: 1, [dal]: 2 }, itemSnapshots: { [rice]: [1, 2500], [dal]: [2, 1700] },
      providerOrder: result.providerOrder ?? null, paymentAmount: paid ? amountPaise : null,
      paymentCurrency: paid ? 'INR' : null, testPayment: paid ? true : null,
      providerPayment: result.providerPayment ?? null, captureAmount: paid ? amountPaise : null,
      captureCurrency: paid ? 'INR' : null, captureDisposition: outcome,
      orderId: result.orderId ?? null, orderAmount: accepted ? amountPaise : null, orderItemsMatch: accepted ? true : null
    });
    capturedPaise += record.captureAmount ?? 0;
    orderPaise += record.orderAmount ?? 0;
    if (buyer.path.endsWith('webhook')) inbox[result.providerPayment] = accepted ? 'acknowledged' : 'refund_required';
  }
  assert.equal(capturedPaise, orderPaise + refunds * amountPaise);
  assert.deepEqual(ledger.queue, { active: 0, archived: Object.keys(inbox).length, inbox });
  return { ...ledger.counts, archivedWebhooks: ledger.queue.archived, capturedPaise, orderPaise, refundReviewPaise: refunds * amountPaise };
}

async function main(options, stopSignal) {
  for (const phase of options.phases) {
    phase.buyers = Array.from({ length: phase.rate * phase.seconds }, (_, index) => ({
      id: randomUUID(), token: randomUUID(), request: randomUUID(), path: paths[index % paths.length]
    }));
  }
  const buyers = options.phases.flatMap(phase => phase.buyers);
  let httpSamples = {};
  let sqlSamples = {};
  const observe = (samples, step, ms) => (samples[step] ??= []).push(ms);
  const database = await connectFixture({
    ...options, buyers, observe: (step, ms) => observe(sqlSamples, step, ms)
  });
  const local = localCheckout(database, buyers, (step, ms) => observe(httpSamples, step, ms));
  try {
    stopSignal.throwIfAborted();
    await local.listen();
    const completed = [], cohorts = {};
    for (const phase of options.phases) {
      httpSamples = {};
      sqlSamples = {};
      const { arrivals, completed: orders } = await runPhase(phase, phase.buyers,
        buyerWorkflow(local, database, (step, ms) => observe(httpSamples, step, ms)),
        (step, ms) => observe(httpSamples, step, ms), stopSignal);
      completed.push(...orders);
      const outcomes = {
        accepted: orders.filter(order => !!order.orderId).length,
        refundReview: orders.filter(order => order.providerPayment && !order.orderId).length,
        released: orders.filter(order => !order.providerPayment).length
      };
      cohorts[phase.name] = { arrivals, outcomes, httpAndWorkflow: summaries(httpSamples), database: summaries(sqlSamples) };
    }
    const ledger = reconcile(await database.ledger(), database.stock, buyers, completed, local.provider.counts());
    return { environment: 'loopback, staging handlers, private PostgreSQL 17, synthetic identity and provider', cohorts, ledger };
  } finally {
    try { await local.close(); } finally { await database.close(); }
  }
}

const stop = new AbortController();
function onInterrupt(signal) {
  stop.abort(new Error(`Local checkout rehearsal interrupted by ${signal}`));
}
process.once('SIGINT', onInterrupt);
process.once('SIGTERM', onInterrupt);
try {
  const options = cli();
  if (options) console.log(JSON.stringify(await main(options, stop.signal), null, 2));
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
} finally {
  process.off('SIGINT', onInterrupt);
  process.off('SIGTERM', onInterrupt);
}
