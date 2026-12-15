begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(40);

select ok(
  (select bool_and(has_function_privilege('service_role', sig, 'EXECUTE')
    and not has_function_privilege('authenticated', sig, 'EXECUTE')
    and not has_function_privilege('anon', sig, 'EXECUTE'))
  from (values ('public.staging_order_cancellation_v1(uuid,uuid,boolean)'),
    ('public.record_staging_order_refund_v1(uuid,text,text,bigint,text)')) as f(sig)),
  'Only the verified Edge Function can cancel and reconcile refunds'
);
select ok(
  (select bool_and(has_function_privilege('authenticated', sig, 'EXECUTE')
    and not has_function_privilege('anon', sig, 'EXECUTE')
    and not has_function_privilege('service_role', sig, 'EXECUTE'))
  from (values ('public.customer_orders_v4()'), ('public.hub_cancellation_refunds_v1(text)')) as f(sig)),
  'Owner and admin read endpoints grant access to the signed-in role'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'zooget_private.checkout_order_cancellations'::regclass)
  and not has_table_privilege('authenticated', 'zooget_private.checkout_order_cancellations', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.checkout_order_cancellations', 'UPDATE'),
  'The cancellation ledger has RLS and can only be updated through a scoped function'
);

with fixture_users as (
  insert into auth.users (id)
  select ('16000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid
  from generate_series(1, 8) as s(i)
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values
  ('26000000-0000-4000-8000-000000000001', 'cancel-test-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true),
  ('26000000-0000-4000-8000-000000000002', 'cancel-test-salt', 'Salt', 'உப்பு', '500 g', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values
  ('ramanathapuram-city-center', '26000000-0000-4000-8000-000000000001', 2500, 20, true),
  ('ramanathapuram-city-center', '26000000-0000-4000-8000-000000000002', 700, 9, true);

insert into zooget_private.staging_checkout_testers (user_id)
select u.id from auth.users as u where u.id between
  '16000000-0000-4000-8000-000000000001' and '16000000-0000-4000-8000-000000000006';
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values
  ('ramanathapuram-city-center', '16000000-0000-4000-8000-000000000007', 'picker', true),
  ('ramanathapuram-city-center', '16000000-0000-4000-8000-000000000008', 'admin', true);

create temporary table cancellation_orders (
  label text primary key, id uuid not null, owner_id uuid not null, amount_paise bigint not null
);
grant select on cancellation_orders to authenticated, service_role;

do $$
declare
  v_fixture record;
  v_owner uuid;
  v_order uuid;
  v_hold record;
  v_items jsonb := '[{"product_id":"26000000-0000-4000-8000-000000000001","quantity":1}]';
begin
  for v_fixture in select * from (values
    ('Refund', 1), ('Simulated', 2), ('Picking', 3), ('Live', 4), ('Revoked', 5), ('Failed', 6)
  ) as f(label, n) loop
    v_owner := ('16000000-0000-4000-8000-' || lpad(v_fixture.n::text, 12, '0'))::uuid;
    perform set_config('request.jwt.claim.sub', v_owner::text, true);
    select * into strict v_hold from public.reserve_checkout_v2(
      9.5, 78.5,
      case when v_fixture.label = 'Refund' then
        '[{"product_id":"26000000-0000-4000-8000-000000000001","quantity":2},
          {"product_id":"26000000-0000-4000-8000-000000000002","quantity":1}]'::jsonb
      else v_items end,
      gen_random_uuid(), '15 Main Road', 'Clock tower'
    );

    if v_fixture.label = 'Simulated' then
      select o.order_id into strict v_order from public.place_staging_test_order_v1(v_owner, v_hold.reservation_id) as o;
    elsif v_fixture.label = 'Live' then
      perform * from public.prepare_checkout_payment_v1(v_owner, v_hold.reservation_id);
      perform * from public.bind_checkout_payment_v1(v_owner, v_hold.reservation_id,
        'order_CancelLive', v_hold.subtotal_paise, 'INR');
      select o.order_id into strict v_order from public.record_checkout_capture_v1(
        'order_CancelLive', 'pay_CancelLive', v_hold.subtotal_paise, 'INR') as o;
    else
      perform * from public.staging_razorpay_checkout_attempt_v1(v_owner, v_hold.reservation_id, true);
      perform * from public.bind_checkout_payment_v1(v_owner, v_hold.reservation_id,
        'order_Cancel' || v_fixture.label, v_hold.subtotal_paise, 'INR');
      select o.order_id into strict v_order from public.record_staging_razorpay_capture_v1(
        'order_Cancel' || v_fixture.label, 'pay_Cancel' || v_fixture.label, v_hold.subtotal_paise, 'INR') as o;
    end if;
    insert into cancellation_orders values (v_fixture.label, v_order, v_owner, v_hold.subtotal_paise);
  end loop;
end;
$$;

update zooget_private.hub_catalog set enabled = false where product_id = '26000000-0000-4000-8000-000000000002';
delete from zooget_private.staging_checkout_testers where user_id = '16000000-0000-4000-8000-000000000005';

set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000001';
set local role authenticated;
select ok((select can_cancel and status = 'confirmed' and refund_status is null and refund_amount_paise is null
  from public.customer_orders_v4()), 'A confirmed Test Mode order is eligible and has no refund yet');
select throws_ok($$select * from public.hub_cancellation_refunds_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'A customer cannot read the hub refund audit');
select throws_ok($$select * from public.staging_order_cancellation_v1(
  '16000000-0000-4000-8000-000000000001', gen_random_uuid(), true)$$,
  '42501', 'permission denied for function staging_order_cancellation_v1', 'Customers cannot call the service RPC directly');
reset role;

set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000004';
set local role authenticated;
select ok((select not can_cancel and status = 'confirmed' from public.customer_orders_v4()),
  'A live payment appears without a staging cancellation action');
reset role;

set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000005';
set local role authenticated;
select ok((select not can_cancel from public.customer_orders_v4()),
  'A revoked tester does not see a new cancellation action');
reset role;

set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000007';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
set local role authenticated;
select lives_ok($$select * from public.advance_order_fulfillment_v1(
  (select id from cancellation_orders where label = 'Picking'), 'start_picking', gen_random_uuid())$$,
  'A picker can claim an order before the cancellation has taken place');
reset role;

create temporary table cancellation_results (label text primary key, result jsonb not null);
grant select, insert on cancellation_results to service_role;

set local role service_role;
select is((select count(*) from public.staging_order_cancellation_v1(
    '16000000-0000-4000-8000-000000000002', (select id from cancellation_orders where label = 'Refund'), true)),
  0::bigint, 'A different staging tester cannot cancel the order');
select throws_ok($$select * from public.staging_order_cancellation_v1(
  (select owner_id from cancellation_orders where label = 'Refund'),
  (select id from cancellation_orders where label = 'Refund'), false)$$,
  'P0001', 'not_cancelled', 'Reading the refund status does not create a cancellation');
select throws_ok($$select * from public.staging_order_cancellation_v1(
  (select owner_id from cancellation_orders where label = 'Picking'),
  (select id from cancellation_orders where label = 'Picking'), true)$$,
  'P0001', 'not_cancellable', 'Cancellation cannot proceed once picking acquired the order');
select throws_ok($$select * from public.staging_order_cancellation_v1(
  (select owner_id from cancellation_orders where label = 'Live'),
  (select id from cancellation_orders where label = 'Live'), true)$$,
  'P0001', 'not_cancellable', 'Live payments cannot enter a Test Mode refund');
select throws_ok($$select * from public.staging_order_cancellation_v1(
  (select owner_id from cancellation_orders where label = 'Revoked'),
  (select id from cancellation_orders where label = 'Revoked'), true)$$,
  'P0001', 'forbidden', 'Revoked tester cannot start a new cancellation');

insert into cancellation_results
select 'pending', to_jsonb(c) from cancellation_orders as o
cross join lateral public.staging_order_cancellation_v1(o.owner_id, o.id, true) as c where o.label = 'Refund';
select ok((select result->>'refund_status' = 'pending' and result->>'refund_amount_paise' = '5700'
  and result->>'provider_payment_id' = 'pay_CancelRefund' and result->'provider_refund_id' = 'null'::jsonb
  and result->>'refund_receipt' = 'ZG-C-' || replace(result->>'order_id', '-', '')
  from cancellation_results where label = 'pending'),
  'Cancelling derives the full amount and stable refund key from the original Test Mode capture');
select is((select to_jsonb(c) from cancellation_orders as o
  cross join lateral public.staging_order_cancellation_v1(o.owner_id, o.id, true) as c where o.label = 'Refund'),
  (select result from cancellation_results where label = 'pending'), 'Cancellation retry returns the same durable request');
select is((select to_jsonb(c) from cancellation_orders as o
  cross join lateral public.staging_order_cancellation_v1(o.owner_id, o.id, false) as c where o.label = 'Refund'),
  (select result from cancellation_results where label = 'pending'), 'The status call can recover a lost cancellation result');
reset role;

select is((select available_units from zooget_private.hub_catalog
  where product_id = '26000000-0000-4000-8000-000000000001'), 15, 'A repeated cancellation restores two rice units once');
select ok((select available_units = 9 and not enabled from zooget_private.hub_catalog
  where product_id = '26000000-0000-4000-8000-000000000002'), 'A cancelled order restores disabled inventory without listing it');
select is((select disposition from zooget_private.checkout_captures where provider_payment_id = 'pay_CancelRefund'),
  'confirmed', 'The original payment capture is retained unchanged');

set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000007';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
set local role authenticated;
select throws_ok($$select * from public.advance_order_fulfillment_v1(
  (select id from cancellation_orders where label = 'Refund'), 'start_picking', gen_random_uuid())$$,
  'P0001', 'stale_transition', 'A picking action cannot claim an already cancelled order');
select ok(not exists (
  select 1 from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') as o
  where o->>'order_id' = (select id::text from cancellation_orders where label = 'Refund')
), 'The shared work queue excludes cancelled orders for old and new clients');
select throws_ok($$select * from public.hub_cancellation_refunds_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Picker role does not permit refund reconciliation access');
reset role;

set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000001';
set local role authenticated;
select ok((select status = 'cancelled' and not can_cancel and refund_status = 'pending' and refund_amount_paise = 5700
  and delivery_address = '{"address_line":"15 Main Road","landmark":"Clock tower"}'::jsonb
  from public.customer_orders_v4()), 'The owner can still see the cancelled order, address and pending refund');
select ok(not exists (select from public.customer_orders_v1())
  and not exists (select from public.customer_orders_v2()) and not exists (select from public.customer_orders_v3()),
  'Legacy histories omit the status they cannot display');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000002';
select is((select count(*) from public.customer_orders_v4() where status = 'cancelled'),
  0::bigint, 'A second customer cannot read the cancelled order or refund');
reset role;

set local role service_role;
select throws_ok($$select * from public.record_staging_order_refund_v1(
  (select id from cancellation_orders where label = 'Refund'), 'pay_CancelRefund', 'rfnd_CancelA', 5699, 'processed')$$,
  'P0001', 'refund_mismatch', 'A mismatched provider amount cannot update the ledger');
select throws_ok($$select * from public.record_staging_order_refund_v1(
  (select id from cancellation_orders where label = 'Refund'), 'pay_CancelPicking', 'rfnd_CancelA', 5700, 'processed')$$,
  'P0001', 'refund_mismatch', 'A different payment cannot bind a refund to the cancellation');
select ok((select refund_status = 'pending' and provider_refund_id = 'rfnd_CancelA'
  from public.record_staging_order_refund_v1((select id from cancellation_orders where label = 'Refund'),
    'pay_CancelRefund', 'rfnd_CancelA', 5700, 'pending')), 'Provider refund ID is persisted while it is pending');
select throws_ok($$select * from public.record_staging_order_refund_v1(
  (select id from cancellation_orders where label = 'Refund'), 'pay_CancelRefund', 'rfnd_CancelB', 5700, 'processed')$$,
  'P0001', 'refund_mismatch', 'A second provider ID cannot take over the same refund');
select is((select refund_status from public.record_staging_order_refund_v1(
    (select id from cancellation_orders where label = 'Refund'), 'pay_CancelRefund', 'rfnd_CancelA', 5700, 'processed')),
  'processed', 'A matching response can move pending to processed');
select is((select refund_status from public.record_staging_order_refund_v1(
    (select id from cancellation_orders where label = 'Refund'), 'pay_CancelRefund', 'rfnd_CancelA', 5700, 'pending')),
  'processed', 'A delayed pending response cannot undo a processed refund');
select ok((select c.refund_status = 'not_required' and c.refund_amount_paise = 0 and c.provider_payment_id is null
    and c.provider_refund_id is null and c.refund_receipt is null from cancellation_orders as o
    cross join lateral public.staging_order_cancellation_v1(o.owner_id, o.id, true) as c where o.label = 'Simulated'),
  'A no-charge cancellation restores the basket with zero refund and no provider identifiers');
select throws_ok($$select * from public.record_staging_order_refund_v1(
  (select id from cancellation_orders where label = 'Simulated'), 'pay_CancelRefund', 'rfnd_CancelA', 2500, 'processed')$$,
  'P0001', 'refund_mismatch', 'A no-charge cancellation cannot be sent to Razorpay');
select is((select c.refund_status from cancellation_orders as o
  cross join lateral public.staging_order_cancellation_v1(o.owner_id, o.id, true) as c where o.label = 'Failed'),
  'pending', 'A provider failure fixture begins with a durable pending refund');
select is((select refund_status from public.record_staging_order_refund_v1(
    (select id from cancellation_orders where label = 'Failed'), 'pay_CancelFailed', 'rfnd_CancelFailed', 2500, 'failed')),
  'failed', 'Provider-confirmed failure stays distinct from pending');
select is((select refund_status from public.record_staging_order_refund_v1(
    (select id from cancellation_orders where label = 'Failed'), 'pay_CancelFailed', 'rfnd_CancelFailed', 2500, 'pending')),
  'failed', 'A delayed pending response cannot undo a terminal failure');
reset role;

delete from zooget_private.staging_checkout_testers where user_id = '16000000-0000-4000-8000-000000000001';
set local role service_role;
select is((select c.refund_status from cancellation_orders as o
  cross join lateral public.staging_order_cancellation_v1(o.owner_id, o.id, false) as c where o.label = 'Refund'),
  'processed', 'Tester revocation does not hide an existing refund from its owner');
reset role;

set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000008';
set local role authenticated;
select ok((select count(*) = 3 and bool_and(not (to_jsonb(c) ?| array['provider_refund_id', 'provider_payment_id', 'delivery_address']))
  from public.hub_cancellation_refunds_v1('ramanathapuram-city-center') as c),
  'An active admin sees the scoped cancellation audit without provider identifiers or addresses');
select throws_ok($$select * from public.hub_cancellation_refunds_v1('different-hub')$$,
  'P0001', 'forbidden', 'City-center admin cannot read a different hub cancellation audit');
reset role;

select * from finish();
rollback;
