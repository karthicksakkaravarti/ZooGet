begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
set local timezone = 'America/Los_Angeles';

select no_plan();

select ok(has_function_privilege('authenticated', 'public.hub_payment_reconciliation_v1(text,date,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hub_payment_reconciliation_v1(text,date,integer)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.hub_payment_reconciliation_v1(text,date,integer)', 'EXECUTE'),
  'Only an authenticated user can request the hub report');
select ok(has_function_privilege('service_role', 'public.staging_reconciliation_capture_v1(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.staging_reconciliation_capture_v1(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.staging_reconciliation_capture_v1(uuid,uuid)', 'EXECUTE'),
  'Only the Edge service can request provider evidence');
select ok(not has_table_privilege('authenticated', 'zooget_private.reconciliation_captures', 'SELECT')
  and not has_function_privilege('service_role', 'zooget_private.reconciliation_refunds(uuid,text,bigint)', 'EXECUTE'),
  'Callers cannot use private evidence helpers directly');

insert into auth.users (id)
select ('14000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid from generate_series(1, 5) n;

insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('reconciliation-other-hub', 'ramanathapuram', 'Other report hub', 'Other report hub');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active) values
  ('ramanathapuram-city-center', '14000000-0000-4000-8000-000000000001', 'admin', true),
  ('ramanathapuram-city-center', '14000000-0000-4000-8000-000000000002', 'admin', false),
  ('ramanathapuram-city-center', '14000000-0000-4000-8000-000000000003', 'dispatcher', true),
  ('reconciliation-other-hub', '14000000-0000-4000-8000-000000000004', 'admin', true);

create temporary table reconciliation_fixture as
with fixtures (n, reservation_n, mode, hub, amount, capture_amount, disposition, order_status, received_at) as (
  values
    (1, 1, 'test', 'ramanathapuram-city-center', 5000, 5000, 'confirmed', 'delivered', '2022-03-12 18:30:00+00'::timestamptz),
    (2, 2, 'test', 'ramanathapuram-city-center', 2500, 2500, 'confirmed', 'cancelled', '2022-03-13 01:00:00+00'),
    (3, 3, 'test', 'ramanathapuram-city-center', 800, 800, 'refund_required', null, '2022-03-13 02:00:00+00'),
    (4, 4, 'test', 'ramanathapuram-city-center', 1000, 1000, 'refund_required', null, '2022-03-13 02:00:00+00'),
    (5, 1, 'test', 'ramanathapuram-city-center', 5000, 5000, 'refund_required', null, '2022-03-13 03:00:00+00'),
    (6, 6, 'sandbox', 'ramanathapuram-city-center', 4200, 4200, 'confirmed', 'cancelled', '2022-03-13 04:00:00+00'),
    (7, 7, 'test', 'ramanathapuram-city-center', 1000, 1000, 'confirmed', 'confirmed', '2022-03-12 18:29:59.999999+00'),
    (8, 8, 'test', 'ramanathapuram-city-center', 1000, 1000, 'confirmed', 'confirmed', '2022-03-13 18:30:00+00'),
    (9, 9, 'test', null, 1300, 1300, 'refund_required', null, '2022-03-13 04:00:00+00'),
    (10, 10, 'test', 'reconciliation-other-hub', 1300, 1300, 'refund_required', null, '2022-03-13 04:00:00+00'),
    (11, 11, 'live', 'ramanathapuram-city-center', 1300, 1300, 'confirmed', 'confirmed', '2022-03-13 04:00:00+00'),
    (12, 12, 'partial_synthetic', 'ramanathapuram-city-center', 1300, 1300, 'confirmed', 'confirmed', '2022-03-13 04:00:00+00'),
    (13, 13, 'malformed_test', 'ramanathapuram-city-center', 1300, 1300, 'refund_required', null, '2022-03-13 04:00:00+00'),
    (14, 14, 'test', 'ramanathapuram-city-center', 1000, 1250, 'confirmed', 'confirmed', '2022-03-13 05:00:00+00'),
    (15, 15, 'test', 'ramanathapuram-city-center', 950, 950, 'confirmed', null, '2022-03-13 06:00:00+00'),
    (16, 16, 'test', 'ramanathapuram-city-center', 1100, 1100, 'confirmed', 'cancelled', '2022-03-13 07:00:00+00'),
    (17, 17, 'test', 'ramanathapuram-city-center', 500, 500, 'refund_required', null, '2022-03-13 08:00:00+00'),
    (18, 18, 'test', 'ramanathapuram-city-center', 900, 900, 'refund_required', null, '2022-03-13 18:29:59.999999+00'),
    (50, 50, 'test', 'ramanathapuram-city-center', 1000, 1000, 'confirmed', 'delivered', '2022-03-18 02:00:00+00'),
    (51, 51, 'test', 'ramanathapuram-city-center', 1000, 1000, 'confirmed', 'delivered', '2022-03-18 02:00:00+00'),
    (52, 52, 'test', 'ramanathapuram-city-center', 1000, 1000, 'confirmed', 'delivered', '2022-03-18 02:00:00+00'),
    (53, 53, 'test', 'ramanathapuram-city-center', 400, 400, 'refund_required', null, '2022-03-19 02:00:00+00')
  union all
  select n, n, 'test', 'ramanathapuram-city-center', 100, 100, 'refund_required', null, '2022-03-16 02:00:00+00'
  from generate_series(21, 48) n
)
select fixtures.*,
  ('24000000-0000-4000-8000-' || lpad(reservation_n::text, 12, '0'))::uuid as reservation_id,
  ('34000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid as case_id,
  ('44000000-0000-4000-8000-' || lpad(reservation_n::text, 12, '0'))::uuid as order_id
from fixtures;
grant select on reconciliation_fixture to authenticated, service_role;

insert into zooget_private.checkout_reservations
  (id, user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at)
select f.reservation_id, '14000000-0000-4000-8000-000000000005', f.hub, gen_random_uuid(),
  9.5, 78.5, f.amount, '[]', f.received_at - interval '1 hour', f.received_at - interval '30 minutes'
from reconciliation_fixture f where f.n = f.reservation_n and f.hub is not null;

insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, provider_order_id, razorpay_test)
select f.reservation_id, 'ZG-Reconciliation-' || f.n, f.amount,
  case when f.mode in ('sandbox', 'partial_synthetic') then 'sandbox_order_' || replace(f.reservation_id::text, '-', '')
    when f.mode = 'malformed_test' then 'wrong_OrderReconciliation' || f.n
    else 'order_Reconciliation' || f.n end,
  f.mode in ('test', 'malformed_test')
from reconciliation_fixture f where f.n = f.reservation_n;

insert into zooget_private.checkout_captures
  (case_id, provider_payment_id, reservation_id, amount_paise, currency, disposition, received_at)
select f.case_id, case when f.mode = 'sandbox' then 'sandbox_payment_' || replace(f.reservation_id::text, '-', '')
  else 'pay_Reconciliation' || f.n end,
  f.reservation_id, f.capture_amount, 'INR', f.disposition, f.received_at
from reconciliation_fixture f;

insert into zooget_private.checkout_orders
  (id, reservation_id, hub_slug, subtotal_paise, items, created_at, status, rider_id)
select f.order_id, f.reservation_id, f.hub, f.amount, '[]', f.received_at, f.order_status,
  case when f.order_status = 'delivered' then '14000000-0000-4000-8000-000000000005'::uuid end
from reconciliation_fixture f where f.order_status is not null;

insert into zooget_private.checkout_order_cancellations
  (order_id, cancelled_at, refund_status, refund_amount_paise, provider_payment_id, provider_refund_id, refund_receipt)
select f.order_id, now(), 'processed', f.amount, 'pay_Reconciliation2', 'rfnd_ReconciliationCancellation',
  'ZG-Reconciliation-Cancellation' from reconciliation_fixture f where f.n = 2
union all
select f.order_id, now(), 'not_required', 0, null, null, null from reconciliation_fixture f where f.n = 6;

insert into zooget_private.checkout_order_cancellations
  (order_id, cancelled_at, refund_status, refund_amount_paise, provider_payment_id, provider_refund_id, refund_receipt)
select f.order_id, now(), 'processed', r.amount, 'pay_Reconciliation' || f.n, r.refund_id,
  'ZG-Reconciliation-Duplicate-' || f.n
from reconciliation_fixture f join (values
  (50, 300, 'rfnd_ReconciliationDuplicateIdentical'),
  (51, 400, 'rfnd_ReconciliationDuplicateConflicting'),
  (52, 400, 'rfnd_ReconciliationDuplicateAnotherCapture')
) r (n, amount, refund_id) using (n);

insert into zooget_private.checkout_order_item_refunds
  (order_id, request_id, actor_id, product_id, quantity, reason, status, amount_paise, provider_payment_id, provider_refund_id)
select f.order_id, gen_random_uuid(), '14000000-0000-4000-8000-000000000001', gen_random_uuid(), 1, 'missing',
  r.status, r.amount, 'pay_Reconciliation1', r.refund_id
from reconciliation_fixture f
cross join (values
  ('processed', 600, 'rfnd_ReconciliationItem1'),
  ('processed', 1000, 'rfnd_ReconciliationItem2'),
  ('pending', 300, null),
  ('failed', 200, 'rfnd_ReconciliationItem4')
) r (status, amount, refund_id)
where f.n = 1;

insert into zooget_private.checkout_order_item_refunds
  (order_id, request_id, actor_id, product_id, quantity, reason, status, amount_paise, provider_payment_id, provider_refund_id)
select f.order_id, gen_random_uuid(), '14000000-0000-4000-8000-000000000001', gen_random_uuid(), 1, 'missing',
  r.status, r.amount, 'pay_Reconciliation' || f.n, r.refund_id
from reconciliation_fixture f join (values
  (50, 'processed', 300, 'rfnd_ReconciliationDuplicateIdentical'),
  (51, 'pending', 350, 'rfnd_ReconciliationDuplicateConflicting')
) r (n, status, amount, refund_id) using (n);

insert into zooget_private.checkout_capture_refunds (case_id, status, provider_refund_id)
select f.case_id, r.status, r.refund_id from reconciliation_fixture f
join (values
  (3, 'processed', 'rfnd_ReconciliationLate3'),
  (5, 'processed', 'rfnd_ReconciliationLate5'),
  (17, 'failed', 'rfnd_ReconciliationLate17'),
  (18, 'pending', null),
  (53, 'processed', 'rfnd_ReconciliationDuplicateAnotherCapture')
) r (n, status, refund_id) using (n);

delete from zooget_private.checkout_reservations where id = (select reservation_id from reconciliation_fixture where n = 3);

create function pg_temp.report(p_day date default '2022-03-13', p_offset integer default 0)
returns jsonb language sql as $$
  select public.hub_payment_reconciliation_v1('ramanathapuram-city-center', p_day, p_offset);
$$;

create function pg_temp.entry(p_fixture integer)
returns jsonb language sql as $$
  select e from jsonb_array_elements(pg_temp.report()->'entries') e
  join reconciliation_fixture f on f.case_id = (e->>'case_id')::uuid where f.n = p_fixture;
$$;

create function pg_temp.evidence(p_fixture integer, p_actor integer default 1)
returns jsonb language sql as $$
  select to_jsonb(e) from reconciliation_fixture f cross join lateral public.staging_reconciliation_capture_v1(
    ('14000000-0000-4000-8000-' || lpad(p_actor::text, 12, '0'))::uuid, f.case_id
  ) e where f.n = p_fixture;
$$;

set local role authenticated;
set local request.jwt.claim.sub = '14000000-0000-4000-8000-000000000005';
select throws_ok($$select pg_temp.report()$$, 'P0001', 'forbidden', 'Buyer cannot read the Hub Operations report');
set local request.jwt.claim.sub = '14000000-0000-4000-8000-000000000003';
select throws_ok($$select pg_temp.report()$$, 'P0001', 'forbidden', 'Dispatcher is outside the finance workflow');
set local request.jwt.claim.sub = '14000000-0000-4000-8000-000000000002';
select throws_ok($$select pg_temp.report()$$, 'P0001', 'forbidden', 'Inactive admin cannot read the report');
set local request.jwt.claim.sub = '14000000-0000-4000-8000-000000000004';
select throws_ok($$select pg_temp.report()$$, 'P0001', 'forbidden', 'Another hub admin cannot read the pilot hub report');
set local request.jwt.claim.sub = '14000000-0000-4000-8000-000000000001';
select throws_ok($$select public.hub_payment_reconciliation_v1('reconciliation-other-hub', '2022-03-13')$$,
  'P0001', 'forbidden', 'Pilot report is scoped to the Ramanathapuram city-center hub');
select throws_ok($$select pg_temp.report(null)$$, 'P0001', 'invalid_request', 'Day is required');
select throws_ok($$select pg_temp.report('infinity')$$, 'P0001', 'invalid_request', 'Non-finite day is rejected');
select throws_ok($$select pg_temp.report('2022-03-13', -1)$$, 'P0001', 'invalid_request', 'Negative offset is rejected');
select ok((pg_temp.report()->>'day') = '2022-03-13' and
  (pg_temp.report()->>'as_of')::timestamptz = statement_timestamp(), 'Report includes named day and the refund snapshot timestamp');
select is(pg_temp.report()->'summary', '{
    "test_capture_count": 10, "test_capture_paise": 19000, "test_processed_refund_paise": 9900,
    "test_pending_refund_paise": 1200, "test_failed_refund_paise": 700,
    "sandbox_count": 1, "sandbox_nominal_paise": 4200, "review_count": 7
  }'::jsonb, 'Summary covers the complete IST capture day with sandbox amounts separate');
select set_eq($$select f.n from reconciliation_fixture f join jsonb_array_elements(pg_temp.report()->'entries') e
  on f.case_id = (e->>'case_id')::uuid$$,
  $$values (1), (2), (3), (4), (5), (6), (14), (15), (16), (17), (18)$$,
  'Day includes both boundary-near captures and excludes live, malformed, unscoped, and other-hub evidence');
select is((pg_temp.report('2022-03-12')->'entries'->0->>'case_id')::uuid,
  (select case_id from reconciliation_fixture where n = 7), 'The instant before midnight belongs to the previous IST day');
select is((pg_temp.report('2022-03-14')->'entries'->0->>'case_id')::uuid,
  (select case_id from reconciliation_fixture where n = 8), 'The exact end instant belongs to the next IST day');
select is(pg_temp.entry(1) - array['case_id', 'order_id', 'received_at', 'kind', 'amount_paise', 'disposition',
  'processed_refund_paise', 'pending_refund_paise', 'failed_refund_paise', 'needs_review'], '{}'::jsonb,
  'Report entries contain no provider identifiers, addresses or customer details');
select ok(pg_temp.entry(1) @> '{"processed_refund_paise":1600,"pending_refund_paise":300,"failed_refund_paise":200,"needs_review":true}',
  'Multiple item refunds aggregate once by capture and expose unresolved amounts');
select ok(pg_temp.entry(2) @> '{"processed_refund_paise":2500,"needs_review":false}',
  'Completed test cancellation appears once and clears the review indicator');
select ok(pg_temp.entry(3) @> '{"processed_refund_paise":800,"order_id":null,"needs_review":false}',
  'Refunded late payment survives deletion of its reservation');
select ok(pg_temp.entry(4) @> '{"processed_refund_paise":0,"needs_review":true}',
  'A captured late payment awaiting money movement is flagged');
select ok(pg_temp.entry(5) @> '{"processed_refund_paise":5000,"pending_refund_paise":0,"failed_refund_paise":0,"needs_review":false}'
  and pg_temp.entry(5)->'order_id' = pg_temp.entry(1)->'order_id',
  'The distinct extra capture never inherits the original capture’s item refunds');
select ok(pg_temp.entry(6) @> '{"kind":"sandbox","processed_refund_paise":0,"needs_review":false}',
  'A cancelled no-charge sandbox order carries nominal value without a payment exception');
select ok(pg_temp.entry(14) @> '{"amount_paise":1250,"needs_review":true}'
  and pg_temp.entry(15) @> '{"order_id":null,"needs_review":true}'
  and pg_temp.entry(16) @> '{"processed_refund_paise":0,"needs_review":true}',
  'Amount mismatch, missing accepted order and unrefunded cancellation require review');
select is(jsonb_array_length(pg_temp.report('2022-03-16')->'entries'), 25, 'The report returns at most 25 date rows');
select is(jsonb_array_length(pg_temp.report('2022-03-16', 25)->'entries'), 3, 'Offset yields only the remaining rows');
select is(pg_temp.report('2022-03-16', 25)->'summary', pg_temp.report('2022-03-16')->'summary',
  'Totals remain the complete day totals when paging');
select is((pg_temp.report('2022-03-16', 25)->'entries'->0->>'case_id')::uuid,
  (select case_id from reconciliation_fixture where n = 23), 'Tied received times use descending case ID for deterministic paging');
select ok(pg_temp.report('2022-03-17') @> '{"entries":[],"summary":{"test_capture_count":0,"sandbox_count":0,"review_count":0}}',
  'No matching captures produce a zero-valued report');
select ok(pg_temp.report('2022-03-18')->'summary' @>
  '{"test_capture_count":3,"test_processed_refund_paise":300,"test_pending_refund_paise":0,"review_count":3}',
  'Identical duplicate provider evidence counts once and conflicting evidence does not inflate totals');
select ok(pg_temp.report('2022-03-19')->'summary' @> '{"test_processed_refund_paise":0,"review_count":1}',
  'Conflicting payment ownership excludes a reused provider refund ID even across days');

reset role;
set local role service_role;
select throws_ok($$select pg_temp.evidence(1, 5)$$, 'P0001', 'forbidden', 'The service cannot fetch evidence on behalf of a buyer');
select throws_ok($$select pg_temp.evidence(1, 2)$$, 'P0001', 'forbidden', 'The service rejects an inactive admin');
select throws_ok($$select pg_temp.evidence(1, 4)$$, 'P0001', 'forbidden', 'The service rejects a different-hub admin');
select throws_ok($$select public.staging_reconciliation_capture_v1(null, gen_random_uuid())$$,
  'P0001', 'invalid_request', 'Provider evidence requires an actor identity');
select is((select count(*) from public.staging_reconciliation_capture_v1(
  '14000000-0000-4000-8000-000000000001', '34000000-0000-4000-8000-000000001000')), 0::bigint,
  'Unknown case returns no provider evidence');
select ok(pg_temp.evidence(6) is null and pg_temp.evidence(9) is null and pg_temp.evidence(10) is null
  and pg_temp.evidence(11) is null and pg_temp.evidence(12) is null and pg_temp.evidence(13) is null,
  'Sandbox, unscoped, other-hub, live, and malformed evidence are excluded from provider verification');
select ok(pg_temp.evidence(1) @> '{
  "provider_payment_id":"pay_Reconciliation1","provider_order_id":"order_Reconciliation1","amount_paise":5000,"currency":"INR",
  "refunds":[{"refund_id":null,"amount_paise":300,"status":"pending"}]
}' and jsonb_array_length(pg_temp.evidence(1)->'refunds') = 4,
  'Service evidence matches the exact payment and all four item refund records');
select ok(pg_temp.evidence(2)->'refunds' @> '[{
  "refund_id":"rfnd_ReconciliationCancellation","receipt":"ZG-Reconciliation-Cancellation","amount_paise":2500,"status":"processed"
}]', 'Service receives the exact full test refund identifier and receipt');
select ok(pg_temp.evidence(5)->'refunds' @> '[{
  "refund_id":"rfnd_ReconciliationLate5","amount_paise":5000,"status":"processed"
}]' and jsonb_array_length(pg_temp.evidence(5)->'refunds') = 1,
  'Extra capture exposes only its own late refund record');
select is(pg_temp.evidence(4)->'refunds', '[]'::jsonb, 'A valid Test Mode capture may have no refund records');
select is(jsonb_array_length(pg_temp.evidence(50)->'refunds'), 2,
  'Provider verification receives the original duplicate evidence to detect the inconsistency');

reset role;
select * from finish();
rollback;
