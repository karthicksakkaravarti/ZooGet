begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(38);

create function pg_temp.reassignment_user(n integer)
returns uuid language sql immutable as $$
  select ('19000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;

create function pg_temp.reassignment_order(n integer)
returns uuid language sql immutable as $$
  select ('29000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;

create function pg_temp.reassignment_request(n integer)
returns uuid language sql immutable as $$
  select ('39000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;

create function pg_temp.reassign(n integer, previous integer, replacement integer, request integer, reason text)
returns jsonb language sql as $$
  select public.reassign_staging_delivery_v1(pg_temp.reassignment_order(n), pg_temp.reassignment_user(previous),
    pg_temp.reassignment_user(replacement), pg_temp.reassignment_request(request), reason)
$$;

create function pg_temp.reassignment_queue(p_order_id uuid)
returns jsonb language sql as $$
  select entry from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') entry
  where entry->>'order_id' = p_order_id::text
$$;

select ok(has_function_privilege('authenticated', 'public.reassign_staging_delivery_v1(uuid,uuid,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reassign_staging_delivery_v1(uuid,uuid,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.reassign_staging_delivery_v1(uuid,uuid,uuid,uuid,text)', 'EXECUTE'),
  'Only authenticated callers can request reassignment');
select ok((select relrowsecurity from pg_class where oid = 'zooget_private.delivery_reassignment_requests'::regclass)
  and not has_table_privilege('authenticated', 'zooget_private.delivery_reassignment_requests', 'SELECT')
  and not has_table_privilege('authenticated', 'zooget_private.delivery_reassignment_requests', 'INSERT')
  and not has_table_privilege('service_role', 'zooget_private.delivery_reassignment_requests', 'UPDATE')
  and not has_table_privilege('service_role', 'zooget_private.delivery_reassignment_requests', 'DELETE'),
  'Reassignment audit has RLS and no direct caller access');

with fixture_users as (
  insert into auth.users (id) select pg_temp.reassignment_user(n) from generate_series(1, 10) n
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('reassignment-other-hub', 'ramanathapuram', 'Other hub', 'மற்றவை');

insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name)
values
  ('ramanathapuram-city-center', pg_temp.reassignment_user(1), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.reassignment_user(2), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.reassignment_user(3), 'rider', true, 'Original rider'),
  ('ramanathapuram-city-center', pg_temp.reassignment_user(4), 'rider', true, 'Replacement rider'),
  ('reassignment-other-hub', pg_temp.reassignment_user(5), 'rider', true, 'Other hub rider'),
  ('ramanathapuram-city-center', pg_temp.reassignment_user(6), 'rider', false, 'Departed rider'),
  ('reassignment-other-hub', pg_temp.reassignment_user(7), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.reassignment_user(10), 'dispatcher', false, null);

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('49000000-0000-4000-8000-000000000001', 'reassignment-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '49000000-0000-4000-8000-000000000001', 2500, 20, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('59000000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  '49000000-0000-4000-8000-000000000001', 'REASSIGNMENT-RECALL', 'Synthetic supplier', 20, pg_temp.reassignment_user(1));

create temporary table reassignment_fixtures as
with cases (n, mode, hub, status, rider_n) as (
  values
    (1, 'sandbox', 'ramanathapuram-city-center', 'out_for_delivery', 3),
    (2, 'test', 'ramanathapuram-city-center', 'out_for_delivery', 6),
    (3, 'live', 'ramanathapuram-city-center', 'out_for_delivery', 3),
    (4, 'unconfirmed', 'ramanathapuram-city-center', 'out_for_delivery', 3),
    (5, 'test', 'ramanathapuram-city-center', 'delivered', 3),
    (6, 'test', 'ramanathapuram-city-center', 'out_for_delivery', 3),
    (7, 'test', 'ramanathapuram-city-center', 'out_for_delivery', 3),
    (8, 'test', 'reassignment-other-hub', 'out_for_delivery', 3),
    (9, 'test', 'ramanathapuram-city-center', 'packed', 3)
)
select c.*, ('69000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid as reservation_id,
  pg_temp.reassignment_order(n) as order_id,
  case when n = 7 then '[{"product_id":"49000000-0000-4000-8000-000000000001","quantity":1}]'::jsonb
    else '[]'::jsonb end as items
from cases c;

insert into zooget_private.checkout_reservations
  (id, user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at, released_at)
select f.reservation_id, pg_temp.reassignment_user(8), f.hub, gen_random_uuid(), 9.5, 78.5, 2500, f.items,
  now() - interval '20 minutes', now() - interval '10 minutes', now() - interval '15 minutes'
from reassignment_fixtures f;
insert into zooget_private.checkout_delivery_addresses (reservation_id, address_line, landmark)
select f.reservation_id, 'Fixture Address', 'Fixture Landmark' from reassignment_fixtures f;
insert into zooget_private.checkout_reservation_items (reservation_id, product_id, quantity)
select f.reservation_id, '49000000-0000-4000-8000-000000000001', 1 from reassignment_fixtures f where f.n = 7;

insert into zooget_private.checkout_payments
  (reservation_id, receipt, amount_paise, provider_order_id, razorpay_test)
select f.reservation_id, 'ZG-Reassignment-' || f.n, 2500,
  case when f.mode = 'sandbox' then 'sandbox_order_' || replace(f.reservation_id::text, '-', '')
    else 'order_Reassignment' || f.n end,
  f.mode in ('test', 'unconfirmed')
from reassignment_fixtures f;
insert into zooget_private.checkout_captures
  (provider_payment_id, reservation_id, amount_paise, currency, disposition)
select case when f.mode = 'sandbox' then 'sandbox_payment_' || replace(f.reservation_id::text, '-', '')
    else 'pay_Reassignment' || f.n end, f.reservation_id, 2500, 'INR',
  case when f.mode = 'unconfirmed' then 'refund_required' else 'confirmed' end
from reassignment_fixtures f;
insert into zooget_private.checkout_orders
  (id, reservation_id, hub_slug, subtotal_paise, items, created_at, status, rider_id, fulfillment_updated_at)
select f.order_id, f.reservation_id, f.hub, 2500, f.items, now() - interval '15 minutes', f.status,
  pg_temp.reassignment_user(f.rider_n), now() - interval '5 minutes'
from reassignment_fixtures f;
insert into zooget_private.order_delivery_challenges (order_id, pin, failed_attempts, window_started_at)
select f.order_id, '112233', 5, now() - interval '1 minute'
from reassignment_fixtures f where f.status = 'out_for_delivery' and f.n <> 6;

insert into zooget_private.product_recalls (lot_id, reason, opened_by, quarantined_units)
values ('59000000-0000-4000-8000-000000000001', 'Synthetic recall', pg_temp.reassignment_user(1), 1);

create temporary table reassignment_results (label text primary key, value jsonb not null);
grant select, insert on reassignment_results to authenticated;

create function pg_temp.reassignment_unchanged_data()
returns jsonb language sql stable as $$
  select jsonb_build_object(
    'payments', (select jsonb_agg(to_jsonb(p) order by p.reservation_id) from zooget_private.checkout_payments p),
    'captures', (select jsonb_agg(to_jsonb(c) order by c.provider_payment_id) from zooget_private.checkout_captures c),
    'addresses', (select jsonb_agg(to_jsonb(a) order by a.reservation_id) from zooget_private.checkout_delivery_addresses a),
    'stock', (select jsonb_agg(to_jsonb(c) order by c.hub_slug, c.product_id) from zooget_private.hub_catalog c),
    'reservations', (select jsonb_agg(to_jsonb(r) order by r.id) from zooget_private.checkout_reservations r)
  )
$$;

insert into reassignment_results values ('immutable data', pg_temp.reassignment_unchanged_data());

set local role anon;
select throws_ok($$select pg_temp.reassign(1,3,4,1,'Partner unavailable')$$,
  '42501', 'permission denied for function reassign_staging_delivery_v1', 'Anonymous callers cannot reassign a delivery');
reset role;
set local role authenticated;
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000008';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select pg_temp.reassign(1,3,4,1,'Partner unavailable')$$,
  'P0001', 'forbidden', 'The order owner cannot reassign the delivery');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select pg_temp.reassign(1,3,4,1,'Partner unavailable')$$,
  'P0001', 'forbidden', 'An admin without dispatcher membership cannot reassign');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000010';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select pg_temp.reassign(1,3,4,1,'Partner unavailable')$$,
  'P0001', 'forbidden', 'An inactive dispatcher cannot reassign');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000007';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select pg_temp.reassign(1,3,4,1,'Partner unavailable')$$,
  'P0001', 'forbidden', 'Other hub dispatcher cannot reassign a city-center order');
select throws_ok($$select pg_temp.reassign(8,3,5,1,'Partner unavailable')$$,
  'P0001', 'forbidden', 'This staging transition is unavailable at another hub');
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select throws_ok($$select pg_temp.reassign(3,3,4,1,'Partner unavailable')$$,
  'P0001', 'forbidden', 'Live order is outside the staging transition');
select throws_ok($$select pg_temp.reassign(4,3,4,1,'Partner unavailable')$$,
  'P0001', 'forbidden', 'Test payment without confirmed capture evidence is rejected');
select throws_ok($$select pg_temp.reassign(1,3,3,1,'Partner unavailable')$$,
  'P0001', 'invalid_rider', 'Reassignment requires a different rider');
select throws_ok($$select pg_temp.reassign(1,3,5,1,'Partner unavailable')$$,
  'P0001', 'invalid_rider', 'Replacement rider must belong to the same hub');
select throws_ok($$select pg_temp.reassign(1,3,6,1,'Partner unavailable')$$,
  'P0001', 'invalid_rider', 'Inactive replacement rider is rejected');
select throws_ok($$select pg_temp.reassign(1,3,4,1,E'Partner\nunavailable')$$,
  'P0001', 'invalid_request', 'Control characters are rejected in the audit reason');
select throws_ok($$select pg_temp.reassign(1,3,4,1,'  no  ')$$,
  'P0001', 'invalid_request', 'The reason has a trimmed minimum length');
select throws_ok($$select pg_temp.reassign(1,3,4,1,repeat('x',161))$$,
  'P0001', 'invalid_request', 'The reason has a maximum length');
select throws_ok($$select pg_temp.reassign(5,3,4,1,'Partner unavailable')$$,
  'P0001', 'stale_transition', 'A fresh request on a delivered order is rejected');
select throws_ok($$select pg_temp.reassign(6,3,4,1,'Partner unavailable')$$,
  'P0001', 'stale_transition', 'A missing challenge prevents reassignment');
select throws_ok($$select pg_temp.reassign(7,3,4,1,'Partner unavailable')$$,
  'P0001', 'product_recall_hold', 'A recalled order cannot be reassigned');
select throws_ok($$select pg_temp.reassign(9,3,4,1,'Partner unavailable')$$,
  'P0001', 'stale_transition', 'An order still packed uses the normal dispatch flow');

insert into reassignment_results values ('initial', pg_temp.reassign(1,3,4,1,'  Partner unavailable  '));
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000008';
insert into reassignment_results values ('PIN before retry', to_jsonb(public.get_order_delivery_pin_v1(pg_temp.reassignment_order(1))));
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.reassign(1,3,4,1,'Partner unavailable'),
  (select value from reassignment_results where label = 'initial'), 'An identical normalized retry replays its original response');
select throws_ok($$select pg_temp.reassign(1,3,4,1,'Different reason')$$,
  'P0001', 'request_conflict', 'Different reason on same request key is rejected');
select throws_ok($$select pg_temp.reassign(1,3,6,1,'Partner unavailable')$$,
  'P0001', 'request_conflict', 'Different target on same request key is rejected');
select throws_ok($$select pg_temp.reassign(1,3,4,2,'Partner unavailable')$$,
  'P0001', 'stale_transition', 'A distinct request with old rider expectation is rejected');
select is(pg_temp.reassign(2,6,4,1,'Previous rider inactive')->>'rider_id', pg_temp.reassignment_user(4)::text,
  'A confirmed Test Mode delivery can be reassigned from a deactivated partner');
reset role;

select is((select value from reassignment_results where label = 'initial'), (
  select jsonb_build_object('order_id', o.id, 'status', o.status, 'updated_at', o.fulfillment_updated_at, 'rider_id', o.rider_id)
  from zooget_private.checkout_orders o where o.id = pg_temp.reassignment_order(1)
    and o.status = 'out_for_delivery' and o.fulfillment_updated_at > o.created_at + interval '10 minutes'
), 'The response is exactly the four delivery fields and leaves the order out for delivery');
select ok((select c.pin ~ '^[0-9]{6}$' and c.pin <> '112233' and c.failed_attempts = 0 and c.window_started_at is null
  and c.pin = (select value #>> '{}' from reassignment_results where label = 'PIN before retry')
  from zooget_private.order_delivery_challenges c where c.order_id = pg_temp.reassignment_order(1)),
  'Reassignment rotates the PIN once and resets the lockout');
select ok((select count(*) = 2 from zooget_private.delivery_reassignment_requests)
  and (select r.previous_rider_id = pg_temp.reassignment_user(3) and r.new_rider_id = pg_temp.reassignment_user(4)
    and r.actor_id = pg_temp.reassignment_user(2) and r.reason = 'Partner unavailable'
    from zooget_private.delivery_reassignment_requests r where r.order_id = pg_temp.reassignment_order(1)),
  'Only successful distinct transitions append an audit row, with a trimmed reason and assignment evidence');
select ok((select o.rider_id = pg_temp.reassignment_user(3) and c.pin = '112233' and c.failed_attempts = 5
    from zooget_private.checkout_orders o join zooget_private.order_delivery_challenges c on c.order_id = o.id
    where o.id = pg_temp.reassignment_order(7))
  and (select o.rider_id = pg_temp.reassignment_user(3) from zooget_private.checkout_orders o
    where o.id = pg_temp.reassignment_order(6)),
  'Recall and missing challenge failures preserve the assignment and existing challenge');
select is(pg_temp.reassignment_unchanged_data(), (select value from reassignment_results where label = 'immutable data'),
  'Reassignment leaves addresses, coordinates, stock, holds, and payment evidence intact');

set local role authenticated;
set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000008';
insert into reassignment_results values ('new PIN', to_jsonb(public.get_order_delivery_pin_v1(pg_temp.reassignment_order(1))));
select isnt((select value #>> '{}' from reassignment_results where label = 'new PIN'), '112233',
  'The customer reads the rotated PIN from the existing native API');

set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000003';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.reassignment_queue(pg_temp.reassignment_order(1)), null, 'Prior rider no longer sees the assignment');
select throws_ok($$select * from public.advance_order_fulfillment_v1(pg_temp.reassignment_order(1), 'deliver',
  pg_temp.reassignment_request(20), null, (select value #>> '{}' from reassignment_results where label = 'new PIN'))$$,
  'P0001', 'forbidden', 'Prior rider cannot complete handoff even with the new PIN');

set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000004';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.reassignment_queue(pg_temp.reassignment_order(1))->'delivery_address',
  '{"address_line":"Fixture Address","landmark":"Fixture Landmark"}'::jsonb, 'Replacement receives the existing drop-off');
select is((select error_code from public.advance_order_fulfillment_v1(pg_temp.reassignment_order(1), 'deliver',
  pg_temp.reassignment_request(21), null, '112233')), 'pin_invalid', 'Replacement cannot use the retired PIN');
select is((select status from public.advance_order_fulfillment_v1(pg_temp.reassignment_order(1), 'deliver',
  pg_temp.reassignment_request(22), null, (select value #>> '{}' from reassignment_results where label = 'new PIN'))),
  'delivered', 'Replacement can complete handoff with the rotated PIN');

set local request.jwt.claim.sub = '19000000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.reassign(1,3,4,1,'Partner unavailable'), (select value from reassignment_results where label = 'initial'),
  'Retry after delivery returns the original response without changing the terminal order');
reset role;
select ok(not exists (select 1 from zooget_private.order_delivery_challenges c where c.order_id = pg_temp.reassignment_order(1))
  and (select status = 'delivered' from zooget_private.checkout_orders o where o.id = pg_temp.reassignment_order(1)),
  'Terminal replay does not revive the PIN or change the delivered status');

select * from finish();
rollback;
