begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok(has_function_privilege('service_role', 'public.pilot_receive_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.pilot_receive_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.pilot_receive_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE'),
  'Only the service role can record verified production webhook evidence');
select ok((select count(*) = 2 and bool_and(c.relrowsecurity) from pg_class c
  where c.relnamespace = 'zooget_private'::regnamespace
    and c.relname in ('pilot_razorpay_capture_receipts', 'pilot_razorpay_capture_receipt_conflicts'))
  and not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name)
    cross join unnest(array['pilot_razorpay_capture_receipts', 'pilot_razorpay_capture_receipt_conflicts']) t(table_name)
    where has_table_privilege(r.role_name, 'zooget_private.' || t.table_name,
      'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
  ), 'Receipt evidence is inaccessible directly to every API role');

set local role service_role;
select throws_ok($$select public.pilot_receive_razorpay_capture_v1('order_WebhookUndesignated', 'pay_WebhookUndesignated', 3200, 'INR')$$,
  'P0001', 'checkout_closed', 'Production evidence cannot enter an undesignated database');
reset role;
select is_empty('select 1 from zooget_private.pilot_razorpay_capture_receipts',
  'Rejected designation check leaves no production receipt');

create function pg_temp.webhook_buyer(p_number integer)
returns uuid language sql immutable as $$
  select ('1c100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;
create temporary table pilot_webhook_fixtures (
  booking integer primary key, reservation_id uuid not null, quote_id uuid not null
);
grant select, insert on pilot_webhook_fixtures to authenticated;
grant select on pilot_webhook_fixtures to service_role;
create function pg_temp.accept_webhook_quote(p_number integer)
returns void language plpgsql as $$
declare
  v_reservation_id uuid;
  v_quote_id uuid;
begin
  select r.reservation_id into strict v_reservation_id
  from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"2c100000-0000-4000-8000-000000000001","quantity":1}]',
    gen_random_uuid(), 'Webhook fixture address', 'Webhook fixture landmark') r;
  v_quote_id := (public.customer_checkout_quote_v1(v_reservation_id)->>'quote_id')::uuid;
  perform public.accept_checkout_quote_v1(v_reservation_id, v_quote_id);
  insert into pg_temp.pilot_webhook_fixtures values (p_number, v_reservation_id, v_quote_id);
end;
$$;
create function pg_temp.bind_webhook_quote(p_number integer, p_order_id text)
returns text language plpgsql as $$
declare
  v_fixture pg_temp.pilot_webhook_fixtures%rowtype;
  v_provider_order text;
begin
  select * into strict v_fixture from pg_temp.pilot_webhook_fixtures where booking = p_number;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.webhook_buyer(p_number),
    v_fixture.reservation_id, v_fixture.quote_id, true);
  select p.provider_order_id into strict v_provider_order
  from public.pilot_bind_checkout_payment_v1(pg_temp.webhook_buyer(p_number),
    v_fixture.reservation_id, v_fixture.quote_id, p_order_id) p;
  return v_provider_order;
end;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.webhook_buyer(n), '917' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from generate_series(1, 4) n;
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('2c100000-0000-4000-8000-000000000011', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 minutes',
  statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = '2c100000-0000-4000-8000-000000000011';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.webhook_buyer(n), statement_timestamp() - interval '1 day', statement_timestamp() + interval '1 day'
from generate_series(1, 4) n;
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('2c100000-0000-4000-8000-000000000001', 'webhook-pilot-fixture', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '2c100000-0000-4000-8000-000000000001', 2500, 20, true);
insert into zooget_private.inventory_lots
  (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('2c100000-0000-4000-8000-000000000015', 'ramanathapuram-city-center',
  '2c100000-0000-4000-8000-000000000001', 'Webhook-Lot-A', 'QA lot fixture', 20, pg_temp.webhook_buyer(1));
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('3c100000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 650, 40, 30, 'Pilot webhook approval fixture');
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('3c100000-0000-4000-8000-000000000001', '2c100000-0000-4000-8000-000000000001', 2500, 100, 20);
update zooget_private.pilot_pricing_policies set active = true where revision = '3c100000-0000-4000-8000-000000000001';

set local role authenticated;
set local request.jwt.claim.sub = '1c100000-0000-4000-8000-000000000001';
select lives_ok('select pg_temp.accept_webhook_quote(1)', 'Owner accepts a quote before the provider order is bound');
set local request.jwt.claim.sub = '1c100000-0000-4000-8000-000000000002';
select lives_ok('select pg_temp.accept_webhook_quote(2)', 'A second owner accepts a quote for the late payment fixture');
set local request.jwt.claim.sub = '1c100000-0000-4000-8000-000000000003';
select lives_ok('select pg_temp.accept_webhook_quote(3)', 'A third owner accepts a quote for the retry fixture');
set local request.jwt.claim.sub = '1c100000-0000-4000-8000-000000000004';
select lives_ok('select pg_temp.accept_webhook_quote(4)', 'A fourth owner accepts a quote for app-first settlement');
set local role service_role;
select throws_ok($$select public.pilot_receive_razorpay_capture_v1('wrong_order', 'pay_WebhookInvalid', 3200, 'INR')$$,
  'P0001', 'invalid_provider_id', 'Malformed provider identity fails closed');
select throws_ok($$select public.pilot_receive_razorpay_capture_v1('order_WebhookZero', 'pay_WebhookZero', 0, 'INR')$$,
  'P0001', 'payment_mismatch', 'An invalid capture amount fails closed');
select throws_ok($$select public.pilot_receive_razorpay_capture_v1('order_WebhookCurrency', 'pay_WebhookCurrency', 3200, 'X Y')$$,
  'P0001', 'payment_mismatch', 'Malformed currency fails closed');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookEarly', 3200, 'INR'),
  'unmatched', 'An early capture is retained before the provider order is known');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookEarly', 3200, 'INR'),
  'unmatched', 'Exact unmatched replay has no duplicate effect');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookFX', 'pay_WebhookFX', 3200, 'USD'),
  'needs_review', 'Valid non-INR evidence is retained without starting checkout');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookSmall', 'pay_WebhookSmall', 50, 'INR'),
  'needs_review', 'Valid positive subminimum capture evidence is retained without starting checkout');
reset role;
create temporary table webhook_early_receipt as
select * from zooget_private.pilot_razorpay_capture_receipts where provider_payment_id = 'pay_WebhookEarly';
select is((select count(*) from webhook_early_receipt), 1::bigint, 'The early webhook has exactly one durable receipt');
select is_empty('select 1 from zooget_private.checkout_captures',
  'Unmatched and ineligible evidence does not record any checkout capture');

insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, provider_order_id)
values ('2c100000-0000-4000-8000-000000000098', 'ZG-WebUnrelated', 3200, 'order_WebhookUnrelated');
set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookUnrelated', 'pay_WebhookUnrelated', 3200, 'INR'),
  'unmatched', 'A live-looking order without an accepted pilot binding receives evidence only');
select is(pg_temp.bind_webhook_quote(1, 'order_WebhookEarly'), 'order_WebhookEarly',
  'The first exact provider order binds after its webhook was received');
select is(pg_temp.bind_webhook_quote(2, 'order_WebhookLate'), 'order_WebhookLate', 'The late fixture has a valid binding');
select is(pg_temp.bind_webhook_quote(3, 'order_WebhookRetry'), 'order_WebhookRetry', 'The retry fixture has a valid binding');
select is(pg_temp.bind_webhook_quote(4, 'order_WebhookAppFirst'), 'order_WebhookAppFirst', 'The app-first fixture has a valid binding');
reset role;
update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
set local request.jwt.claim.sub = '1c100000-0000-4000-8000-000000000002';
select ok(public.release_checkout_v1((select reservation_id from pilot_webhook_fixtures where booking = 2)),
  'A buyer can release a bound hold once intake pauses');
set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookEarly', 3200, 'INR'),
  'acknowledged', 'Exact unmatched evidence settles after binding even though intake paused');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookEarly', 3200, 'INR'),
  'acknowledged', 'Exact confirmed replay retains the terminal receipt');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookEarly', 3100, 'INR'),
  'needs_review', 'A replay changing the amount retains separate conflict evidence');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookEarly', 3100, 'INR'),
  'needs_review', 'An exact conflict replay keeps its original evidence once');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookLate', 'pay_WebhookEarly', 3200, 'INR'),
  'needs_review', 'A replay changing the provider order cannot settle another binding');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookEarly', 3200, 'USD'),
  'needs_review', 'A replay changing currency retains separate conflict evidence');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookEarly', 3200, 'INR'),
  'acknowledged', 'Conflicting replay leaves the original accepted receipt intact');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookIncorrect', 2500, 'INR'),
  'needs_review', 'A first event at merchandise-only amount is retained without settling');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookEarly', 'pay_WebhookIncorrect', 2500, 'INR'),
  'needs_review', 'A known immutable payment mismatch stays in review on replay');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookLate', 'pay_WebhookLate', 3200, 'INR'),
  'refund_required', 'A bound capture after hold release is retained for refund without an order');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookLate', 'pay_WebhookLate', 3200, 'INR'),
  'refund_required', 'Exact late payment replay cannot create or duplicate an order');
select is((select status from public.pilot_record_checkout_capture_v1('order_WebhookAppFirst', 'pay_WebhookAppFirst', 3200, 'INR')),
  'confirmed', 'App-first settlement records the order before the webhook');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookAppFirst', 'pay_WebhookAppFirst', 3200, 'INR'),
  'acknowledged', 'The webhook records app-first capture evidence without duplicating the transaction');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookAppFirst', 'pay_WebhookExtra', 3200, 'INR'),
  'refund_required', 'A second distinct provider payment on an accepted order is retained for refund');
reset role;

select ok((select r.received_at = e.received_at and r.finalized_at is not null and r.state = 'acknowledged'
    and r.reservation_id = f.reservation_id and r.amount_paise = 3200 and r.currency = 'INR'
  from zooget_private.pilot_razorpay_capture_receipts r
  join webhook_early_receipt e using (provider_payment_id)
  join pilot_webhook_fixtures f on f.booking = 1), 'Replaying an early receipt preserves first-seen immutable evidence');
select is((select count(*) from zooget_private.pilot_razorpay_capture_receipt_conflicts
  where provider_payment_id = 'pay_WebhookEarly'), 3::bigint,
  'Order, amount and currency alternatives are recorded separately and once');
select is_empty($$select 1 from zooget_private.checkout_captures where provider_payment_id in
  ('pay_WebhookFX', 'pay_WebhookSmall', 'pay_WebhookUnrelated', 'pay_WebhookIncorrect')$$,
  'Unsupported, unrelated and mismatched evidence creates no gateway ledger capture');
select is((select count(*) from zooget_private.checkout_orders), 2::bigint, 'Only the two accepted checkouts created orders');
select is((select available_units from zooget_private.hub_catalog
  where product_id = '2c100000-0000-4000-8000-000000000001'), 18,
  'Receipt replay, conflicts, late captures and app-first delivery consume stock only once per order');

create function pg_temp.throw_webhook_capture_error()
returns trigger language plpgsql as $$
begin
  raise exception 'fixture_ambiguous_capture_error';
end;
$$;
create trigger test_throw_webhook_capture_error before insert on zooget_private.checkout_captures
  for each row when (new.provider_payment_id = 'pay_WebhookRetry') execute function pg_temp.throw_webhook_capture_error();
set local role service_role;
select throws_ok($$select public.pilot_receive_razorpay_capture_v1('order_WebhookRetry', 'pay_WebhookRetry', 3200, 'INR')$$,
  'P0001', 'fixture_ambiguous_capture_error', 'An unexpected capture failure propagates for retry');
reset role;
drop trigger test_throw_webhook_capture_error on zooget_private.checkout_captures;
select is_empty($$select 1 from zooget_private.pilot_razorpay_capture_receipts where provider_payment_id = 'pay_WebhookRetry'$$,
  'An unexpected capture failure rolls back its provisional receipt');

create function pg_temp.throw_webhook_receipt_commit_error()
returns trigger language plpgsql as $$
begin
  raise serialization_failure using message = 'fixture_receipt_commit_error';
end;
$$;
create trigger test_throw_webhook_receipt_commit_error before update on zooget_private.pilot_razorpay_capture_receipts
  for each row when (new.provider_payment_id = 'pay_WebhookRetry') execute function pg_temp.throw_webhook_receipt_commit_error();
set local role service_role;
select throws_ok($$select public.pilot_receive_razorpay_capture_v1('order_WebhookRetry', 'pay_WebhookRetry', 3200, 'INR')$$,
  '40001', 'fixture_receipt_commit_error', 'A receipt write failure after capture propagates for retry');
reset role;
drop trigger test_throw_webhook_receipt_commit_error on zooget_private.pilot_razorpay_capture_receipts;
select is_empty($$select 1 from zooget_private.checkout_captures where provider_payment_id = 'pay_WebhookRetry'$$,
  'Receipt and capture roll back atomically after an interrupted write');
select is_empty($$select 1 from zooget_private.checkout_orders where reservation_id =
    (select reservation_id from pilot_webhook_fixtures where booking = 3)$$,
  'An interrupted receipt write leaves no order');
select is((select available_units from zooget_private.hub_catalog
  where product_id = '2c100000-0000-4000-8000-000000000001'), 18,
  'An interrupted receipt write restores any stock adjustment');
set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookRetry', 'pay_WebhookRetry', 3200, 'INR'),
  'acknowledged', 'The exact retry after an uncertain write settles the payment');
select is(public.pilot_receive_razorpay_capture_v1('order_WebhookRetry', 'pay_WebhookRetry', 3200, 'INR'),
  'acknowledged', 'The retry receipt is stable after settlement');
reset role;
select is((select available_units from zooget_private.hub_catalog
  where product_id = '2c100000-0000-4000-8000-000000000001'), 17,
  'The retry consumes stock once after the atomic commit succeeds');

select * from finish();
rollback;
