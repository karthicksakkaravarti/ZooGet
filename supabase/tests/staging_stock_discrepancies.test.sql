begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(41);

select ok((select bool_and(has_function_privilege('authenticated', signature, 'EXECUTE')
  and not has_function_privilege('anon', signature, 'EXECUTE')
  and not has_function_privilege('service_role', signature, 'EXECUTE'))
  from (values ('public.hub_stock_discrepancies_v1(text)'),
    ('public.report_stock_discrepancy_v1(uuid,uuid,integer,uuid)'),
    ('public.resolve_stock_discrepancy_v1(uuid)')) as f(signature)),
  'Only authenticated users may call the stock discrepancy RPCs');
select ok((select relrowsecurity from pg_class where oid = 'zooget_private.stock_discrepancies'::regclass)
  and not has_table_privilege('authenticated', 'zooget_private.stock_discrepancies', 'INSERT')
  and not has_table_privilege('authenticated', 'zooget_private.stock_discrepancy_summary', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.stock_discrepancies', 'UPDATE'),
  'The ledger and projection stay private');

with fixture_users as (
  insert into auth.users (id)
  select ('19000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid from generate_series(1, 9) as s(i)
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;

insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('stock-review-other-hub', 'ramanathapuram', 'Other hub', 'மற்றொரு மையம்');
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values
  ('29000000-0000-4000-8000-000000000001', 'stock-review-test-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true),
  ('29000000-0000-4000-8000-000000000002', 'stock-review-test-salt', 'Salt', 'உப்பு', '1 kg', 'pantry', true),
  ('29000000-0000-4000-8000-000000000003', 'stock-review-test-oats', 'Oats', 'ஓட்ஸ்', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values
  ('ramanathapuram-city-center', '29000000-0000-4000-8000-000000000001', 2500, 5, true),
  ('ramanathapuram-city-center', '29000000-0000-4000-8000-000000000002', 1500, 3, true),
  ('ramanathapuram-city-center', '29000000-0000-4000-8000-000000000003', 5000, 5, true);
insert into zooget_private.staging_checkout_testers (user_id)
values ('19000000-0000-4000-8000-000000000001'), ('19000000-0000-4000-8000-000000000008');

insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values
  ('ramanathapuram-city-center', '19000000-0000-4000-8000-000000000003', 'picker', true),
  ('ramanathapuram-city-center', '19000000-0000-4000-8000-000000000004', 'dispatcher', true),
  ('ramanathapuram-city-center', '19000000-0000-4000-8000-000000000005', 'admin', true),
  ('stock-review-other-hub', '19000000-0000-4000-8000-000000000006', 'picker', true),
  ('stock-review-other-hub', '19000000-0000-4000-8000-000000000006', 'admin', true),
  ('ramanathapuram-city-center', '19000000-0000-4000-8000-000000000007', 'picker', false);

create temporary table stock_review_orders (label text primary key, id uuid, reservation_id uuid);
create temporary table stock_review_cases (label text primary key, id uuid not null);
grant select on stock_review_orders, stock_review_cases to authenticated;
grant insert on stock_review_cases to authenticated;

do $$
declare
  v_user uuid := '19000000-0000-4000-8000-000000000001';
  v_res uuid;
  v_order uuid;
begin
  perform set_config('request.jwt.claim.sub', v_user::text, true);
  select r.reservation_id into strict v_res
  from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"29000000-0000-4000-8000-000000000001","quantity":2},
     {"product_id":"29000000-0000-4000-8000-000000000002","quantity":1}]',
    gen_random_uuid(), '20 Main Road', 'Clock tower') r;
  select o.order_id into strict v_order from public.place_staging_test_order_v1(v_user, v_res) o;
  insert into stock_review_orders values ('Sandbox', v_order, v_res);

  v_user := '19000000-0000-4000-8000-000000000008';
  perform set_config('request.jwt.claim.sub', v_user::text, true);
  select r.reservation_id into strict v_res
  from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"29000000-0000-4000-8000-000000000003","quantity":1}]',
    gen_random_uuid(), '20 Main Road', 'Clock tower') r;
  perform * from public.staging_razorpay_checkout_attempt_v1(v_user, v_res, true);
  perform * from public.bind_checkout_payment_v1(v_user, v_res, 'order_StockReviewTest', 5000, 'INR');
  select p.order_id into strict v_order
  from public.record_staging_razorpay_capture_v1('order_StockReviewTest', 'pay_StockReviewTest', 5000, 'INR') p;
  insert into stock_review_orders values ('Razorpay Test', v_order, v_res);

  v_user := '19000000-0000-4000-8000-000000000009';
  perform set_config('request.jwt.claim.sub', v_user::text, true);
  select r.reservation_id into strict v_res
  from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"29000000-0000-4000-8000-000000000003","quantity":1}]',
    gen_random_uuid(), '20 Main Road', 'Clock tower') r;
  perform * from public.prepare_checkout_payment_v1(v_user, v_res);
  perform * from public.bind_checkout_payment_v1(v_user, v_res, 'order_StockReviewLive', 5000, 'INR');
  select p.order_id into strict v_order
  from public.record_checkout_capture_v1('order_StockReviewLive', 'pay_StockReviewLive', 5000, 'INR') p;
  insert into stock_review_orders values ('Razorpay Live', v_order, v_res);

  v_user := '19000000-0000-4000-8000-000000000002';
  perform set_config('request.jwt.claim.sub', v_user::text, true);
  select r.reservation_id into strict v_res
  from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"29000000-0000-4000-8000-000000000001","quantity":2}]',
    gen_random_uuid(), '20 Main Road', 'Clock tower') r;
  insert into stock_review_orders values ('Other Buyer Hold', null, v_res);
end;
$$;

create function pg_temp.stock_action(p_label text, p_action text)
returns text language sql as $$
  select f.status from stock_review_orders s
  cross join lateral public.advance_order_fulfillment_v1(s.id, p_action, gen_random_uuid()) f
  where s.label = p_label;
$$;

create function pg_temp.stock_report(p_label text, p_item_id integer, p_units integer, p_request integer)
returns jsonb language sql as $$
  select to_jsonb(d) from stock_review_orders s
  cross join lateral public.report_stock_discrepancy_v1(s.id,
    ('29000000-0000-4000-8000-' || lpad(p_item_id::text, 12, '0'))::uuid,
    p_units, ('39000000-0000-4000-8000-' || lpad(p_request::text, 12, '0'))::uuid) d
  where s.label = p_label;
$$;

create function pg_temp.stock_resolve(p_label text)
returns jsonb language sql as $$
  select to_jsonb(d) from stock_review_cases s
  cross join lateral public.resolve_stock_discrepancy_v1(s.id) d where s.label = p_label;
$$;

create function pg_temp.stock_queue(p_label text)
returns jsonb language sql as $$
  select r from stock_review_orders s
  cross join jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') r
  where r->>'order_id' = s.id::text and s.label = p_label;
$$;

set local role authenticated;
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000001';
select throws_ok($$select * from public.hub_stock_discrepancies_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'The buyer cannot read the stock exception list');
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 1, 1)$$,
  'P0001', 'forbidden', 'The buyer cannot report a stock discrepancy');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000006';
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 1, 1)$$,
  'P0001', 'forbidden', 'Staff at another hub cannot report on this order');
select throws_ok($$select * from public.hub_stock_discrepancies_v1('stock-review-other-hub')$$,
  'P0001', 'forbidden', 'The stock exception workflow is restricted to the pilot hub');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000007';
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 1, 1)$$,
  'P0001', 'forbidden', 'An inactive picker cannot report');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000005';
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 1, 1)$$,
  'P0001', 'forbidden', 'Admin access alone does not grant picker actions');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000003';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 1, 1)$$,
  'P0001', 'stale_transition', 'The picker must start picking before reporting');
select ok(pg_temp.stock_queue('Sandbox')->'can_report_stock_discrepancy' = 'false'::jsonb
  and pg_temp.stock_queue('Sandbox')->'stock_discrepancy' = 'false'::jsonb,
  'A confirmed order exposes no report action or open discrepancy');
select is(pg_temp.stock_action('Sandbox', 'start_picking'), 'picking', 'Picker starts the sandbox order');
select is(pg_temp.stock_action('Razorpay Test', 'start_picking'), 'picking', 'Picker starts the Razorpay Test order');
select is(pg_temp.stock_action('Razorpay Live', 'start_picking'), 'picking', 'Picker starts an existing live order normally');
select ok(pg_temp.stock_queue('Razorpay Test')->'can_report_stock_discrepancy' = 'true'::jsonb
  and pg_temp.stock_queue('Razorpay Live')->'can_report_stock_discrepancy' = 'false'::jsonb,
  'The report action is restricted to eligible test orders');
select throws_ok($$select pg_temp.stock_report('Razorpay Live', 3, 1, 5)$$,
  'P0001', 'forbidden', 'Picker cannot change a live order through the test workflow');
select throws_ok($$select pg_temp.stock_report('Sandbox', 3, 1, 1)$$,
  'P0001', 'invalid_request', 'Only a product from the order snapshot can be reported');
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 3, 1)$$,
  'P0001', 'invalid_request', 'The reported missing count cannot exceed the ordered quantity');
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 0, 1)$$,
  'P0001', 'invalid_request', 'A zero-unit discrepancy is invalid');

insert into stock_review_cases values
  ('Rice', (pg_temp.stock_report('Sandbox', 1, 2, 1)->>'case_id')::uuid),
  ('Salt', (pg_temp.stock_report('Sandbox', 2, 1, 2)->>'case_id')::uuid),
  ('Oats', (pg_temp.stock_report('Razorpay Test', 3, 1, 3)->>'case_id')::uuid);
select is((pg_temp.stock_report('Sandbox', 1, 2, 1)->>'case_id')::uuid,
  (select id from stock_review_cases where label = 'Rice'), 'An exact report replay returns the original case');
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 1, 1)$$,
  'P0001', 'request_conflict', 'A reused request ID cannot change the missing quantity');
select throws_ok($$select pg_temp.stock_report('Sandbox', 1, 2, 4)$$,
  'P0001', 'discrepancy_already_reported', 'A fresh request cannot duplicate the same order and product case');
select is((select count(*) from public.hub_stock_discrepancies_v1('ramanathapuram-city-center')), 3::bigint,
  'The picker can see the held order lines');
select ok(pg_temp.stock_queue('Sandbox')->'stock_discrepancy' = 'true'::jsonb
  and pg_temp.stock_queue('Sandbox')->'allowed_actions' = '[]'::jsonb,
  'The staff queue suppresses Pack while a discrepancy is open');
select throws_ok($$select pg_temp.stock_action('Sandbox', 'pack')$$,
  'P0001', 'stock_discrepancy_open', 'A stale Pack request is rejected by the original fulfillment endpoint');
select throws_ok($$select pg_temp.stock_resolve('Salt')$$,
  'P0001', 'forbidden', 'A picker cannot allocate replacement stock');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000004';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select * from public.hub_stock_discrepancies_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Dispatch access alone does not grant access to the exception ledger');
select is(pg_temp.stock_queue('Sandbox')->'stock_discrepancy', 'true'::jsonb,
  'The dispatcher queue shows a hold without exposing the audit ledger');

reset role;
select ok((select available_units = 3 from zooget_private.hub_catalog where product_id = '29000000-0000-4000-8000-000000000001')
  and (select available_units = 2 from zooget_private.hub_catalog where product_id = '29000000-0000-4000-8000-000000000002'),
  'Reports preserve inventory counts');
set local role authenticated;
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000005';
select throws_ok($$select pg_temp.stock_resolve('Rice')$$,
  'P0001', 'insufficient_stock', 'Replacement allocation cannot consume another buyer’s hold');
select ok((select d.status = 'open' and d.stock_before_units is null and d.stock_after_units is null
  from public.hub_stock_discrepancies_v1('ramanathapuram-city-center') d
  where d.case_id = (select s.id from stock_review_cases s where s.label = 'Rice')),
  'A rejected allocation leaves the case open and inventory audit fields unset');
select is(pg_temp.stock_resolve('Salt')->>'status', 'resolved', 'An active hub admin can allocate a replacement');
select ok(pg_temp.stock_resolve('Salt')->>'stock_before_units' = '2'
  and pg_temp.stock_resolve('Salt')->>'stock_after_units' = '1',
  'Resolution records original counts and an exact replay preserves them');

set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000003';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select pg_temp.stock_action('Sandbox', 'pack')$$,
  'P0001', 'stock_discrepancy_open', 'Resolving one line does not release the remaining hold');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000002';
select ok(public.release_checkout_v1((select reservation_id from stock_review_orders where label = 'Other Buyer Hold')),
  'The other buyer can release their stock hold normally');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000005';
select is(pg_temp.stock_resolve('Rice')->>'status', 'resolved', 'Reconciliation succeeds after enough stock is available');
select ok(pg_temp.stock_resolve('Rice')->>'stock_before_units' = '3'
  and pg_temp.stock_resolve('Rice')->>'stock_after_units' = '1',
  'The same case retry does not allocate the same units twice');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000003';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select ok(pg_temp.stock_queue('Sandbox')->'stock_discrepancy' = 'false'::jsonb
  and pg_temp.stock_queue('Sandbox')->'allowed_actions' = '["pack"]'::jsonb,
  'Pack returns to the picking queue after all cases on the order are reconciled');
select is(pg_temp.stock_action('Sandbox', 'pack'), 'packed', 'The original order can resume packing');
select is((select count(*) from public.hub_stock_discrepancies_v1('ramanathapuram-city-center')), 1::bigint,
  'Pickers only see exceptions on still-picking orders');

reset role;
select ok((select o.status = 'packed' and o.subtotal_paise = 6500
    and o.items = r.items and p.amount_paise = 6500 and c.disposition = 'confirmed'
    and not exists (select 1 from zooget_private.checkout_order_cancellations x where x.order_id = o.id)
  from stock_review_orders s
  join zooget_private.checkout_orders o on o.id = s.id
  join zooget_private.checkout_reservations r on r.id = o.reservation_id
  join zooget_private.checkout_payments p on p.reservation_id = o.reservation_id
  join zooget_private.checkout_captures c on c.reservation_id = o.reservation_id
  where s.label = 'Sandbox'), 'The order snapshot, customer charge, and capture are unchanged');
select ok((select count(*) = 2 and bool_and(d.stock_after_units = 1 and
    d.reported_by = '19000000-0000-4000-8000-000000000003' and
    d.resolved_by = '19000000-0000-4000-8000-000000000005' and d.resolved_at >= d.reported_at)
  from zooget_private.stock_discrepancies d
  join stock_review_orders s on s.id = d.order_id where s.label = 'Sandbox')
  and (select count(*) = 2 and bool_and(c.available_units = 1) from zooget_private.hub_catalog c
    where c.product_id in ('29000000-0000-4000-8000-000000000001', '29000000-0000-4000-8000-000000000002')),
  'One private audit row per order line records the actors and exact allocation');

select * from finish();
rollback;
