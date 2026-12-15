begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok(bool_and(has_function_privilege('authenticated', signature, 'EXECUTE')
  and not has_function_privilege('anon', signature, 'EXECUTE')
  and not has_function_privilege('service_role', signature, 'EXECUTE')),
  'Only authenticated callers may use paid fulfillment and discrepancy RPCs')
from (values ('public.hub_pilot_fulfillment_v1(text)'), ('public.hub_pilot_stock_discrepancies_v1(text)'),
  ('public.report_pilot_stock_discrepancy_v1(uuid,uuid,integer,uuid)'),
  ('public.resolve_pilot_stock_discrepancy_v1(uuid)')) functions(signature);
select ok(not has_function_privilege('authenticated',
  'zooget_private.pilot_fulfillment_order_is_eligible(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated',
    'zooget_private.resolve_stock_discrepancy(uuid,boolean)', 'EXECUTE')
  and not has_table_privilege('authenticated', 'zooget_private.stock_discrepancies', 'UPDATE'),
  'Staff cannot bypass the RPC scope or write the private ledger directly');

create function pg_temp.stock_actor(n integer)
returns uuid language sql immutable as $$
  select ('f3600000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

create function pg_temp.stock_product(n integer)
returns uuid language sql immutable as $$
  select ('f3620000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

with fixture_users as (
  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.stock_actor(n), '919' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
  from generate_series(1, 8) n
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;

-- Preserve the assurance under test when binding the staff session.
create function pg_temp.bind_fulfillment_session() returns void language sql as $$
  select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
    jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
$$;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('pilot-stock-other-hub', 'ramanathapuram', 'Other hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.stock_actor(2), 'admin', true, 'Fixture admin'),
  ('ramanathapuram-city-center', pg_temp.stock_actor(3), 'picker', true, 'Fixture picker'),
  ('ramanathapuram-city-center', pg_temp.stock_actor(4), 'dispatcher', true, 'Fixture dispatcher'),
  ('ramanathapuram-city-center', pg_temp.stock_actor(5), 'rider', true, 'Fixture rider'),
  ('pilot-stock-other-hub', pg_temp.stock_actor(6), 'picker', true, 'Other picker'),
  ('ramanathapuram-city-center', pg_temp.stock_actor(7), 'picker', false, 'Inactive picker');
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('f3610000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled) values
  (pg_temp.stock_product(1), 'paid-stock-fixture-rice', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true),
  (pg_temp.stock_product(2), 'paid-stock-fixture-dal', 'Fixture dal', 'பருப்பு', '1 kg', 'pantry', true),
  (pg_temp.stock_product(3), 'legacy-stock-fixture-salt', 'Fixture salt', 'உப்பு', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled) values
  ('ramanathapuram-city-center', pg_temp.stock_product(1), 2800, 10, true),
  ('ramanathapuram-city-center', pg_temp.stock_product(2), 1900, 10, true),
  ('ramanathapuram-city-center', pg_temp.stock_product(3), 1000, 4, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values
  ('f3630000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
    pg_temp.stock_product(1), 'Stock-Fixture-Rice', 'Fixture supplier', 10, pg_temp.stock_actor(2)),
  ('f3630000-0000-4000-8000-000000000002', 'ramanathapuram-city-center',
    pg_temp.stock_product(2), 'Stock-Fixture-Dal', 'Fixture supplier', 10, pg_temp.stock_actor(2));

create temporary table paid_stock_orders (label text primary key, id uuid, reservation_id uuid);
create temporary table paid_stock_cases (label text primary key, id uuid);
grant select on paid_stock_orders, paid_stock_cases to authenticated;
grant insert on paid_stock_cases to authenticated;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')$$,
  'P0001', 'fulfillment_disabled', 'The paid queue refuses a staging request');
select throws_ok($$select * from public.hub_pilot_stock_discrepancies_v1('ramanathapuram-city-center')$$,
  'P0001', 'fulfillment_disabled', 'The paid ledger refuses a staging request');
select throws_ok($$select * from public.report_pilot_stock_discrepancy_v1(gen_random_uuid(), gen_random_uuid(), 1, gen_random_uuid())$$,
  'P0001', 'fulfillment_disabled', 'Paid shortage reporting cannot be enabled by its client');
select throws_ok($$select * from public.resolve_pilot_stock_discrepancy_v1(gen_random_uuid())$$,
  'P0001', 'fulfillment_disabled', 'Paid replacement refuses a staging request');
reset role;

update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 min', statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = 'f3610000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.stock_actor(n), statement_timestamp() - interval '1 hour', statement_timestamp() + interval '1 hour'
from (values (1), (8)) users(n);
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('f3640000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 500, 0, 25, 'Synthetic stock approval');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values
  ('f3640000-0000-4000-8000-000000000001', pg_temp.stock_product(1), 2800, 100, 0),
  ('f3640000-0000-4000-8000-000000000001', pg_temp.stock_product(2), 1900, 50, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = 'f3640000-0000-4000-8000-000000000001';


-- A synthetic non-pilot order verifies defense in depth if legacy data is imported.
do $$
declare
  v_reservation_id uuid;
  v_order_id uuid;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.stock_actor(1)::text, true);
  select r.reservation_id into strict v_reservation_id from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.stock_product(3), 'quantity', 1)),
    gen_random_uuid(), 'Fixture address', 'Fixture landmark') r;
  insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, provider_order_id)
  values (v_reservation_id, 'StockLegacyFixture', 1000, 'order_StockLegacy');
  insert into zooget_private.checkout_captures (provider_payment_id, reservation_id, amount_paise, currency, disposition)
  values ('pay_StockLegacy', v_reservation_id, 1000, 'INR', 'confirmed');
  insert into zooget_private.checkout_orders (reservation_id, hub_slug, subtotal_paise, items, created_at)
  select r.id, r.hub_slug, r.subtotal_paise, r.items, clock_timestamp()
  from zooget_private.checkout_reservations r where r.id = v_reservation_id
  returning id into strict v_order_id;
  update zooget_private.checkout_reservations set released_at = clock_timestamp() where id = v_reservation_id;
  insert into paid_stock_orders values ('Legacy', v_order_id, v_reservation_id);
end;
$$;

create function pg_temp.stock_paid_order(p_label text, p_items jsonb)
returns void language plpgsql as $$
declare
  v_reservation_id uuid;
  v_quote_id uuid;
  v_payable bigint;
  v_order_id uuid;
  v_provider_order text := 'order_Stock' || p_label;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.stock_actor(1)::text, true);
  select r.reservation_id into strict v_reservation_id from public.reserve_checkout_v2(9.5, 78.5,
    p_items, gen_random_uuid(), 'Private fixture address', 'Private landmark') r;
  v_quote_id := (public.customer_checkout_quote_v1(v_reservation_id)->>'quote_id')::uuid;
  v_payable := (public.accept_checkout_quote_v1(v_reservation_id, v_quote_id)->>'payable_paise')::bigint;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.stock_actor(1), v_reservation_id, v_quote_id, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(pg_temp.stock_actor(1), v_reservation_id, v_quote_id, v_provider_order);
  if public.pilot_receive_razorpay_capture_v1(v_provider_order, 'pay_Stock' || p_label, v_payable, 'INR') <> 'acknowledged' then
    raise exception 'Capture fixture failed';
  end if;
  select o.id into strict v_order_id from zooget_private.checkout_orders o where o.reservation_id = v_reservation_id;
  insert into paid_stock_orders values (p_label, v_order_id, v_reservation_id);
end;
$$;

do $$
declare
  v_hold_id uuid;
begin
  perform pg_temp.stock_paid_order('Replace',
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.stock_product(1), 'quantity', 2),
      jsonb_build_object('product_id', pg_temp.stock_product(2), 'quantity', 1)));
  perform pg_temp.stock_paid_order('Recalled',
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.stock_product(2), 'quantity', 1)));
  perform set_config('request.jwt.claim.sub', pg_temp.stock_actor(8)::text, true);
  select r.reservation_id into strict v_hold_id from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.stock_product(1), 'quantity', 7)),
    gen_random_uuid(), 'Other buyer address', 'Private landmark') r;
  insert into paid_stock_orders values ('OtherHold', null, v_hold_id);
end;
$$;

-- The paid checkout window is paused while staff work on existing orders.
update zooget_private.pilot_checkout_policy set intake_enabled = false;
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
update zooget_private.pilot_checkout_invites set revoked_at = statement_timestamp() where user_id = pg_temp.stock_actor(1);

create function pg_temp.stock_queue(p_label text)
returns jsonb language sql as $$
  select r from paid_stock_orders s
  cross join jsonb_array_elements(public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')->'orders') r
  where r->>'order_id' = s.id::text and s.label = p_label;
$$;

create function pg_temp.stock_transition(p_label text, p_action text)
returns text language sql as $$
  select f.status from paid_stock_orders s
  cross join lateral public.advance_order_fulfillment_v1(s.id, p_action, gen_random_uuid()) f
  where s.label = p_label;
$$;

create function pg_temp.stock_report(p_label text, p_product integer, p_units integer, p_request integer)
returns jsonb language sql as $$
  select to_jsonb(d) from paid_stock_orders s
  cross join lateral public.report_pilot_stock_discrepancy_v1(s.id, pg_temp.stock_product(p_product), p_units,
    ('f3650000-0000-4000-8000-' || lpad(p_request::text, 12, '0'))::uuid) d where s.label = p_label;
$$;

create function pg_temp.stock_resolve(p_label text)
returns jsonb language sql as $$
  select to_jsonb(d) from paid_stock_cases c
  cross join lateral public.resolve_pilot_stock_discrepancy_v1(c.id) d where c.label = p_label;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select is(jsonb_array_length(public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')->'orders'), 2,
  'Paid queue admits the two captured pilot orders and excludes the original non-pilot order');
select ok(pg_temp.stock_queue('Replace')->'is_paid_pilot_order' = 'true'::jsonb
  and pg_temp.stock_queue('Replace')->'is_test_order' = 'false'::jsonb
  and pg_temp.stock_queue('Replace')->'delivery_address' = 'null'::jsonb
  and pg_temp.stock_queue('Replace')->'latitude' = 'null'::jsonb,
  'The paid queue marks verified paid orders and retains picker address privacy');
select is(pg_temp.stock_queue('Replace')->'can_report_stock_discrepancy', 'false'::jsonb,
  'A confirmed order cannot report a shortage until picking begins');
select throws_ok($$select pg_temp.stock_report('Replace', 1, 2, 1)$$,
  'P0001', 'stale_transition', 'The correct picker cannot report before picking');
select throws_ok($$select pg_temp.stock_report('Legacy', 3, 1, 1)$$,
  'P0001', 'forbidden', 'The paid mutation refuses a capture with no accepted pilot quote');
select is(pg_temp.stock_transition('Replace', 'start_picking'), 'picking',
  'An active picker can start a paid order during an intake pause');
select is(pg_temp.stock_transition('Recalled', 'start_picking'), 'picking',
  'A second paid order can also enter picking');
select is(pg_temp.stock_queue('Replace')->'can_report_stock_discrepancy', 'true'::jsonb,
  'The verified paid order exposes the shortage control while picking');
select throws_ok($$select * from public.report_stock_discrepancy_v1(
    (select id from paid_stock_orders where label = 'Replace'), pg_temp.stock_product(1), 2, gen_random_uuid())$$,
  'P0001', 'fulfillment_disabled', 'The legacy reporting route cannot write a paid case');
select throws_ok($$select pg_temp.stock_report('Replace', 1, 3, 1)$$,
  'P0001', 'invalid_request', 'A reported count cannot exceed the captured order line quantity');
select throws_ok($$select pg_temp.stock_report('Replace', 3, 1, 1)$$,
  'P0001', 'invalid_request', 'A report cannot add a SKU absent from the accepted order');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(6)::text, true);
select throws_ok($$select pg_temp.stock_report('Replace', 1, 2, 1)$$,
  'P0001', 'forbidden', 'A picker at another hub cannot change paid fulfillment');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(7)::text, true);
select throws_ok($$select pg_temp.stock_report('Replace', 1, 2, 1)$$,
  'P0001', 'forbidden', 'An inactive picker cannot report a paid shortage');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(2)::text, true);
select throws_ok($$select pg_temp.stock_report('Replace', 1, 2, 1)$$,
  'P0001', 'forbidden', 'An admin without picker membership cannot report a shortage');

reset role;
-- Establish the prior physical check in the fixture so the report must clear it.
update zooget_private.order_inventory_lots set picked_at = statement_timestamp(), picked_by = pg_temp.stock_actor(3)
where order_id = (select id from paid_stock_orders where label = 'Replace');
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
insert into paid_stock_cases values
  ('Rice', (pg_temp.stock_report('Replace', 1, 2, 1)->>'case_id')::uuid),
  ('Dal', (pg_temp.stock_report('Recalled', 2, 1, 2)->>'case_id')::uuid);
select is((pg_temp.stock_report('Replace', 1, 2, 1)->>'case_id')::uuid,
  (select id from paid_stock_cases where label = 'Rice'), 'An exact shortage retry returns the existing paid case');
select throws_ok($$select pg_temp.stock_report('Replace', 1, 1, 1)$$,
  'P0001', 'request_conflict', 'The same request cannot change its missing count');
select throws_ok($$select pg_temp.stock_report('Replace', 1, 1, 5)$$,
  'P0001', 'discrepancy_already_reported', 'A fresh request cannot open a second case while an earlier case remains open');
select ok(pg_temp.stock_queue('Replace')->'stock_discrepancy' = 'true'::jsonb
  and pg_temp.stock_queue('Replace')->'allowed_actions' = '[]'::jsonb,
  'Opening a shortage removes Pack from the paid queue immediately');
select throws_ok($$select pg_temp.stock_transition('Replace', 'pack')$$,
  'P0001', 'stock_discrepancy_open', 'Pack cannot bypass the stock hold at the canonical transition');
select throws_ok($$select public.confirm_pilot_picked_lot_v1(
    (select id from paid_stock_orders where label = 'Replace'), pg_temp.stock_product(1), 'Stock-Fixture-Rice')$$,
  'P0001', 'stock_discrepancy_open', 'A picker cannot prematurely reverify an item while replacement remains open');
select ok(exists (select 1 from jsonb_array_elements(pg_temp.stock_queue('Replace')->'trace_lots') t
  where t->>'product_id' = pg_temp.stock_product(1)::text and t->'pick_verified' = 'false'::jsonb)
  and exists (select 1 from jsonb_array_elements(pg_temp.stock_queue('Replace')->'trace_lots') t
    where t->>'product_id' = pg_temp.stock_product(2)::text and t->'pick_verified' = 'true'::jsonb),
  'A shortage invalidates only the affected SKU’s previous lot check');
select throws_ok($$select pg_temp.stock_resolve('Rice')$$,
  'P0001', 'forbidden', 'The picker cannot spend replacement inventory');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(4)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select * from public.hub_pilot_stock_discrepancies_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Dispatch staff cannot read the private exception ledger');
select ok(pg_temp.stock_queue('Replace')->'stock_discrepancy' = 'true'::jsonb
  and pg_temp.stock_queue('Replace')->'trace_lots' = '[]'::jsonb,
  'Dispatch sees the hold without picker lot data');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(5)::text, true);
select pg_temp.bind_fulfillment_session();
select is(jsonb_array_length(public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')->'orders'), 0,
  'A rider cannot read orders assigned to others or still unassigned');

select set_config('request.jwt.claim.sub', pg_temp.stock_actor(2)::text, true);
select throws_ok($$select pg_temp.stock_resolve('Rice')$$,
  'P0001', 'insufficient_stock', 'Replacement cannot consume inventory held by another shopper');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(8)::text, true);
select ok(public.release_checkout_v1((select reservation_id from paid_stock_orders where label = 'OtherHold')),
  'The other shopper can release their hold during the pause');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(2)::text, true);

reset role;
update zooget_private.inventory_lots set retired_at = clock_timestamp() where product_id = pg_temp.stock_product(1);
set local role authenticated;
select throws_ok($$select pg_temp.stock_resolve('Rice')$$,
  'P0001', 'insufficient_stock', 'A retired captured lot cannot provide replacement stock');
reset role;
update zooget_private.inventory_lots set retired_at = null where product_id = pg_temp.stock_product(1);
update zooget_private.hub_catalog set enabled = false where product_id = pg_temp.stock_product(1);
set local role authenticated;
select throws_ok($$select pg_temp.stock_resolve('Rice')$$,
  'P0001', 'insufficient_stock', 'A disabled SKU cannot provide replacement stock');
reset role;
update zooget_private.hub_catalog set enabled = true where product_id = pg_temp.stock_product(1);
select is((select available_units from zooget_private.hub_catalog where product_id = pg_temp.stock_product(1)), 8,
  'Reports, failed replacements and released holds leave the available count unchanged');
set local role authenticated;
select is(pg_temp.stock_resolve('Rice')->>'status', 'resolved', 'The admin can allocate safe free units of the exact captured SKU');
select ok(pg_temp.stock_resolve('Rice')->>'stock_before_units' = '8'
  and pg_temp.stock_resolve('Rice')->>'stock_after_units' = '6',
  'Replacement replay returns the original allocation audit without spending twice');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.stock_transition('Replace', 'pack')$$,
  'P0001', 'lot_confirmation_required', 'Resolving the case still requires a physical check of the replacement');
select ok(public.confirm_pilot_picked_lot_v1((select id from paid_stock_orders where label = 'Replace'),
  pg_temp.stock_product(1), 'Stock-Fixture-Rice'), 'The picker verifies the resolved replacement against the original lot');
select is(pg_temp.stock_queue('Replace')->'allowed_actions', '["pack"]'::jsonb,
  'Pack is restored only after confirming the exact replacement lot');

insert into paid_stock_cases values ('RiceRepeat', (pg_temp.stock_report('Replace', 1, 1, 8)->>'case_id')::uuid);
select ok((select id from paid_stock_cases where label = 'RiceRepeat')
  <> (select id from paid_stock_cases where label = 'Rice'),
  'A second shortage on a verified replacement opens a distinct case');
select ok(pg_temp.stock_report('Replace', 1, 2, 1)->>'case_id' = (select id::text from paid_stock_cases where label = 'Rice')
  and pg_temp.stock_report('Replace', 1, 2, 1)->>'status' = 'resolved'
  and pg_temp.stock_report('Replace', 1, 1, 8)->>'case_id' = (select id::text from paid_stock_cases where label = 'RiceRepeat'),
  'Old and new report retries retain their original resolved and open cases');
select throws_ok($$select pg_temp.stock_report('Replace', 1, 1, 9)$$,
  'P0001', 'discrepancy_already_reported', 'The second case remains the sole open case for its SKU');
select ok(pg_temp.stock_queue('Replace')->'stock_discrepancy' = 'true'::jsonb
  and pg_temp.stock_queue('Replace')->'allowed_actions' = '[]'::jsonb
  and exists (select 1 from jsonb_array_elements(pg_temp.stock_queue('Replace')->'trace_lots') t
    where t->>'product_id' = pg_temp.stock_product(1)::text and t->'pick_verified' = 'false'::jsonb),
  'The newly reported shortage clears the replacement check and holds packing again');
select throws_ok($$select pg_temp.stock_transition('Replace', 'pack')$$,
  'P0001', 'stock_discrepancy_open', 'The prior replacement and check cannot bypass a new shortage');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(2)::text, true);
select ok(pg_temp.stock_resolve('RiceRepeat')->>'stock_before_units' = '6'
  and pg_temp.stock_resolve('RiceRepeat')->>'stock_after_units' = '5'
  and pg_temp.stock_resolve('Rice')->>'stock_before_units' = '8'
  and pg_temp.stock_resolve('Rice')->>'stock_after_units' = '6',
  'The new case allocates separately and the original replacement audit stays intact');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.stock_transition('Replace', 'pack')$$,
  'P0001', 'lot_confirmation_required', 'The second replacement needs a fresh physical confirmation');
select ok(public.confirm_pilot_picked_lot_v1((select id from paid_stock_orders where label = 'Replace'),
  pg_temp.stock_product(1), 'Stock-Fixture-Rice'), 'The picker checks the second replacement against the recorded lot');
select is(pg_temp.stock_queue('Replace')->'allowed_actions', '["pack"]'::jsonb,
  'Pack returns only after the second replacement is verified');

reset role;
-- Quarantine the second lot directly in the fixture to isolate the stock contract.
insert into zooget_private.product_recalls (lot_id, reason, opened_by, quarantined_units)
select lot_id, 'Synthetic quarantine', pg_temp.stock_actor(2), received_units
from zooget_private.inventory_lots where product_id = pg_temp.stock_product(2);
set local role authenticated;
select throws_ok($$select pg_temp.stock_report('Replace', 2, 1, 6)$$,
  'P0001', 'product_recall_hold', 'Reporting another line cannot bypass a recall of this order');
select set_config('request.jwt.claim.sub', pg_temp.stock_actor(2)::text, true);
select throws_ok($$select pg_temp.stock_resolve('Dal')$$,
  'P0001', 'insufficient_stock', 'Replacement cannot use recalled stock');
select ok(exists (
  select 1 from public.hub_pilot_stock_discrepancies_v1('ramanathapuram-city-center') d
  where d.case_id = (select id from paid_stock_cases where label = 'Dal') and d.status = 'open'
    and d.stock_before_units is null and d.stock_after_units is null
), 'A failed recall replacement preserves the case and stock hold');

reset role;
select is((select count(*) from zooget_private.pilot_order_cancellations), 0::bigint,
  'Paid shortage processing never creates a cancellation or refund');
select is((select count(*) from zooget_private.checkout_captures where disposition = 'confirmed'), 3::bigint,
  'Shortage and replacement leave all accepted captures intact');

select * from finish();
rollback;
