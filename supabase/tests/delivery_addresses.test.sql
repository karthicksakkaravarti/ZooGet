begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(34);

select ok(
  (select bool_and(has_function_privilege('authenticated', sig, 'EXECUTE')
    and not has_function_privilege('anon', sig, 'EXECUTE')
    and not has_function_privilege('service_role', sig, 'EXECUTE'))
   from (values ('public.reserve_checkout_v2(double precision,double precision,jsonb,uuid,text,text)'),
                ('public.customer_orders_v3()')) as f(sig)),
  'Only signed-in client roles can reserve and read delivery addresses'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'zooget_private.checkout_delivery_addresses'::regclass)
  and not has_table_privilege('authenticated', 'zooget_private.checkout_delivery_addresses', 'SELECT')
  and not has_table_privilege('authenticated', 'zooget_private.checkout_delivery_addresses', 'INSERT')
  and not has_table_privilege('service_role', 'zooget_private.checkout_delivery_addresses', 'UPDATE'),
  'The address snapshot table is private and has RLS'
);

with fixture_users as (
  insert into auth.users (id)
  select ('15000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid
  from generate_series(1, 8) as s(i)
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('25000000-0000-4000-8000-000000000001', 'delivery-address-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '25000000-0000-4000-8000-000000000001', 4500, 10, true);

insert into zooget_private.staging_checkout_testers (user_id)
values ('15000000-0000-4000-8000-000000000001'), ('15000000-0000-4000-8000-000000000002');

insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name)
values
  ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000004', 'picker', true, null),
  ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000005', 'dispatcher', true, null),
  ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000006', 'rider', true, 'Assigned rider'),
  ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000007', 'rider', true, 'Other rider'),
  ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000008', 'admin', true, null);

create temporary table address_holds (label text primary key, result jsonb not null);
create temporary table address_orders (label text primary key, id uuid not null);
grant select, insert on address_holds to authenticated;
grant select on address_orders to authenticated;

create function pg_temp.address_hold(
  p_address_line text, p_landmark text, p_latitude double precision default 9.5, p_quantity integer default 1
)
returns jsonb
language sql
as $$
  select to_jsonb(r)
  from public.reserve_checkout_v2(p_latitude, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', '25000000-0000-4000-8000-000000000001',
      'quantity', p_quantity)), '35000000-0000-4000-8000-000000000001', p_address_line, p_landmark) as r;
$$;

set local request.jwt.claim.sub = '';
set local role authenticated;
select throws_ok($$select pg_temp.address_hold('15 Main Road', 'Near the clock tower')$$,
  '42501', 'Authentication required', 'A role without a customer session cannot reserve');
set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.address_hold('15 Main Road', 'Near the clock tower', 10.5)$$,
  'P0001', 'outside_zone', 'Address checkout applies the existing coverage check to the selected pin');
select throws_ok(format('select pg_temp.address_hold(%L, %L)', address_line, landmark),
  'P0001', 'invalid_delivery_address', description)
from (values
  (U&' \00A0\2002', 'Clock tower', 'Unicode space-only address lines are rejected'),
  ('15 Main Road', null, 'A landmark is required'),
  (repeat('க', 161), 'Clock tower', 'Address length is limited to 160 Unicode characters'),
  ('15 Main Road', repeat('க', 121), 'Landmark length is limited to 120 Unicode characters'),
  (E'15 Main Road\nBuilding 2', 'Clock tower', 'Line breaks in address lines are rejected'),
  ('15 Main Road', U&'Clock\2028tower', 'Unicode line separators in landmarks are rejected'),
  ('15 Main Road', E'Clock\ttower', 'Control characters in landmarks are rejected')
) as bad(address_line, landmark, description);

insert into address_holds values ('addressed', pg_temp.address_hold(U&' 15 பிரதான சாலை\00A0', '  Near the clock tower  '));
select is((select result->'delivery_address' from address_holds where label = 'addressed'),
  '{"address_line":"15 பிரதான சாலை","landmark":"Near the clock tower"}'::jsonb,
  'An inside pin and valid details create a canonical address snapshot');
select ok((select result->>'subtotal_paise' = '4500' and jsonb_array_length(result->'items') = 1
  and (result->>'expires_at')::timestamptz > now() from address_holds where label = 'addressed'),
  'The addressed reservation keeps the held quote and expiry');
select is(pg_temp.address_hold('15 பிரதான சாலை', 'Near the clock tower'),
  (select result from address_holds where label = 'addressed'), 'A normalized address retry returns exactly the same hold');
select throws_ok($$select pg_temp.address_hold('16 பிரதான சாலை', 'Near the clock tower')$$,
  'P0001', 'request_conflict', 'The request ID cannot be reused for a different address line');
select throws_ok($$select pg_temp.address_hold('15 பிரதான சாலை', 'Near the post office')$$,
  'P0001', 'request_conflict', 'The request ID cannot be reused for a different landmark');
select throws_ok($$select pg_temp.address_hold('15 பிரதான சாலை', 'Near the clock tower', 9.6)$$,
  'P0001', 'request_conflict', 'Existing idempotency still rejects a changed pin');
select throws_ok($$select pg_temp.address_hold('15 பிரதான சாலை', 'Near the clock tower', 9.5, 2)$$,
  'P0001', 'request_conflict', 'Existing idempotency still rejects changed items');
reset role;

select is((select count(*) from zooget_private.checkout_delivery_addresses), 1::bigint,
  'Validation and retries leave a single address snapshot');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000002';
set local role authenticated;
insert into address_holds
select 'legacy', to_jsonb(r) from public.reserve_checkout_v1(9.5, 78.5,
  '[{"product_id":"25000000-0000-4000-8000-000000000001","quantity":1}]', '35000000-0000-4000-8000-000000000001') as r;
select ok((select result->>'subtotal_paise' = '4500' and not (result ? 'delivery_address')
  from address_holds where label = 'legacy'), 'A v1 client can still reserve at the same quote without an address');
select throws_ok($$select pg_temp.address_hold('15 Main Road', 'Near the clock tower')$$,
  'P0001', 'request_conflict', 'A retry cannot attach an address to an older client’s hold');
reset role;

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000003';
set local role authenticated;
insert into address_holds values ('unicode', pg_temp.address_hold(repeat('க', 160), repeat('க', 120)));
select ok((select char_length(result->'delivery_address'->>'address_line') = 160
  and char_length(result->'delivery_address'->>'landmark') = 120 from address_holds where label = 'unicode'),
  'A second customer can use the same request ID and both limits accept multibyte characters');
reset role;

do $$
declare
  v_reservation_id uuid;
  v_user_id constant uuid := '15000000-0000-4000-8000-000000000001';
begin
  select (result->>'reservation_id')::uuid into strict v_reservation_id from address_holds where label = 'addressed';
  perform * from public.staging_razorpay_checkout_attempt_v1(v_user_id, v_reservation_id, true);
  perform * from public.bind_checkout_payment_v1(v_user_id, v_reservation_id, 'order_AddressFixture', 4500, 'INR');
  insert into address_orders select 'addressed', o.order_id
    from public.record_staging_razorpay_capture_v1('order_AddressFixture', 'pay_AddressFixture', 4500, 'INR') as o;
  insert into address_orders select 'legacy', o.order_id
    from address_holds as h
    cross join lateral public.place_staging_test_order_v1('15000000-0000-4000-8000-000000000002',
      (h.result->>'reservation_id')::uuid) as o
    where h.label = 'legacy';
end;
$$;

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
set local role authenticated;
select is((select delivery_address from public.customer_orders_v3()),
  (select result->'delivery_address' from address_holds where label = 'addressed'),
  'The owner reads exactly the paid order’s immutable address');
select is((select to_jsonb(o) - 'delivery_address' from public.customer_orders_v3() as o),
  (select to_jsonb(o) from public.customer_orders_v2() as o), 'The existing order contract and paid status are preserved');
select throws_ok($$select public.hub_fulfillment_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Customer sessions cannot access rider or dispatcher address data');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000002';
select ok((select order_id = (select id from address_orders where label = 'legacy') and delivery_address is null
  from public.customer_orders_v3()), 'A different owner sees only their own legacy order with no address');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000008';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select public.hub_fulfillment_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Catalog admins alone cannot inspect addresses');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000004';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select ok((select count(*) = 2 and bool_and(o->'delivery_address' = 'null'::jsonb)
  from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') o),
  'A picker gets orders without address details');
do $$
declare
  v_order_id uuid := (select id from address_orders where label = 'addressed');
begin
  perform * from public.advance_order_fulfillment_v1(v_order_id, 'start_picking', gen_random_uuid());
  perform * from public.advance_order_fulfillment_v1(v_order_id, 'pack', gen_random_uuid());
end;
$$;

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000005';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select ok((select o->'delivery_address' = (select result->'delivery_address' from address_holds where label = 'addressed')
  and o->>'is_test_order' = 'true' and o->>'status' = 'packed'
  from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') o
  where o->>'order_id' = (select id::text from address_orders where label = 'addressed')),
  'The dispatcher sees the authorized address and the paid order keeps its test label and state');
select is((select o->'delivery_address'
  from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') o
  where o->>'order_id' = (select id::text from address_orders where label = 'legacy')), 'null'::jsonb,
  'A dispatcher receives a null address for an older paid order');
do $$
declare
  v_order_id uuid := (select id from address_orders where label = 'addressed');
begin
  perform * from public.advance_order_fulfillment_v1(v_order_id, 'assign_rider', gen_random_uuid(),
    '15000000-0000-4000-8000-000000000006');
  perform * from public.advance_order_fulfillment_v1(v_order_id, 'dispatch', gen_random_uuid());
end;
$$;

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000006';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select ok((select count(*) = 1 and bool_and(o->'delivery_address' =
    (select result->'delivery_address' from address_holds where label = 'addressed')
    and o->'allowed_actions' = '["deliver"]'::jsonb)
  from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') o),
  'The assigned rider sees the exact address and retains the usual delivery action');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000007';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders', '[]'::jsonb,
  'An active rider assigned elsewhere cannot see the order or address');
reset role;

update zooget_private.hub_staff_memberships set active = false
where user_id = '15000000-0000-4000-8000-000000000006' and role = 'rider';
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000006', 'picker', true);
set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000006';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
set local role authenticated;
select ok((select count(*) = 2 and bool_and(o->'delivery_address' = 'null'::jsonb)
  from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') o),
  'A former assigned rider with picker access cannot see the address');
reset role;

select is((select available_units from zooget_private.hub_catalog
  where product_id = '25000000-0000-4000-8000-000000000001'), 8,
  'The addressed Razorpay order and the legacy test order deduct stock once each');

select * from finish();
rollback;
