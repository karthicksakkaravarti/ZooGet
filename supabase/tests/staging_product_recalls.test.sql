begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(61);

select ok((select bool_and(has_function_privilege('authenticated', signature, 'EXECUTE')
  and not has_function_privilege('anon', signature, 'EXECUTE')
  and not has_function_privilege('service_role', signature, 'EXECUTE'))
  from (values ('public.hub_recall_lots_v1(text)'), ('public.hub_recall_orders_v1(uuid,integer)'),
    ('public.receive_inventory_lot_v1(text,uuid,text,text,integer)'), ('public.start_product_recall_v1(uuid,text)'),
    ('public.confirm_picked_lot_v1(uuid,uuid,text)')) f(signature)), 'Recall and receipt RPCs require an authenticated caller');
select ok((select bool_and(relrowsecurity) from pg_class where oid in ('zooget_private.inventory_lots'::regclass,
    'zooget_private.order_inventory_lots'::regclass, 'zooget_private.product_recalls'::regclass))
  and not has_table_privilege('authenticated', 'zooget_private.product_recalls', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.order_inventory_lots', 'UPDATE')
  and not has_function_privilege('authenticated', 'zooget_private.admin_save_product_v1(text,jsonb)', 'EXECUTE'),
  'The evidence and original catalog write cannot be accessed directly');

create function pg_temp.recall_user(n integer)
returns uuid language sql immutable as $$
  select ('1a000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;

create function pg_temp.recall_product()
returns uuid language sql immutable as $$
  select '2a000000-0000-4000-8000-000000000001'::uuid
$$;

with fixture_users as (
  insert into auth.users (id) select pg_temp.recall_user(n) from generate_series(1, 12) as s(n)
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;
insert into zooget_private.staging_checkout_testers (user_id)
select pg_temp.recall_user(n) from generate_series(4, 10) as s(n);
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name)
values
  ('ramanathapuram-city-center', pg_temp.recall_user(1), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.recall_user(2), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.recall_user(2), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.recall_user(3), 'rider', true, 'Recall QA rider');
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.recall_product(), 'recall-qa-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', pg_temp.recall_product(), 2500, 1, true);

create temporary table recall_orders (fixture text primary key, order_id uuid not null, reservation_id uuid not null);
create temporary table recall_lots (label text primary key, id uuid not null);
create temporary table recall_cases (label text primary key, id uuid not null);
create temporary table recall_holds (label text primary key, id uuid not null);
create temporary table recall_pins (pin text);
grant select on recall_orders, recall_holds to authenticated;
grant select, insert on recall_lots, recall_cases, recall_pins to authenticated;

create function pg_temp.make_recall_hold(n integer)
returns uuid language plpgsql as $$
declare
  v_result uuid;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.recall_user(n)::text, true);
  select r.reservation_id into strict v_result from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.recall_product(), 'quantity', 1)),
    gen_random_uuid(), '20 Main Road', 'Clock tower') r;
  return v_result;
end;
$$;

create function pg_temp.make_recall_order(p_label text, n integer)
returns void language plpgsql as $$
declare
  v_hold uuid := pg_temp.make_recall_hold(n);
begin
  insert into recall_orders select p_label, o.order_id, v_hold
  from public.place_staging_test_order_v1(pg_temp.recall_user(n), v_hold) o;
end;
$$;

create function pg_temp.recall_action(p_label text, p_action text, p_rider uuid default null, p_pin text default null)
returns text language sql as $$
  select f.status from recall_orders o
  cross join lateral public.advance_order_fulfillment_v1(o.order_id, p_action, gen_random_uuid(), p_rider, p_pin) f
  where o.fixture = p_label
$$;

create function pg_temp.recall_receive(p_code text, p_units integer default 1, p_supplier text default 'Supply QA')
returns jsonb language sql as $$
  select to_jsonb(l) from public.receive_inventory_lot_v1(
    'ramanathapuram-city-center', pg_temp.recall_product(), p_code, p_supplier, p_units) l
$$;

create function pg_temp.recall_edit(p_units integer, p_enabled boolean, p_price integer default 2500)
returns jsonb language sql as $$
  select public.admin_save_product_v1('ramanathapuram-city-center', item ||
    jsonb_build_object('available_units', p_units, 'enabled', p_enabled, 'price_paise', p_price))
  from jsonb_array_elements(public.admin_catalog_v1('ramanathapuram-city-center')) item
  where item->>'id' = pg_temp.recall_product()::text
$$;

create function pg_temp.recall_queue(p_label text)
returns jsonb language sql as $$
  select r from recall_orders o
  cross join jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') r
  where o.fixture = p_label and r->>'order_id' = o.order_id::text
$$;

create function pg_temp.verify_recall_pick(p_label text, p_code text)
returns boolean language sql as $$
  select public.confirm_picked_lot_v1(o.order_id, pg_temp.recall_product(), p_code)
  from recall_orders o where o.fixture = p_label
$$;

create function pg_temp.open_recall(p_lot text, p_reason text default 'QA recall only')
returns jsonb language sql as $$
  select to_jsonb(r) from recall_lots l
  cross join lateral public.start_product_recall_v1(l.id, p_reason) r where l.label = p_lot
$$;

create function pg_temp.recall_list(p_lot text, p_offset integer default 0)
returns jsonb language sql as $$
  select public.hub_recall_orders_v1(c.id, p_offset) from recall_cases c where c.label = p_lot
$$;

select pg_temp.make_recall_order('Legacy', 4);
set local role authenticated;
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.recall_receive('Lot-A')$$, 'P0001', 'lot_not_eligible',
  'Cannot receive onto an SKU that still has sales enabled');
select is(pg_temp.recall_edit(0, false)->>'enabled', 'false', 'Admin disables the exhausted ordinary SKU');
select throws_ok($$select pg_temp.recall_receive('Lot-A')$$, 'P0001', 'lot_not_eligible',
  'Cannot attach a lot to an existing nonterminal untraced order');
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.recall_queue('Legacy')->'trace_lots', '[]'::jsonb, 'Legacy order keeps its untraced inventory');
select is(pg_temp.recall_action('Legacy', 'start_picking'), 'picking', 'Ordinary picking continues');
select is(pg_temp.recall_action('Legacy', 'pack'), 'packed', 'Ordinary packing does not require a lot');
reset role;
-- A historical order carries no physical lot evidence. It remains unverified after the new receipt.
update zooget_private.checkout_orders o set status = 'delivered', rider_id = pg_temp.recall_user(3)
from recall_orders f where f.fixture = 'Legacy' and o.id = f.order_id;

set local role authenticated;
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000002';
select throws_ok($$select pg_temp.recall_receive('Lot-A')$$, 'P0001', 'forbidden',
  'Picker cannot receive inventory');
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.recall_receive('bad code')$$, 'P0001', 'invalid_request',
  'Lot code must be a valid physical label');
insert into recall_lots values ('A', (pg_temp.recall_receive(' Lot-A ')->>'lot_id')::uuid);
select ok((select l.lot_code = 'Lot-A' and l.storefront_enabled and l.available_units = 1
  from public.hub_recall_lots_v1('ramanathapuram-city-center') l where l.lot_id = (select id from recall_lots where label = 'A')),
  'Receipt preserves case and makes exactly the received batch available');
select is((pg_temp.recall_receive('Lot-A')->>'lot_id')::uuid, (select id from recall_lots where label = 'A'),
  'Exact receipt retry returns the original lot');
select throws_ok($$select pg_temp.recall_receive('Lot-A', 2)$$, 'P0001', 'request_conflict',
  'Same receipt cannot change units');
select throws_ok($$select pg_temp.recall_edit(2, true)$$, 'P0001', 'lot_not_eligible',
  'Generic catalog edit cannot increase a managed SKU');
select throws_ok($$select pg_temp.recall_edit(0, true)$$, 'P0001', 'lot_not_eligible',
  'Generic catalog edit cannot decrease a managed SKU');
select is(pg_temp.recall_edit(1, true, 2600)->>'price_paise', '2600', 'Price edits stay available while retaining the lot count');
select is(pg_temp.recall_edit(1, true)->>'price_paise', '2500', 'Price edits preserve the existing revision behavior');

reset role;
select pg_temp.make_recall_order('Control', 5);
set local role authenticated;
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.recall_action('Control', 'start_picking'), 'picking', 'Tracked order can enter Picking');
select ok(pg_temp.recall_queue('Control')->'trace_lots' = jsonb_build_array(jsonb_build_object(
    'product_id', pg_temp.recall_product(), 'lot_code', 'Lot-A', 'quantity', 1, 'pick_verified', false))
  and pg_temp.recall_queue('Control')->'allowed_actions' = '[]'::jsonb, 'Picker queue exposes the expected unverified batch and hides Pack');
select throws_ok($$select pg_temp.recall_action('Control','pack')$$, 'P0001', 'lot_confirmation_required',
  'Original fulfillment API also blocks Pack until physical verification');
select throws_ok($$select pg_temp.verify_recall_pick('Control','LOT-A')$$, 'P0001', 'lot_mismatch',
  'Picker must match the physical label case exactly');
select ok(pg_temp.verify_recall_pick('Control', ' Lot-A '), 'Picker confirms the matching batch');
select ok(pg_temp.verify_recall_pick('Control', 'Lot-A'), 'Exact physical confirmation can be retried');
select is(pg_temp.recall_action('Control', 'pack'), 'packed', 'Pack resumes after physical verification');
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000001';
select is(pg_temp.recall_edit(0, false)->>'enabled', 'false', 'Admin can disable an exhausted active lot');
select throws_ok($$select pg_temp.recall_edit(0, true)$$, 'P0001', 'lot_not_eligible',
  'Generic catalog cannot re-enable disabled managed inventory');
select throws_ok($$select pg_temp.recall_receive('Lot-B',7)$$, 'P0001', 'lot_not_eligible',
  'An undelivered order prevents premature batch rotation');
reset role;
update zooget_private.checkout_orders o set status = 'delivered', rider_id = pg_temp.recall_user(3)
from recall_orders f where f.fixture = 'Control' and o.id = f.order_id;
set local role authenticated;
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000001';
insert into recall_lots values ('B', (pg_temp.recall_receive('Lot-B',7)->>'lot_id')::uuid);
select ok((select not l.active and not l.storefront_enabled and l.available_units = 0
  from public.hub_recall_lots_v1('ramanathapuram-city-center') l where l.lot_id = (select id from recall_lots where label = 'A')),
  'Valid rotation retains the old immutable lot evidence');
select is((pg_temp.recall_receive('Lot-A')->>'active')::boolean, false, 'Old receipt replay never rotates active stock back');

reset role;
select pg_temp.make_recall_order('Outbound', 6);
select pg_temp.make_recall_order('Picking', 7);
select pg_temp.make_recall_order('Cancel', 8);
insert into recall_holds values ('Pending', pg_temp.make_recall_hold(9)), ('Unprepared', pg_temp.make_recall_hold(10)),
  ('Live', pg_temp.make_recall_hold(12));
select status from public.staging_razorpay_checkout_attempt_v1(pg_temp.recall_user(9),
  (select id from recall_holds where label = 'Pending'), true);
select status from public.bind_checkout_payment_v1(pg_temp.recall_user(9),
  (select id from recall_holds where label = 'Pending'), 'order_RecallPending', 2500, 'INR');
select status from public.prepare_checkout_payment_v1(pg_temp.recall_user(12), (select id from recall_holds where label = 'Live'));
select status from public.bind_checkout_payment_v1(pg_temp.recall_user(12),
  (select id from recall_holds where label = 'Live'), 'order_RecallLive', 2500, 'INR');
select ok((select p.status = 'refund_required' and p.order_id is null
  from public.record_checkout_capture_v1('order_RecallLive','pay_RecallLive',2500,'INR') p),
  'Canonical live capture cannot allocate a managed staging lot');

set local role authenticated;
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.recall_action('Outbound','start_picking'), 'picking', 'Second lot order can start normally');
select ok(pg_temp.verify_recall_pick('Outbound','Lot-B'), 'Picked order records the second physical lot');
select is(pg_temp.recall_action('Outbound','pack'), 'packed', 'Verified second batch order packs');
select is(pg_temp.recall_action('Outbound','assign_rider',pg_temp.recall_user(3)), 'packed', 'Packed order accepts an assigned rider');
select is(pg_temp.recall_action('Outbound','dispatch'), 'out_for_delivery', 'Assigned order is out for delivery before recall');
select is(pg_temp.recall_action('Picking','start_picking'), 'picking', 'Another affected order remains picking');
select throws_ok($$select pg_temp.open_recall('B')$$, 'P0001', 'forbidden', 'Picker cannot open a recall');
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000006';
insert into recall_pins select public.get_order_delivery_pin_v1((select order_id from recall_orders where fixture = 'Outbound'));
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000001';
insert into recall_cases values ('B', (pg_temp.open_recall('B')->>'recall_id')::uuid);
select ok((select not l.storefront_enabled and l.active and l.available_units = 4 and l.quarantined_units = 4
  from public.hub_recall_lots_v1('ramanathapuram-city-center') l where l.lot_id = (select id from recall_lots where label = 'B')),
  'Recall stops selling and preserves the exact quarantined inventory balance');
select is((pg_temp.open_recall('B')->>'recall_id')::uuid, (select id from recall_cases where label = 'B'),
  'Exact recall retry returns the original case');
select throws_ok($$select pg_temp.open_recall('B','Different reason')$$, 'P0001', 'request_conflict',
  'Recall retry cannot change the reason');
select throws_ok($$select pg_temp.recall_edit(4,true)$$, 'P0001', 'product_recall_hold',
  'Even the latest catalog revision cannot re-enable a recalled SKU');
select throws_ok($$select pg_temp.recall_receive('Lot-C',3)$$, 'P0001', 'product_recall_hold',
  'Cannot receive another lot while the product recall is open');
select ok((pg_temp.recall_list('B')->>'total_count')::integer = 3
  and (pg_temp.recall_list('B')->>'unverified_count')::integer = 1
  and (select count(*) from jsonb_array_elements(pg_temp.recall_list('B')->'orders') r where (r->>'pick_verified')::boolean) = 1
  and not (pg_temp.recall_list('B')->'orders' @> jsonb_build_array(jsonb_build_object('order_id',
    (select order_id from recall_orders where fixture = 'Control')))),
  'Exact batch orders distinguish physical picks, exclude the prior lot, and report older untraced orders separately');
select ok(pg_temp.recall_list('B',25)->'orders' = '[]'::jsonb
  and (pg_temp.recall_list('B',25)->>'total_count')::integer = 3, 'Pagination retains the full affected count');
select throws_ok($$select pg_temp.recall_list('B',-1)$$, 'P0001', 'invalid_request',
  'Negative offsets are invalid');

set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select ok(pg_temp.recall_queue('Picking')->'recall_hold' = 'true'::jsonb
  and pg_temp.recall_queue('Picking')->'allowed_actions' = '[]'::jsonb,
  'A recalled picking order has no advancing actions in the staff queue');
select throws_ok($$select pg_temp.verify_recall_pick('Picking','Lot-B')$$, 'P0001', 'product_recall_hold',
  'Picker cannot newly confirm a quarantined batch');
select throws_ok($$select pg_temp.recall_action('Picking','pack')$$, 'P0001', 'product_recall_hold',
  'Original Pack RPC cannot advance a recalled order');
select throws_ok($$select pg_temp.recall_list('B')$$, 'P0001', 'forbidden',
  'Picker cannot read the admin order evidence');
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000003';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select ok(pg_temp.recall_queue('Outbound')->'recall_hold' = 'true'::jsonb
  and pg_temp.recall_queue('Outbound')->'trace_lots' = '[]'::jsonb
  and pg_temp.recall_queue('Outbound')->'allowed_actions' = '[]'::jsonb,
  'Rider sees the stop without administrative batch details');
select throws_ok($$select pg_temp.recall_action('Outbound','deliver',null,(select pin from recall_pins))$$, 'P0001',
  'product_recall_hold','Original Delivery RPC rejects a recalled order');

reset role;
select throws_ok($$select * from public.staging_razorpay_checkout_attempt_v1(pg_temp.recall_user(10),
  (select id from recall_holds where label = 'Unprepared'),true)$$, 'P0001', 'reservation_expired',
  'Existing hold cannot start a new checkout after recall');
select throws_ok($$select * from public.staging_razorpay_checkout_attempt_v1(pg_temp.recall_user(9),
  (select id from recall_holds where label = 'Pending'),true)$$, 'P0001', 'reservation_expired',
  'Retry of a pending payment cannot re-open provider checkout after recall');
select ok((select p.status = 'refund_required' and p.order_id is null
  from public.record_staging_razorpay_capture_v1('order_RecallPending','pay_RecallPending',2500,'INR') p),
  'A real Test Mode capture racing recall is retained for refund without creating an order');
select is((select status from public.staging_razorpay_checkout_attempt_v1(pg_temp.recall_user(9),
  (select id from recall_holds where label = 'Pending'),false)), 'refund_required',
  'The buyer can still read the captured attempt status');
select is((select refund_status from public.staging_order_cancellation_v1(pg_temp.recall_user(8),
  (select order_id from recall_orders where fixture = 'Cancel'),true)), 'not_required',
  'Pre-pick cancellation restores sandbox units without removing the quarantine');
select ok((select not c.enabled and c.available_units = 5 from zooget_private.hub_catalog c
  where c.hub_slug = 'ramanathapuram-city-center' and c.product_id = pg_temp.recall_product())
  and not exists (select 1 from public.storefront_catalog_v1('ramanathapuram-city-center') p
    where p.id = pg_temp.recall_product()::text), 'Restored physical units stay quarantined and invisible for sale');
select ok((select o.status = 'out_for_delivery' and o.subtotal_paise = 2500 and o.items = rv.items
  from recall_orders f join zooget_private.checkout_orders o on o.id = f.order_id
  join zooget_private.checkout_reservations rv on rv.id = f.reservation_id where f.fixture = 'Outbound'),
  'Recall keeps the existing order and payment snapshot intact');

set local role authenticated;
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000011';
select throws_ok($$select pg_temp.recall_list('B')$$, 'P0001', 'forbidden', 'Customer cannot read other affected orders');
select throws_ok($$select * from public.hub_recall_lots_v1('ramanathapuram-city-center')$$, 'P0001',
  'forbidden', 'Customer cannot read recall inventory');
set local request.jwt.claim.sub = '1a000000-0000-4000-8000-000000000001';
insert into recall_cases values ('A', (pg_temp.open_recall('A')->>'recall_id')::uuid);
select ok(pg_temp.open_recall('A')->'quarantined_units' = '0'::jsonb
  and (pg_temp.recall_list('A')->>'total_count')::integer = 1
  and pg_temp.recall_list('A')->'orders' @> jsonb_build_array(jsonb_build_object('order_id',
    (select order_id from recall_orders where fixture = 'Control'), 'pick_verified', true)),
  'An old-lot recall finds its delivered order without inventing stock or attributing the replacement lot');

select * from finish();
rollback;
