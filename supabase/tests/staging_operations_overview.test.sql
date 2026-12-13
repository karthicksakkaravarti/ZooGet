begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
set local timezone = 'UTC';

select plan(13);

select ok(has_function_privilege('authenticated', 'public.hub_operations_overview_v1(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hub_operations_overview_v1(text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.hub_operations_overview_v1(text)', 'EXECUTE'),
  'Only authenticated clients can call the overview');

insert into auth.users (id)
select ('18000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid from generate_series(1, 6) n;

insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('operations-overview-other-hub', 'ramanathapuram', 'Other', 'மற்றவை');

insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values
  ('ramanathapuram-city-center', '18000000-0000-4000-8000-000000000001', 'admin', true),
  ('ramanathapuram-city-center', '18000000-0000-4000-8000-000000000002', 'admin', false),
  ('ramanathapuram-city-center', '18000000-0000-4000-8000-000000000003', 'dispatcher', true),
  ('operations-overview-other-hub', '18000000-0000-4000-8000-000000000004', 'admin', true);

set local role anon;
select throws_ok($$select public.hub_operations_overview_v1('ramanathapuram-city-center')$$,
  '42501', 'permission denied for function hub_operations_overview_v1', 'Anonymous caller is denied');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '18000000-0000-4000-8000-000000000005';
select throws_ok($$select public.hub_operations_overview_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Customer cannot read hub queues');
set local request.jwt.claim.sub = '18000000-0000-4000-8000-000000000002';
select throws_ok($$select public.hub_operations_overview_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Inactive admin cannot read hub queues');
set local request.jwt.claim.sub = '18000000-0000-4000-8000-000000000003';
select throws_ok($$select public.hub_operations_overview_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Dispatcher cannot read the admin overview');
set local request.jwt.claim.sub = '18000000-0000-4000-8000-000000000004';
select throws_ok($$select public.hub_operations_overview_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Admin of a different hub cannot read pilot hub queues');
select throws_ok($$select public.hub_operations_overview_v1('operations-overview-other-hub')$$,
  'P0001', 'forbidden', 'Another hub remains outside current pilot operations');
set local request.jwt.claim.sub = '18000000-0000-4000-8000-000000000001';
select throws_ok($$select public.hub_operations_overview_v1(null)$$,
  'P0001', 'forbidden', 'An omitted hub is denied');
select is(public.hub_operations_overview_v1('ramanathapuram-city-center') - 'observed_at', $json$
  {"ordering_open":false,"queues":[
    {"key":"confirmed","count":0,"oldest_at":null},
    {"key":"picking","count":0,"oldest_at":null},
    {"key":"packed","count":0,"oldest_at":null},
    {"key":"out_for_delivery","count":0,"oldest_at":null},
    {"key":"stock_discrepancies","count":0,"oldest_at":null},
    {"key":"payment_review","count":0,"oldest_at":null},
    {"key":"order_support","count":0,"oldest_at":null}
  ]}
  $json$::jsonb, 'New hub overview shows every queue as empty in the fixed order and checkout closed');
select is((public.hub_operations_overview_v1('ramanathapuram-city-center')->>'observed_at')::timestamptz,
  statement_timestamp(), 'Overview observation time matches the read statement');
reset role;

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);

create temporary table overview_fixtures as
with fixtures (n, hub, order_status, capture_disposition, refund_status, test_payment, matching_amount, observed_hour) as (
  values
    (1, 'ramanathapuram-city-center', 'confirmed', null, null, true, true, 1),
    (2, 'ramanathapuram-city-center', 'confirmed', null, null, true, true, 2),
    (3, 'ramanathapuram-city-center', 'picking', null, null, true, true, 3),
    (4, 'ramanathapuram-city-center', 'packed', null, null, true, true, 4),
    (5, 'ramanathapuram-city-center', 'out_for_delivery', null, null, true, true, 5),
    (6, 'ramanathapuram-city-center', 'delivered', null, null, true, true, -6),
    (7, 'ramanathapuram-city-center', 'cancelled', null, null, true, true, -7),
    (8, 'operations-overview-other-hub', 'confirmed', null, null, true, true, -8),
    (9, 'ramanathapuram-city-center', null, 'refund_required', null, true, true, 9),
    (10, 'ramanathapuram-city-center', null, 'refund_required', 'pending', true, true, 10),
    (11, 'ramanathapuram-city-center', null, 'refund_required', 'failed', true, true, 8),
    (12, 'ramanathapuram-city-center', null, 'refund_required', 'processed', true, true, -12),
    (13, 'operations-overview-other-hub', null, 'refund_required', null, true, true, -13),
    (14, 'ramanathapuram-city-center', null, 'refund_required', null, false, true, -14),
    (15, 'ramanathapuram-city-center', null, 'refund_required', null, true, false, -15),
    (16, 'ramanathapuram-city-center', null, 'confirmed', null, true, true, -16)
)
select f.*, timestamptz '2026-01-01 00:00Z' + f.observed_hour * interval '1 hour' as recorded_at,
  ('28000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid as reservation_id,
  ('38000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid as order_id,
  ('48000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid as capture_id
from fixtures f;

insert into zooget_private.checkout_reservations
  (id, user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at)
select f.reservation_id, '18000000-0000-4000-8000-000000000005', f.hub, gen_random_uuid(),
  9.5, 78.5, 5000, '[]', f.recorded_at - interval '1 hour', f.recorded_at - interval '30 minutes'
from overview_fixtures f;

insert into zooget_private.checkout_payments
  (reservation_id, receipt, amount_paise, provider_order_id, razorpay_test)
select f.reservation_id, 'ZG-OperationsOverview-' || f.n, 5000, 'order_Overview' || f.n, f.test_payment
from overview_fixtures f;

insert into zooget_private.checkout_orders
  (id, reservation_id, hub_slug, subtotal_paise, items, created_at, status, fulfillment_updated_at, rider_id)
select f.order_id, f.reservation_id, f.hub, 5000, '[]', f.recorded_at, f.order_status,
  f.recorded_at + interval '1 hour',
  case when f.order_status in ('out_for_delivery', 'delivered') then '18000000-0000-4000-8000-000000000006'::uuid end
from overview_fixtures f where f.order_status is not null;

insert into zooget_private.checkout_captures
  (case_id, provider_payment_id, reservation_id, amount_paise, currency, disposition, received_at)
select f.capture_id, 'pay_Overview' || f.n, f.reservation_id, case when f.matching_amount then 5000 else 2000 end,
  'INR', f.capture_disposition, f.recorded_at
from overview_fixtures f where f.capture_disposition is not null;

insert into zooget_private.checkout_capture_refunds (case_id, status, provider_refund_id, created_at)
select f.capture_id, f.refund_status,
  case when f.refund_status <> 'pending' then 'rfnd_Overview' || f.n end, f.recorded_at + interval '1 hour'
from overview_fixtures f where f.refund_status is not null;

insert into zooget_private.stock_discrepancies
  (order_id, product_id, name_en, name_ta, missing_units, reported_by, request_id, reported_at, resolved_at,
    resolved_by, stock_before_units, stock_after_units)
select f.order_id, gen_random_uuid(), 'Rice', 'அரிசி', 1, '18000000-0000-4000-8000-000000000003',
  gen_random_uuid(), d.reported_at, case when d.resolved then d.reported_at + interval '1 hour' end,
  case when d.resolved then '18000000-0000-4000-8000-000000000001'::uuid end,
  case when d.resolved then 5 end, case when d.resolved then 4 end
from overview_fixtures f join (values
  (3, timestamptz '2026-01-01 11:00Z', false), (3, '2026-01-01 12:00Z', false),
  (4, '2026-01-01 07:00Z', true), (8, '2026-01-01 06:00Z', false)
) d(n, reported_at, resolved) using (n);

insert into zooget_private.order_support_tickets (order_id, request_id, category, created_at, resolved_at, resolved_by)
select f.order_id, gen_random_uuid(), 'delivery', t.created_at,
  case when t.resolved then t.created_at + interval '1 hour' end,
  case when t.resolved then '18000000-0000-4000-8000-000000000001'::uuid end
from overview_fixtures f join (values
  (6, timestamptz '2026-01-01 13:00Z', false), (7, '2026-01-01 14:00Z', false),
  (6, '2026-01-01 07:00Z', true), (8, '2026-01-01 06:00Z', false)
) t(n, created_at, resolved) using (n);

set local role authenticated;
select is(public.hub_operations_overview_v1('ramanathapuram-city-center') - 'observed_at', $json$
  {"ordering_open":true,"queues":[
    {"key":"confirmed","count":2,"oldest_at":"2026-01-01T01:00:00+00:00"},
    {"key":"picking","count":1,"oldest_at":"2026-01-01T03:00:00+00:00"},
    {"key":"packed","count":1,"oldest_at":"2026-01-01T04:00:00+00:00"},
    {"key":"out_for_delivery","count":1,"oldest_at":"2026-01-01T05:00:00+00:00"},
    {"key":"stock_discrepancies","count":2,"oldest_at":"2026-01-01T11:00:00+00:00"},
    {"key":"payment_review","count":3,"oldest_at":"2026-01-01T08:00:00+00:00"},
    {"key":"order_support","count":2,"oldest_at":"2026-01-01T13:00:00+00:00"}
  ]}
  $json$::jsonb, 'Overview returns only requested fields with exact counts, queue ages and hub scope');
reset role;

update zooget_private.service_zones set enabled = false where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
select is(public.hub_operations_overview_v1('ramanathapuram-city-center')->'ordering_open', 'false'::jsonb,
  'No enabled delivery area closes ordering in the overview even when checkout is enabled');
reset role;

update zooget_private.service_zones set enabled = true where hub_slug = 'ramanathapuram-city-center';
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
set local role authenticated;
select ok((select snapshot->'ordering_open' = 'false'::jsonb and snapshot->'queues'->0->'count' = '2'::jsonb
  from public.hub_operations_overview_v1('ramanathapuram-city-center') snapshot),
  'Pausing checkout closes ordering and preserves active order visibility');
reset role;

select * from finish();
rollback;
