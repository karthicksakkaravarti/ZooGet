begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok((select bool_and(has_function_privilege('authenticated', signature, 'EXECUTE')
  and not has_function_privilege('anon', signature, 'EXECUTE')
  and not has_function_privilege('service_role', signature, 'EXECUTE'))
  from (values ('public.hub_pilot_recall_lots_v1(text)'),
    ('public.receive_pilot_inventory_lot_v1(text,uuid,text,text,integer)'),
    ('public.confirm_pilot_picked_lot_v1(uuid,uuid,text)'), ('public.start_pilot_product_recall_v1(uuid,text)'),
    ('public.hub_pilot_recall_orders_v1(uuid,integer)')) f(signature)),
  'Pilot lot routes require the authenticated staff role');
select ok(not has_function_privilege('authenticated', 'zooget_private.confirm_picked_lot(uuid,uuid,text,boolean)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'zooget_private.start_product_recall_v1(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'zooget_private.receive_inventory_lot_v1(text,uuid,text,text,integer)', 'EXECUTE'),
  'Staff cannot bypass the environment gates through private functions');
select ok(has_function_privilege('authenticated', 'public.reassign_pilot_delivery_v1(uuid,uuid,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reassign_pilot_delivery_v1(uuid,uuid,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.reassign_pilot_delivery_v1(uuid,uuid,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'zooget_private.reassign_delivery(uuid,uuid,uuid,uuid,text,boolean)', 'EXECUTE'),
  'Only authenticated callers can use the environment-gated replacement route');
select ok(has_function_privilege('authenticated', 'public.pilot_staff_mfa_status_v1(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.pilot_staff_mfa_status_v1(text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.pilot_staff_mfa_status_v1(text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'zooget_private.advance_order_fulfillment_v1(uuid,text,uuid,uuid,text)', 'EXECUTE'),
  'Only authenticated sessions may check staff verification, and the old transition is private');

create function pg_temp.paid_lot_actor(n integer)
returns uuid language sql immutable as $$
  select ('c3610000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;

create function pg_temp.paid_lot_product()
returns uuid language sql immutable as $$
  select 'c3611000-0000-4000-8000-000000000001'::uuid
$$;

with fixture_users as (
  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.paid_lot_actor(n), '916' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
  from generate_series(1, 7) n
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
values ('other-paid-lot-hub', 'ramanathapuram', 'Other lot hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.paid_lot_actor(2), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.paid_lot_actor(3), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.paid_lot_actor(3), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.paid_lot_actor(4), 'rider', true, 'QA lot rider'),
  ('ramanathapuram-city-center', pg_temp.paid_lot_actor(5), 'picker', false, null),
  ('ramanathapuram-city-center', pg_temp.paid_lot_actor(5), 'dispatcher', false, null),
  ('ramanathapuram-city-center', pg_temp.paid_lot_actor(5), 'rider', false, 'Inactive QA rider'),
  ('ramanathapuram-city-center', pg_temp.paid_lot_actor(7), 'rider', true, 'Other QA lot rider'),
  ('other-paid-lot-hub', pg_temp.paid_lot_actor(6), 'admin', true, null),
  ('other-paid-lot-hub', pg_temp.paid_lot_actor(6), 'picker', true, null),
  ('other-paid-lot-hub', pg_temp.paid_lot_actor(6), 'dispatcher', true, null),
  ('other-paid-lot-hub', pg_temp.paid_lot_actor(6), 'rider', true, 'Other hub QA rider');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select public.reassign_pilot_delivery_v1(gen_random_uuid(), pg_temp.paid_lot_actor(4),
  pg_temp.paid_lot_actor(7), gen_random_uuid(), 'Vehicle unavailable')$$,
  'P0001', 'fulfillment_disabled', 'An authenticated dispatcher cannot use the paid route in staging');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(2)::text, true);
select is(public.pilot_staff_mfa_status_v1('ramanathapuram-city-center'), 'not_required',
  'The undesignated staging auth flow has no second-factor requirement');
select is((select count(*) from public.hub_recall_lots_v1('ramanathapuram-city-center')), 0::bigint,
  'The existing lot list is available on staging');
select throws_ok($$select * from public.hub_pilot_recall_lots_v1('ramanathapuram-city-center')$$,
  'P0001', 'wrong_environment', 'Staging refuses the pilot lot list');
select throws_ok($$select * from public.receive_pilot_inventory_lot_v1(
  'ramanathapuram-city-center', pg_temp.paid_lot_product(), 'A-10', 'Fixture supply', 10)$$,
  'P0001', 'wrong_environment', 'Staging refuses pilot lot receipt');
select throws_ok($$select public.confirm_pilot_picked_lot_v1(gen_random_uuid(), pg_temp.paid_lot_product(), 'A-10')$$,
  'P0001', 'wrong_environment', 'Staging refuses pilot pick verification');
select throws_ok($$select * from public.start_pilot_product_recall_v1(gen_random_uuid(), 'Fixture recall')$$,
  'P0001', 'wrong_environment', 'Staging refuses pilot recall');
select throws_ok($$select public.hub_pilot_recall_orders_v1(gen_random_uuid())$$,
  'P0001', 'wrong_environment', 'Staging refuses the pilot recall list');
reset role;

do $$ begin perform zooget_private.designate_production_pilot(); end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(2)::text, true);
select is(public.pilot_staff_mfa_status_v1('ramanathapuram-city-center'), 'mfa_required',
  'The designated pilot requires MFA when the signed claims omit assurance');
set local request.jwt.claim.aal = 'aal2';
set local request.jwt.claims = '{"aal":"aal1","user_metadata":{"aal":"aal2"}}';
select ok(not public.admin_hub_access_v1('ramanathapuram-city-center'),
  'Only top-level verified assurance qualifies a hub admin');
select throws_ok($$select public.admin_catalog_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Single-factor admins cannot read the catalog workspace');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center', '{}'::jsonb)$$,
  '42501', 'mfa_required', 'Single-factor admins cannot save catalog data');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select public.hub_fulfillment_v1('ramanathapuram-city-center')$$,
  '42501', 'mfa_required', 'The legacy fulfillment queue enforces MFA for a picker and dispatcher');
select throws_ok($$select public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')$$,
  '42501', 'mfa_required', 'The paid fulfillment queue enforces the same assurance');
select throws_ok($$select * from public.advance_order_fulfillment_v1(gen_random_uuid(), 'dispatch', gen_random_uuid())$$,
  '42501', 'mfa_required', 'Dispatcher mutations require MFA before accessing an order');
select throws_ok($$select public.reassign_pilot_delivery_v1(gen_random_uuid(), pg_temp.paid_lot_actor(4),
  pg_temp.paid_lot_actor(7), gen_random_uuid(), 'Vehicle unavailable')$$,
  '42501', 'mfa_required', 'The alternate rider route also requires MFA');
select throws_ok($$select public.confirm_pilot_picked_lot_v1(gen_random_uuid(), pg_temp.paid_lot_product(), 'A-10')$$,
  '42501', 'mfa_required', 'Single-factor pickers cannot verify a lot');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(1)::text, true);
select throws_ok($$select public.pilot_staff_mfa_status_v1('ramanathapuram-city-center')$$,
  '42501', 'forbidden', 'A buyer cannot start the staff verification flow');
reset request.jwt.claim.aal;
set local request.jwt.claims = '{"aal":"aal2"}';
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(2)::text, true);
select is(public.pilot_staff_mfa_status_v1('ramanathapuram-city-center'), 'verified',
  'An active admin with verified assurance can open the workspace');
select ok(public.admin_hub_access_v1('ramanathapuram-city-center'), 'The admin retains the scoped catalog permission');
reset role;

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('c3612000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 min', statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = 'c3612000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
values (pg_temp.paid_lot_actor(1), statement_timestamp() - interval '1 hour', statement_timestamp() + interval '1 hour');
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.paid_lot_product(), 'paid-lot-fixture-rice', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', pg_temp.paid_lot_product(), 2800, 0, false);
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('c3613000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 500, 0, 25, 'Fixture paid lot pricing');
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('c3613000-0000-4000-8000-000000000001', pg_temp.paid_lot_product(), 2800, 100, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = 'c3613000-0000-4000-8000-000000000001';

create temporary table paid_lot_receipt (id uuid primary key, recall_id uuid);
create temporary table paid_lot_purchases (
  label text primary key, reservation_id uuid not null, amount bigint not null, order_id uuid
);
create temporary table paid_lot_handoff (label text primary key, pin text not null);
create temporary table paid_lot_replacement (label text primary key, value jsonb not null);
grant select, insert, update on paid_lot_receipt to authenticated;
grant select on paid_lot_purchases to authenticated;
grant select, insert on paid_lot_handoff to authenticated;
grant select, insert on paid_lot_replacement to authenticated;

create function pg_temp.receive_paid_lot(p_units integer default 10)
returns jsonb language sql as $$
  select to_jsonb(l) from public.receive_pilot_inventory_lot_v1(
    'ramanathapuram-city-center', pg_temp.paid_lot_product(), 'A-10', 'Fixture supply', p_units) l
$$;

create function pg_temp.paid_lot_action(
  p_label text, p_action text, p_rider uuid default null, p_pin text default null
)
returns text language sql as $$
  select f.status from paid_lot_purchases o
  cross join lateral public.advance_order_fulfillment_v1(o.order_id, p_action, gen_random_uuid(), p_rider, p_pin) f
  where o.label = p_label
$$;

create function pg_temp.replace_paid_lot_rider(
  p_label text, p_previous integer, p_replacement integer, p_reason text default 'Vehicle unavailable',
  p_request uuid default 'c3615000-0000-4000-8000-000000000001'
)
returns jsonb language sql as $$
  select public.reassign_pilot_delivery_v1(o.order_id, pg_temp.paid_lot_actor(p_previous),
    pg_temp.paid_lot_actor(p_replacement), p_request, p_reason)
  from paid_lot_purchases o where o.label = p_label
$$;

create function pg_temp.paid_lot_delivery_evidence(p_label text)
returns jsonb language sql stable as $$
  select jsonb_build_object(
    'order', to_jsonb(o) - 'rider_id' - 'fulfillment_updated_at',
    'reservation', to_jsonb(r),
    'address', to_jsonb(a),
    'quote', to_jsonb(q),
    'payment', to_jsonb(p),
    'captures', (select jsonb_agg(to_jsonb(c) order by c.provider_payment_id)
      from zooget_private.checkout_captures c where c.reservation_id = r.id),
    'capture_receipts', (select jsonb_agg(to_jsonb(c) order by c.provider_payment_id)
      from zooget_private.pilot_razorpay_capture_receipts c where c.reservation_id = r.id),
    'lots', (select jsonb_agg(to_jsonb(l) order by l.product_id)
      from zooget_private.order_inventory_lots l where l.order_id = o.id),
    'stock', (select to_jsonb(c) from zooget_private.hub_catalog c
      where c.hub_slug = o.hub_slug and c.product_id = pg_temp.paid_lot_product())
  )
  from paid_lot_purchases f join zooget_private.checkout_orders o on o.id = f.order_id
  join zooget_private.checkout_reservations r on r.id = o.reservation_id
  join zooget_private.checkout_delivery_addresses a on a.reservation_id = r.id
  join zooget_private.checkout_payments p on p.reservation_id = r.id
  join zooget_private.pilot_checkout_quotes q on q.quote_id = p.pilot_quote_id
  where f.label = p_label
$$;

create function pg_temp.confirm_paid_lot(p_label text, p_code text default 'A-10')
returns boolean language sql as $$
  select public.confirm_pilot_picked_lot_v1(o.order_id, pg_temp.paid_lot_product(), p_code)
  from paid_lot_purchases o where o.label = p_label
$$;

create function pg_temp.paid_lot_buyer_receipt(p_label text)
returns jsonb language sql as $$
  select public.customer_pilot_order_receipt_v1(order_id) from paid_lot_purchases where label = p_label
$$;

create function pg_temp.set_paid_lot_fixture_cutoff(p_cutoff date)
returns void language sql as $$
  update zooget_private.inventory_lots l
  set expiry_kind = case when p_cutoff is not null then 'expiry' end,
    printed_expiry = case when p_cutoff is not null
      then to_char((clock_timestamp() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD') end,
    sell_through_on = p_cutoff,
    date_evidence_reference = case when p_cutoff is not null then 'QA-PAID-442' end,
    date_verified_at = case when p_cutoff is not null then clock_timestamp() end,
    date_verified_by = case when p_cutoff is not null then pg_temp.paid_lot_actor(2) end
  where l.lot_id = (select id from paid_lot_receipt);
$$;

create function pg_temp.bind_paid_lot(p_label text)
returns void language plpgsql as $$
declare
  v_actor uuid := pg_temp.paid_lot_actor(1);
  v_reservation uuid;
  v_quote uuid;
  v_amount bigint;
begin
  perform set_config('request.jwt.claim.sub', v_actor::text, true);
  select r.reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.paid_lot_product(), 'quantity', 1)),
    gen_random_uuid(), 'Fixture private address', 'Fixture private landmark') r;
  v_quote := (public.customer_checkout_quote_v1(v_reservation)->>'quote_id')::uuid;
  v_amount := (public.accept_checkout_quote_v1(v_reservation, v_quote)->>'payable_paise')::bigint;
  perform 1 from public.pilot_checkout_payment_attempt_v1(v_actor, v_reservation, v_quote, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(v_actor, v_reservation, v_quote, 'order_PaidLot' || p_label);
  insert into paid_lot_purchases values (p_label, v_reservation, v_amount, null);
end;
$$;

create function pg_temp.capture_paid_lot(p_label text)
returns text language plpgsql as $$
declare
  v_purchase paid_lot_purchases%rowtype;
  v_state text;
begin
  select * into strict v_purchase from paid_lot_purchases where label = p_label;
  v_state := public.pilot_receive_razorpay_capture_v1(
    'order_PaidLot' || p_label, 'pay_PaidLot' || p_label, v_purchase.amount, 'INR');
  update paid_lot_purchases set order_id = (
    select o.id from zooget_private.checkout_orders o where o.reservation_id = v_purchase.reservation_id
  ) where label = p_label;
  return v_state;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(2)::text, true);
select throws_ok($$select * from public.hub_recall_lots_v1('ramanathapuram-city-center')$$,
  'P0001', 'wrong_environment', 'The staging lot list cannot be reused on the pilot');
select throws_ok($$select * from public.receive_inventory_lot_v1(
  'ramanathapuram-city-center', pg_temp.paid_lot_product(), 'A-10', 'Fixture supply', 10)$$,
  'P0001', 'wrong_environment', 'The staging receipt route cannot write pilot lots');
select throws_ok($$select * from public.start_product_recall_v1(gen_random_uuid(), 'Fixture recall')$$,
  'P0001', 'wrong_environment', 'The staging recall route cannot write a pilot recall');
select throws_ok($$select public.hub_recall_orders_v1(gen_random_uuid())$$,
  'P0001', 'wrong_environment', 'The staging recall list cannot read pilot orders');
select throws_ok($$select * from public.hub_pilot_recall_lots_v1('other-paid-lot-hub')$$,
  'P0001', 'forbidden', 'Pilot lot operations are scoped to Ramanathapuram city center');
insert into paid_lot_receipt (id) values ((pg_temp.receive_paid_lot()->>'lot_id')::uuid);
select is((pg_temp.receive_paid_lot()->>'lot_id')::uuid, (select id from paid_lot_receipt),
  'An exact receipt retry returns the same lot');
select throws_ok($$select pg_temp.receive_paid_lot(9)$$, 'P0001', 'request_conflict', 'A retry cannot change the receipt count');
select ok((select lot_code = 'A-10' and storefront_enabled and available_units = 10
  from public.hub_pilot_recall_lots_v1('ramanathapuram-city-center')),
  'The approved staff receipt publishes precisely the received stock');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select throws_ok($$select pg_temp.receive_paid_lot()$$, 'P0001', 'forbidden', 'A picker cannot receive inventory');
select throws_ok($$select * from public.start_pilot_product_recall_v1((select id from paid_lot_receipt), 'Fixture recall')$$,
  'P0001', 'forbidden', 'A picker cannot recall a product');
reset role;

do $$ begin perform pg_temp.bind_paid_lot('Delivered'); end $$;
select is(pg_temp.capture_paid_lot('Delivered'), 'acknowledged', 'A simulated verified capture creates the first paid order');
do $$ begin perform pg_temp.bind_paid_lot('Active'); end $$;
select is(pg_temp.capture_paid_lot('Active'), 'acknowledged', 'A second capture creates an order for recall while picking');
do $$ begin perform pg_temp.bind_paid_lot('Evidence'); end $$;
select is(pg_temp.capture_paid_lot('Evidence'), 'acknowledged', 'A third paid order proves verification checks its evidence');
do $$ begin perform pg_temp.bind_paid_lot('Late'); end $$;
select ok((select bool_and(t.lot_id = (select id from paid_lot_receipt) and t.quantity = 1 and t.picked_at is null)
  from zooget_private.order_inventory_lots t join paid_lot_purchases o on o.order_id = t.order_id),
  'Real checkout binds the active physical lot to the paid order items');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select is(pg_temp.paid_lot_action('Delivered', 'start_picking'), 'picking', 'Verified paid order can enter picking');
select throws_ok($$select pg_temp.paid_lot_action('Delivered', 'pack')$$, 'P0001', 'lot_confirmation_required',
  'A paid order cannot pack before verifying its physical lot');
select throws_ok($$select public.confirm_picked_lot_v1(
  (select order_id from paid_lot_purchases where label = 'Delivered'), pg_temp.paid_lot_product(), 'A-10')$$,
  'P0001', 'wrong_environment', 'The old confirmation route cannot bypass paid evidence');
select throws_ok($$select pg_temp.confirm_paid_lot('Delivered', 'a-10')$$, 'P0001', 'lot_mismatch',
  'The picker must match the case-sensitive physical batch label');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(5)::text, true);
select throws_ok($$select pg_temp.confirm_paid_lot('Delivered')$$, 'P0001', 'forbidden', 'Inactive pickers cannot verify');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(6)::text, true);
select throws_ok($$select pg_temp.confirm_paid_lot('Delivered')$$, 'P0001', 'forbidden', 'A picker from another hub cannot verify');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select ok(pg_temp.confirm_paid_lot('Delivered'), 'The city-center picker confirms the authoritative paid lot');
select is(pg_temp.paid_lot_action('Delivered', 'pack'), 'packed', 'The verified order can pack');
select ok(pg_temp.confirm_paid_lot('Delivered'), 'A retry after packing returns the recorded verification');
select is(pg_temp.paid_lot_action('Delivered', 'assign_rider', pg_temp.paid_lot_actor(4)), 'packed',
  'The dispatcher can assign the verified paid order');
select is(pg_temp.paid_lot_action('Delivered', 'dispatch'), 'out_for_delivery', 'The assigned paid order can dispatch');
reset role;
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', pg_temp.paid_lot_actor(4), 'dispatcher', true);
set local role authenticated;
set local request.jwt.claims = '{"aal":"aal1"}';
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(1)::text, true);
insert into paid_lot_handoff
select label, public.get_order_delivery_pin_v1(order_id) from paid_lot_purchases where label = 'Delivered';
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(7)::text, true);
select pg_temp.bind_fulfillment_session();
select is(public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')->'orders', '[]'::jsonb,
  'Another active rider receives neither the assigned paid order nor unassigned paid orders');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(4)::text, true);
select pg_temp.bind_fulfillment_session();
with queue as (
  select public.hub_pilot_fulfillment_v1('ramanathapuram-city-center') as payload
)
select ok(payload->'roles' = '["rider"]'::jsonb and payload->'riders' = '[]'::jsonb
  and jsonb_array_length(payload->'orders') = 1
  and payload->'orders'->0 @> jsonb_build_object(
    'order_id', (select order_id from paid_lot_purchases where label = 'Delivered'),
    'rider_id', pg_temp.paid_lot_actor(4), 'status', 'out_for_delivery',
    'is_paid_pilot_order', true, 'is_test_order', false, 'latitude', 9.5, 'longitude', 78.5,
    'delivery_address', jsonb_build_object('address_line', 'Fixture private address', 'landmark', 'Fixture private landmark'),
    'recall_hold', false)
  and payload->'orders'->0->'trace_lots' = '[]'::jsonb
  and payload->'orders'->0->'allowed_actions' = '["deliver"]'::jsonb
  and not (payload->'orders'->0 ?| array['pin', 'delivery_pin', 'access_token', 'provider_payment_id']),
  'A single-factor rider with dispatcher membership sees just the assigned paid order without elevated permissions')
from queue;
reset role;
delete from zooget_private.hub_staff_memberships
where hub_slug = 'ramanathapuram-city-center' and user_id = pg_temp.paid_lot_actor(4) and role = 'dispatcher';
set local request.jwt.claims = '{"aal":"aal2"}';

update zooget_private.pilot_checkout_policy set intake_enabled = false;
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
update zooget_private.pilot_checkout_invites set revoked_at = statement_timestamp();
update zooget_private.order_delivery_challenges set failed_attempts = 5, window_started_at = clock_timestamp()
where order_id = (select order_id from paid_lot_purchases where label = 'Delivered');
insert into paid_lot_replacement values ('evidence', pg_temp.paid_lot_delivery_evidence('Delivered'));

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(4)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 7)$$,
  'P0001', 'forbidden', 'A paid order rider cannot replace themselves');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(2)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 7)$$,
  'P0001', 'forbidden', 'A pilot admin needs dispatcher membership to replace a rider');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(5)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 7)$$,
  'P0001', 'forbidden', 'An inactive dispatcher cannot replace a rider');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(6)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 7)$$,
  'P0001', 'forbidden', 'A different hub dispatcher cannot replace a city-center rider');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select public.reassign_staging_delivery_v1(
  (select order_id from paid_lot_purchases where label = 'Delivered'), pg_temp.paid_lot_actor(4),
  pg_temp.paid_lot_actor(7), gen_random_uuid(), 'Vehicle unavailable')$$,
  'P0001', 'forbidden', 'The staging route rejects a verified paid pilot delivery');
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 4)$$,
  'P0001', 'invalid_rider', 'The replacement must be a different rider');
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 5)$$,
  'P0001', 'invalid_rider', 'The replacement rider must be active');
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 6)$$,
  'P0001', 'invalid_rider', 'The replacement rider must belong to the city-center hub');

insert into paid_lot_replacement values ('response',
  pg_temp.replace_paid_lot_rider('Delivered', 4, 7, '  Vehicle unavailable  '));
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(1)::text, true);
insert into paid_lot_handoff
select 'Delivered rotated', public.get_order_delivery_pin_v1(order_id) from paid_lot_purchases where label = 'Delivered';
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select is(pg_temp.replace_paid_lot_rider('Delivered', 4, 7),
  (select value from paid_lot_replacement where label = 'response'), 'An identical retry returns the original replacement');
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 7, 'Different reason')$$,
  'P0001', 'request_conflict', 'A reused replacement request rejects a different reason');
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 5)$$,
  'P0001', 'request_conflict', 'A reused replacement request rejects a different rider');
select throws_ok($$select pg_temp.replace_paid_lot_rider('Delivered', 4, 7, p_request => gen_random_uuid())$$,
  'P0001', 'stale_transition', 'A new request rejects a stale rider expectation');
reset role;

select is((select value from paid_lot_replacement where label = 'response'), (
  select jsonb_build_object('order_id', o.id, 'status', o.status, 'updated_at', o.fulfillment_updated_at, 'rider_id', o.rider_id)
  from zooget_private.checkout_orders o join paid_lot_purchases f on f.order_id = o.id
  where f.label = 'Delivered' and o.status = 'out_for_delivery' and o.rider_id = pg_temp.paid_lot_actor(7)
), 'The paused pilot replaces its assigned rider and returns only the four delivery fields');
select is(pg_temp.paid_lot_delivery_evidence('Delivered'), (select value from paid_lot_replacement where label = 'evidence'),
  'Replacement preserves paid quote, capture, stock, location, delivery address, and order status');
select ok((select c.pin ~ '^[0-9]{6}$' and c.pin <> (select pin from paid_lot_handoff where label = 'Delivered')
    and c.pin = (select pin from paid_lot_handoff where label = 'Delivered rotated')
    and c.failed_attempts = 0 and c.window_started_at is null
  from zooget_private.order_delivery_challenges c join paid_lot_purchases f on f.order_id = c.order_id
  where f.label = 'Delivered'), 'Replacement rotates the customer PIN once and clears the prior lockout');
select is((select count(*) from zooget_private.delivery_reassignment_requests), 1::bigint,
  'Only the committed replacement appends an audit record');
select ok((select actor_id = pg_temp.paid_lot_actor(3) and previous_rider_id = pg_temp.paid_lot_actor(4)
    and new_rider_id = pg_temp.paid_lot_actor(7) and reason = 'Vehicle unavailable'
  from zooget_private.delivery_reassignment_requests r join paid_lot_purchases f on f.order_id = r.order_id
  where f.label = 'Delivered'), 'The paid replacement records the dispatcher, both riders, and the trimmed reason');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(4)::text, true);
select pg_temp.bind_fulfillment_session();
select is(public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')->'orders', '[]'::jsonb,
  'The prior rider loses access to the reassigned route');
select throws_ok($$select pg_temp.paid_lot_action('Delivered', 'deliver', null,
  (select pin from paid_lot_handoff where label = 'Delivered rotated'))$$,
  'P0001', 'forbidden', 'The prior rider cannot complete delivery with the rotated PIN');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(7)::text, true);
set local request.jwt.claims = '{"aal":"aal1"}';
select pg_temp.bind_fulfillment_session();
select ok(public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')->'orders' @> jsonb_build_array(jsonb_build_object(
  'order_id', (select order_id from paid_lot_purchases where label = 'Delivered'),
  'rider_id', pg_temp.paid_lot_actor(7), 'status', 'out_for_delivery', 'allowed_actions', '["deliver"]'::jsonb,
  'latitude', 9.5, 'longitude', 78.5,
  'delivery_address', jsonb_build_object('address_line', 'Fixture private address', 'landmark', 'Fixture private landmark')
)), 'The replacement rider receives the existing delivery route and handoff action');
select is((select error_code from public.advance_order_fulfillment_v1(
  (select order_id from paid_lot_purchases where label = 'Delivered'), 'deliver', gen_random_uuid(), null,
  (select pin from paid_lot_handoff where label = 'Delivered'))), 'pin_invalid',
  'The replacement rider cannot complete delivery using the retired PIN');
insert into paid_lot_replacement values ('delivery_response', (select to_jsonb(f)
  from public.advance_order_fulfillment_v1((select order_id from paid_lot_purchases where label = 'Delivered'),
    'deliver', 'c3615000-0000-4000-8000-000000000002', null,
    (select pin from paid_lot_handoff where label = 'Delivered rotated')) f));
select is((select value->>'status' from paid_lot_replacement where label = 'delivery_response'), 'delivered',
  'The replacement rider confirms delivery with a single-factor rider session and the rotated customer PIN');

set local request.jwt.claims = '{"aal":"aal2"}';
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select is(pg_temp.replace_paid_lot_rider('Delivered', 4, 7),
  (select value from paid_lot_replacement where label = 'response'), 'A delivered order replays its committed replacement');
select is(pg_temp.paid_lot_action('Active', 'start_picking'), 'picking', 'The recall fixture reaches picking');
select is(pg_temp.paid_lot_action('Evidence', 'start_picking'), 'picking', 'The evidence fixture reaches picking');
reset role;
select ok((select o.status = 'delivered' and c.order_id is null
  from paid_lot_purchases f join zooget_private.checkout_orders o on o.id = f.order_id
  left join zooget_private.order_delivery_challenges c on c.order_id = o.id where f.label = 'Delivered'),
  'A terminal replacement retry keeps the order delivered and its PIN retired');

update zooget_private.order_inventory_lots set quantity = 2
where order_id = (select order_id from paid_lot_purchases where label = 'Evidence');
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select throws_ok($$select pg_temp.confirm_paid_lot('Evidence')$$, 'P0001', 'lot_not_eligible',
  'A mismatched trace quantity cannot verify the paid item');
reset role;
update zooget_private.order_inventory_lots set quantity = 1
where order_id = (select order_id from paid_lot_purchases where label = 'Evidence');
update zooget_private.checkout_reservations set items = jsonb_set(items, '{0,name_en}', '"Changed fixture item"')
where id = (select reservation_id from paid_lot_purchases where label = 'Evidence');
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select throws_ok($$select pg_temp.confirm_paid_lot('Evidence')$$, 'P0001', 'forbidden',
  'Changed reservation evidence cannot be used for lot verification');
reset role;
update zooget_private.checkout_reservations r set items = o.items
from zooget_private.checkout_orders o join paid_lot_purchases f on f.order_id = o.id
where f.label = 'Evidence' and r.id = o.reservation_id;

select is(public.pilot_receive_razorpay_capture_v1('order_PaidLotLate', 'pay_PaidLotReview', amount + 1, 'INR'),
  'needs_review', 'An amount mismatch creates review evidence without confirming payment')
from paid_lot_purchases where label = 'Late';
-- Simulate a stray fulfillment row on a bound quote whose payment is in review.
with stray_order as (
  insert into zooget_private.checkout_orders (reservation_id, hub_slug, subtotal_paise, items, created_at, status, rider_id)
  select r.id, r.hub_slug, r.subtotal_paise, r.items, clock_timestamp(), 'out_for_delivery', pg_temp.paid_lot_actor(4)
  from paid_lot_purchases f join zooget_private.checkout_reservations r on r.id = f.reservation_id where f.label = 'Late'
  returning id, reservation_id
)
insert into paid_lot_purchases (label, reservation_id, amount, order_id)
select 'Review', o.reservation_id, f.amount, o.id from stray_order o join paid_lot_purchases f
  on f.reservation_id = o.reservation_id and f.label = 'Late';
insert into zooget_private.order_delivery_challenges (order_id, pin)
select order_id, '456789' from paid_lot_purchases where label = 'Review';
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.replace_paid_lot_rider('Review', 4, 7)$$,
  'P0001', 'forbidden', 'A bound quote with a payment in review cannot be reassigned');
reset role;
delete from zooget_private.order_inventory_lots where order_id = (select order_id from paid_lot_purchases where label = 'Review');
delete from zooget_private.checkout_orders where id = (select order_id from paid_lot_purchases where label = 'Review');
delete from paid_lot_purchases where label = 'Review';

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select ok(pg_temp.confirm_paid_lot('Active'), 'Pausing intake and revoking the buyer invite preserves paid fulfillment');
select is((select status from public.report_pilot_stock_discrepancy_v1(
  (select order_id from paid_lot_purchases where label = 'Active'), pg_temp.paid_lot_product(), 1,
    'c3614000-0000-4000-8000-000000000001')), 'open', 'The picker records a shortage after an earlier lot check');
select throws_ok($$select pg_temp.confirm_paid_lot('Active')$$, 'P0001', 'stock_discrepancy_open',
  'A picker cannot bypass an open shortage by verifying a lot');
select is(pg_temp.paid_lot_buyer_receipt('Active'), null::jsonb, 'Staff cannot use the owner receipt to read a shortage');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(1)::text, true);
select is(pg_temp.paid_lot_buyer_receipt('Active')->>'fulfillment_notice', 'stock_review',
  'The original buyer sees an open shortage while intake and their invite are paused');
select ok(pg_temp.paid_lot_buyer_receipt('Active') @>
  '{"processed_refund_paise":0,"pending_refund_paise":0}'::jsonb
  and not (pg_temp.paid_lot_buyer_receipt('Active') ?| array['review_refund_paise', 'item_refunds']),
  'A fulfillment hold does not imply a refund');
reset role;
select pg_temp.set_paid_lot_fixture_cutoff((clock_timestamp() at time zone 'Asia/Kolkata')::date - 1);
set local role authenticated;
select is(pg_temp.paid_lot_buyer_receipt('Active')->>'fulfillment_notice', 'stock_review',
  'An open shortage continues to take notice priority over the date hold');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(2)::text, true);
select throws_ok($$select * from public.resolve_pilot_stock_discrepancy_v1(
  (select case_id from public.hub_pilot_stock_discrepancies_v1('ramanathapuram-city-center')
    where order_id = (select order_id from paid_lot_purchases where label = 'Active')))$$,
  'P0001', 'lot_date_hold', 'The paid shortage cannot deduct replacement units from the expired lot');
reset role;
select pg_temp.set_paid_lot_fixture_cutoff(null);
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(2)::text, true);
select is((select status from public.resolve_pilot_stock_discrepancy_v1(
  (select case_id from public.hub_pilot_stock_discrepancies_v1('ramanathapuram-city-center')
    where order_id = (select order_id from paid_lot_purchases where label = 'Active')))), 'resolved',
  'The admin resolves the held order with a valid replacement from the same active lot');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.paid_lot_action('Active', 'pack')$$, 'P0001', 'lot_confirmation_required',
  'Replacement stock requires a new physical lot check before packing');
select ok(pg_temp.confirm_paid_lot('Active'), 'The picker checks the replacement against the original lot');

select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(1)::text, true);
select is(pg_temp.paid_lot_buyer_receipt('Active')->>'fulfillment_notice', null,
  'The buyer shortage notice clears when the replacement is allocated');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select ok(pg_temp.confirm_paid_lot('Evidence'), 'The restored evidence can now verify');
select is(pg_temp.paid_lot_action('Evidence', 'pack'), 'packed', 'The verified evidence fixture can pack');
select is(pg_temp.paid_lot_action('Evidence', 'assign_rider', pg_temp.paid_lot_actor(4)), 'packed',
  'The evidence fixture receives a rider');
select is(pg_temp.paid_lot_action('Evidence', 'dispatch'), 'out_for_delivery',
  'The evidence fixture is dispatched ahead of the recall');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(1)::text, true);
insert into paid_lot_handoff
select label, public.get_order_delivery_pin_v1(order_id) from paid_lot_purchases where label = 'Evidence';
select ok((select pin from paid_lot_handoff where label = 'Evidence') ~ '^\d{6}$',
  'The buyer has a delivery PIN before a recall');

reset role;
select pg_temp.set_paid_lot_fixture_cutoff((clock_timestamp() at time zone 'Asia/Kolkata')::date - 1);
insert into paid_lot_replacement values ('before_date_hold_actions', pg_temp.paid_lot_delivery_evidence('Evidence'));
set local role authenticated;
select is(pg_temp.paid_lot_buyer_receipt('Evidence')->>'fulfillment_notice', 'lot_date_hold',
  'A verified paid order displays its traced cutoff hold in the owner receipt');
select is(public.get_order_delivery_pin_v1((select order_id from paid_lot_purchases where label = 'Evidence')),
  null::text, 'The paid order owner cannot reveal the PIN after cutoff');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.replace_paid_lot_rider('Evidence', 4, 7, p_request => gen_random_uuid())$$,
  'P0001', 'lot_date_hold', 'A cutoff prevents replacing the rider of a paid order');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(4)::text, true);
select pg_temp.bind_fulfillment_session();
select ok(public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')->'orders' @>
  jsonb_build_array(jsonb_build_object('order_id', (select order_id from paid_lot_purchases where label = 'Evidence'),
    'lot_date_hold', true, 'allowed_actions', '[]'::jsonb, 'is_paid_pilot_order', true)),
  'The paid rider queue keeps the held delivery visible without its handoff action');
select is((select error_code from public.advance_order_fulfillment_v1(
  (select order_id from paid_lot_purchases where label = 'Evidence'), 'deliver', gen_random_uuid(), null,
  (select pin from paid_lot_handoff where label = 'Evidence'))), 'lot_date_hold',
  'A captured paid order cannot complete handoff using the PIN obtained before the cutoff');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(7)::text, true);
select pg_temp.bind_fulfillment_session();
select is((select to_jsonb(f) from public.advance_order_fulfillment_v1(
  (select order_id from paid_lot_purchases where label = 'Delivered'), 'deliver', 'c3615000-0000-4000-8000-000000000002',
  null, (select pin from paid_lot_handoff where label = 'Delivered rotated')) f),
  (select value from paid_lot_replacement where label = 'delivery_response'),
  'The exact committed paid handoff still replays after its original lot cutoff');
reset role;
select is(pg_temp.paid_lot_delivery_evidence('Evidence'),
  (select value from paid_lot_replacement where label = 'before_date_hold_actions'),
  'Blocked fulfillment does not change the original paid quote, capture, order, trace, or stock');
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(2)::text, true);
update paid_lot_receipt f set recall_id = (
  select r.recall_id from public.start_pilot_product_recall_v1(f.id, 'Fixture recall') r
);
select ok((select not storefront_enabled and quarantined_units = 6 and recall_id = (select recall_id from paid_lot_receipt)
  from public.hub_pilot_recall_lots_v1('ramanathapuram-city-center')),
  'A paid-pilot recall pauses the SKU and retains the quarantined stock count');
select is((select r.recall_id from paid_lot_receipt f
  cross join lateral public.start_pilot_product_recall_v1(f.id, 'Fixture recall') r),
  (select recall_id from paid_lot_receipt), 'Recall retry returns the original audit case');
select throws_ok($$select * from public.start_pilot_product_recall_v1((select id from paid_lot_receipt), 'Changed recall')$$,
  'P0001', 'request_conflict', 'Recall reason cannot change on retry');
select ok(public.hub_pilot_recall_orders_v1((select recall_id from paid_lot_receipt)) @>
  jsonb_build_object('total_count', 3, 'unverified_count', 0, 'orders', jsonb_build_array(
    jsonb_build_object('order_id', (select order_id from paid_lot_purchases where label = 'Delivered'), 'status', 'delivered'),
    jsonb_build_object('order_id', (select order_id from paid_lot_purchases where label = 'Active'), 'status', 'picking'))),
  'Affected-order lookup includes previously delivered and still-held paid orders');
select is(jsonb_array_length(public.hub_pilot_recall_orders_v1((select recall_id from paid_lot_receipt), 3)->'orders'),
  0, 'The affected-order list honors its offset');
select ok(not (public.hub_pilot_recall_orders_v1((select recall_id from paid_lot_receipt))::text
  like '%Fixture private address%'), 'Recall summary excludes the delivery address');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(3)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select public.hub_pilot_recall_orders_v1((select recall_id from paid_lot_receipt))$$,
  'P0001', 'forbidden', 'Picker cannot access the admin recall case list');
select throws_ok($$select pg_temp.confirm_paid_lot('Active')$$, 'P0001', 'product_recall_hold',
  'Prior verification cannot bypass a later recall');
select throws_ok($$select pg_temp.paid_lot_action('Active', 'pack')$$, 'P0001', 'product_recall_hold',
  'The server prevents packing an affected order after recall');
select throws_ok($$select pg_temp.replace_paid_lot_rider('Evidence', 4, 7)$$,
  'P0001', 'product_recall_hold', 'A dispatched paid order stays with its existing rider during a recall hold');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(1)::text, true);
select is(pg_temp.paid_lot_buyer_receipt('Active')->>'fulfillment_notice', 'recall_hold',
  'An exact recalled lot creates a buyer-visible recall hold');
select is(pg_temp.paid_lot_buyer_receipt('Evidence')->>'fulfillment_notice', 'recall_hold',
  'A recall can reach a buyer whose order is out for delivery');
select is(public.get_order_delivery_pin_v1((select order_id from paid_lot_purchases where label = 'Evidence')),
  null::text, 'The owner no longer receives a PIN for the recall-held delivery');
select is(pg_temp.paid_lot_buyer_receipt('Delivered')->>'fulfillment_notice', 'recall_notice',
  'A previously delivered affected order shows a recall notice');
select ok(pg_temp.paid_lot_buyer_receipt('Delivered')::text not like '%Fixture recall%'
  and pg_temp.paid_lot_buyer_receipt('Delivered')::text not like '%Fixture supply%',
  'The buyer receives a typed notice without private staff or supplier details');
select set_config('request.jwt.claim.sub', pg_temp.paid_lot_actor(4)::text, true);
select pg_temp.bind_fulfillment_session();
select throws_ok($$select pg_temp.paid_lot_action('Evidence', 'deliver', null,
  (select pin from paid_lot_handoff where label = 'Evidence'))$$,
  'P0001', 'product_recall_hold', 'A valid PIN captured before a paid recall cannot complete the handoff');
with queue as (
  select public.hub_pilot_fulfillment_v1('ramanathapuram-city-center') as payload
)
select ok(jsonb_array_length(payload->'orders') = 1
  and payload->'orders'->0 @> jsonb_build_object(
    'order_id', (select order_id from paid_lot_purchases where label = 'Evidence'),
    'status', 'out_for_delivery', 'recall_hold', true)
  and payload->'orders'->0->'allowed_actions' = '[]'::jsonb,
  'A held paid order remains visible to its rider without the delivery action')
from queue;
reset role;

select is(pg_temp.capture_paid_lot('Late'), 'refund_required',
  'Capture of a payment bound before recall enters review without creating an order');
select is((select order_id from paid_lot_purchases where label = 'Late'), null,
  'A capture against quarantined stock has no order to fulfill');
select is((select count(*) from zooget_private.pilot_capture_refunds), 0::bigint,
  'Recall and late capture create no provider refund attempt');
select is((select available_units from zooget_private.hub_catalog where product_id = pg_temp.paid_lot_product()),
  6, 'Neither the held order nor the late capture consumes quarantined inventory');

select * from finish();
rollback;
