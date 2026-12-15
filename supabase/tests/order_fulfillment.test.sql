begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(44);

select ok(
  (select bool_and(has_function_privilege('authenticated', f.signature, 'EXECUTE')
    and not has_function_privilege('anon', f.signature, 'EXECUTE')
    and not has_function_privilege('service_role', f.signature, 'EXECUTE'))
    from (values ('public.customer_orders_v2()'), ('public.hub_fulfillment_v1(text)'),
      ('public.advance_order_fulfillment_v1(uuid,text,uuid,uuid,text)'),
      ('public.get_order_delivery_pin_v1(uuid)')) as f(signature)),
  'Only authenticated client sessions can call fulfillment RPCs'
);
select ok(
  (select count(*) = 3 from pg_class where relnamespace = 'zooget_private'::regnamespace
    and relname in ('hub_staff_memberships', 'order_delivery_challenges', 'order_fulfillment_requests') and relrowsecurity)
  and not has_schema_privilege('authenticated', 'zooget_private', 'USAGE'),
  'Role assignments, delivery secrets, and action records are private and protected by RLS'
);
select is_empty($$select * from zooget_private.hub_staff_memberships$$, 'No hub staff access is seeded');

with fixture_users as (
  insert into auth.users (id)
  select ('10000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid from generate_series(1, 10) as s(i)
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta, enabled)
values ('fulfillment-other-hub', 'ramanathapuram', 'Other', 'மற்றவை', true);
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('20000000-0000-4000-8000-000000000001', 'fulfillment-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '20000000-0000-4000-8000-000000000001', 4500, 3, true);

create temporary table fulfillment_cases (label text primary key, order_id uuid not null);
create temporary table fulfillment_results (label text primary key, result jsonb);
grant select on fulfillment_cases to authenticated;
grant insert on fulfillment_results to authenticated;

insert into zooget_private.staging_checkout_testers (user_id)
values ('10000000-0000-4000-8000-000000000001');

create function pg_temp.fulfillment_test_order(p_user uuid, p_label text)
returns uuid
language plpgsql
as $$
declare
  v_reservation_id uuid;
  v_order_id uuid;
begin
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  select r.reservation_id into strict v_reservation_id from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid()) as r;
  if p_label = 'main' then
    select o.order_id into strict v_order_id from public.place_staging_test_order_v1(p_user, v_reservation_id) as o;
    return v_order_id;
  end if;
  perform * from public.prepare_checkout_payment_v1(p_user, v_reservation_id);
  perform * from public.bind_checkout_payment_v1(p_user, v_reservation_id, 'order_' || p_label, 4500, 'INR');
  select p.order_id into strict v_order_id from public.record_checkout_capture_v1(
    'order_' || p_label, 'pay_' || p_label, 4500, 'INR') as p;
  return v_order_id;
end;
$$;

insert into fulfillment_cases values
  ('main', pg_temp.fulfillment_test_order('10000000-0000-4000-8000-000000000001', 'main')),
  ('same_hub', pg_temp.fulfillment_test_order('10000000-0000-4000-8000-000000000002', 'same_hub')),
  ('other_hub', pg_temp.fulfillment_test_order('10000000-0000-4000-8000-000000000003', 'other_hub'));
update zooget_private.checkout_orders set hub_slug = 'fulfillment-other-hub'
where id = (select order_id from fulfillment_cases where label = 'other_hub');

insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name)
values
  ('ramanathapuram-city-center', '10000000-0000-4000-8000-000000000004', 'picker', true, null),
  ('ramanathapuram-city-center', '10000000-0000-4000-8000-000000000005', 'dispatcher', true, null),
  ('ramanathapuram-city-center', '10000000-0000-4000-8000-000000000006', 'rider', true, 'Assigned rider'),
  ('ramanathapuram-city-center', '10000000-0000-4000-8000-000000000007', 'rider', true, 'Second rider'),
  ('ramanathapuram-city-center', '10000000-0000-4000-8000-000000000008', 'rider', false, 'Inactive rider'),
  ('fulfillment-other-hub', '10000000-0000-4000-8000-000000000009', 'rider', true, 'Other hub rider'),
  ('ramanathapuram-city-center', '10000000-0000-4000-8000-000000000010', 'picker', true, null),
  ('ramanathapuram-city-center', '10000000-0000-4000-8000-000000000010', 'rider', true, 'Picker and rider');

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is((select status from public.customer_orders_v2()), 'confirmed', 'A newly confirmed order starts at confirmed');
select is(public.get_order_delivery_pin_v1((select order_id from fulfillment_cases where label = 'main')), null::text,
  'A delivery PIN is unavailable before dispatch');
select throws_ok($$select public.hub_fulfillment_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'A customer cannot read the hub operations queue');

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000010';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(public.hub_fulfillment_v1('ramanathapuram-city-center')->'roles', '["picker","rider"]'::jsonb,
  'A staff member can hold both roles at the same hub');

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000004';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select public.hub_fulfillment_v1('fulfillment-other-hub')$$,
  'P0001', 'forbidden', 'A picker cannot inspect a different hub');

set local role authenticated;
insert into fulfillment_results values ('picker_view', public.hub_fulfillment_v1('ramanathapuram-city-center'));
reset role;
select ok(
  (select result->'roles' = '["picker"]'::jsonb and result->'riders' = '[]'::jsonb
    and jsonb_array_length(result->'orders') = 2 and result->'orders'->0->'latitude' = 'null'::jsonb
    and result->'orders'->0->'longitude' = 'null'::jsonb and result->'orders'->0->'allowed_actions' = '["start_picking"]'::jsonb
   from fulfillment_results where label = 'picker_view'),
  'Picker sees active orders at the assigned hub without coordinates or rider roster'
);
select ok(
  (select count(*) = 2 and bool_and(
    o.data->'is_test_order' = to_jsonb(c.label = 'main'))
   from fulfillment_results as f
   cross join lateral jsonb_array_elements(f.result->'orders') as o(data)
   join fulfillment_cases as c on c.order_id::text = o.data->>'order_id'
   where f.label = 'picker_view'),
  'The hub queue marks orders created by the no-charge checkout only'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'other_hub'), 'start_picking', gen_random_uuid())$$,
  'P0001', 'forbidden', 'A picker cannot change an order at another hub'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'pack', gen_random_uuid())$$,
  'P0001', 'stale_transition', 'A picker cannot skip directly from confirmed to packed'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'dispatch', gen_random_uuid())$$,
  'P0001', 'forbidden', 'A picker cannot dispatch'
);

set local role authenticated;
insert into fulfillment_results (label, result)
select 'started', to_jsonb(a) from public.advance_order_fulfillment_v1(
  (select order_id from fulfillment_cases where label = 'main'), 'start_picking', '30000000-0000-4000-8000-000000000001'
) as a;
reset role;
select is((select result->>'status' from fulfillment_results where label = 'started'), 'picking', 'Picker starts picking');
select is(
  (select to_jsonb(a) from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'),
    'start_picking', '30000000-0000-4000-8000-000000000001') as a),
  (select result from fulfillment_results where label = 'started'), 'A duplicate start request returns the original result'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'pack', '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'request_conflict', 'A request identifier is immutable after an action succeeds'
);
select is(
  (select status from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'pack', gen_random_uuid())),
  'packed', 'Picker can pack a picking order'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000005';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
insert into fulfillment_results values ('dispatcher_view', public.hub_fulfillment_v1('ramanathapuram-city-center'));
select ok(
  (select jsonb_array_length(result->'riders') = 3 and result->'roles' = '["dispatcher"]'::jsonb
    and not (result->'riders' @> '[{"name":"Inactive rider"}]'::jsonb)
    and not (result->'riders' @> '[{"name":"Other hub rider"}]'::jsonb)
    and result->'orders'->0->>'latitude' = '9.5'
   from fulfillment_results where label = 'dispatcher_view'),
  'Dispatcher sees order coordinates and the active riders at that hub only'
);
select is(
  (select result->'orders'->0->'rider_name' from fulfillment_results where label = 'dispatcher_view'),
  'null'::jsonb, 'Unassigned orders have no rider name'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'dispatch', gen_random_uuid())$$,
  'P0001', 'invalid_rider', 'Dispatch requires a currently assigned active rider'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'assign_rider', gen_random_uuid(), '10000000-0000-4000-8000-000000000009')$$,
  'P0001', 'invalid_rider', 'An active rider from another hub cannot be assigned'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'assign_rider', gen_random_uuid(), '10000000-0000-4000-8000-000000000008')$$,
  'P0001', 'invalid_rider', 'An inactive rider cannot be assigned'
);
select is(
  (select rider_id from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'),
    'assign_rider', '30000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000006')),
  '10000000-0000-4000-8000-000000000006'::uuid, 'Dispatcher can assign an active same-hub rider to a packed order'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'assign_rider', '30000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000007')$$,
  'P0001', 'request_conflict', 'A replay cannot replace the original rider assignment'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000006';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
insert into fulfillment_results values ('rider_view', public.hub_fulfillment_v1('ramanathapuram-city-center'));
select ok(
  (select result->'riders' = '[]'::jsonb and jsonb_array_length(result->'orders') = 1
    and result->'orders'->0->>'latitude' = '9.5'
    and result->'orders'->0->>'order_id' = (select order_id::text from fulfillment_cases where label = 'main')
   from fulfillment_results where label = 'rider_view'),
  'A rider sees only assigned orders and only their assigned coordinates'
);
set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000007';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders', '[]'::jsonb,
  'A different rider sees no assigned order');

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000005';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
update zooget_private.hub_staff_memberships set active = false where user_id = '10000000-0000-4000-8000-000000000006';
select is(
  (select o.data->>'rider_name'
   from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') as o(data)
   where o.data->>'order_id' = (select order_id::text from fulfillment_cases where label = 'main')),
  'Assigned rider', 'The dispatcher sees the assigned name even if the rider is inactive'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'dispatch', gen_random_uuid())$$,
  'P0001', 'invalid_rider', 'A rider who becomes inactive blocks dispatch'
);
update zooget_private.hub_staff_memberships set active = true where user_id = '10000000-0000-4000-8000-000000000006';
insert into fulfillment_results (label, result)
select 'dispatched', to_jsonb(a) from public.advance_order_fulfillment_v1(
  (select order_id from fulfillment_cases where label = 'main'), 'dispatch', '30000000-0000-4000-8000-000000000003'
) as a;
select is((select result->>'status' from fulfillment_results where label = 'dispatched'), 'out_for_delivery',
  'Dispatcher moves the assigned order to out for delivery');
select ok(
  not exists (select 1 from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') as o(data)
    where o.data ? 'pin' or o.data ? 'delivery_pin')
  and public.get_order_delivery_pin_v1((select order_id from fulfillment_cases where label = 'main')) is null,
  'The authorized dispatcher has no delivery PIN access via either endpoint'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000001';
set local role authenticated;
insert into fulfillment_results values ('pin', to_jsonb(public.get_order_delivery_pin_v1((select order_id from fulfillment_cases where label = 'main'))));
reset role;
select ok((select (result #>> '{}') ~ '^[0-9]{6}$' from fulfillment_results where label = 'pin'),
  'Only the customer receives a six-digit PIN once the order is out for delivery');
select ok(
  (select status = 'out_for_delivery' from public.customer_orders_v2())
  and (select status = 'confirmed' from public.customer_orders_v1()),
  'Version two exposes live status while version one remains compatible with old clients'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000005';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(
  (select to_jsonb(a) from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'),
    'dispatch', '30000000-0000-4000-8000-000000000003') as a),
  (select result from fulfillment_results where label = 'dispatched'), 'Dispatch replay does not issue a new PIN'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000002';
select is(public.get_order_delivery_pin_v1((select order_id from fulfillment_cases where label = 'main')), null::text,
  'Another customer cannot read the delivery PIN');

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000007';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'deliver', gen_random_uuid(), null, '000000')$$,
  'P0001', 'forbidden', 'An unassigned rider cannot attempt delivery'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000006';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(
  (select error_code from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'),
    'deliver', '30000000-0000-4000-8000-000000000004', null, 'wrong')),
  'pin_invalid', 'The first incorrect PIN returns a committed failure result'
);
select ok(
  (select error_code = 'pin_invalid' from public.advance_order_fulfillment_v1(
    (select order_id from fulfillment_cases where label = 'main'), 'deliver', '30000000-0000-4000-8000-000000000004', null,
    (select result #>> '{}' from fulfillment_results where label = 'pin')))
  and (select failed_attempts = 1 from zooget_private.order_delivery_challenges),
  'PIN attempt replay does not perform validation again or consume another attempt'
);
do $$
declare
  v_order_id uuid := (select order_id from fulfillment_cases where label = 'main');
begin
  for i in 2..4 loop
    perform * from public.advance_order_fulfillment_v1(v_order_id, 'deliver', gen_random_uuid(), null, 'wrong');
  end loop;
end;
$$;
select is(
  (select error_code from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'),
    'deliver', gen_random_uuid(), null, 'wrong')), 'pin_locked', 'The fifth failure locks PIN submission for this window'
);
select ok(
  (select error_code = 'pin_locked' and status = 'out_for_delivery' from public.advance_order_fulfillment_v1(
    (select order_id from fulfillment_cases where label = 'main'), 'deliver', gen_random_uuid(), null,
    (select result #>> '{}' from fulfillment_results where label = 'pin')))
  and (select failed_attempts = 5 from zooget_private.order_delivery_challenges),
  'A correct PIN cannot bypass the temporary lock'
);

update zooget_private.order_delivery_challenges set window_started_at = clock_timestamp() - interval '16 minutes';
insert into fulfillment_results (label, result)
select 'delivered', to_jsonb(a) from public.advance_order_fulfillment_v1(
  (select order_id from fulfillment_cases where label = 'main'), 'deliver', '30000000-0000-4000-8000-000000000005', null,
  (select result #>> '{}' from fulfillment_results where label = 'pin')
) as a;
select ok((select result->>'status' = 'delivered' and result->>'error_code' is null from fulfillment_results where label = 'delivered'),
  'A correct PIN completes delivery after the lock window ends');
select is(
  (select to_jsonb(a) from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'),
    'deliver', '30000000-0000-4000-8000-000000000005', null, 'wrong') as a),
  (select result from fulfillment_results where label = 'delivered'), 'Delivery retries return the original completion'
);
select throws_ok(
  $$select * from public.advance_order_fulfillment_v1((select order_id from fulfillment_cases where label = 'main'), 'deliver', gen_random_uuid(), null, '000000')$$,
  'P0001', 'stale_transition', 'A fresh request cannot change a delivered order'
);
select ok(
  public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders' = '[]'::jsonb
  and not exists (select 1 from zooget_private.order_delivery_challenges),
  'Delivery removes the order from the active rider queue and deletes its PIN'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000001';
select ok(
  public.get_order_delivery_pin_v1((select order_id from fulfillment_cases where label = 'main')) is null
  and (select status = 'delivered' from public.customer_orders_v2()),
  'Customer history retains the completed order while the PIN is no longer available'
);

select * from finish();
rollback;
