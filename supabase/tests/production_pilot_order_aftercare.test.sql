begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok(bool_and(has_function_privilege('authenticated', signature, 'EXECUTE')
  and not has_function_privilege('anon', signature, 'EXECUTE')
  and not has_function_privilege('service_role', signature, 'EXECUTE')),
  'Pilot aftercare executes only for authenticated users')
from (values ('public.customer_pilot_order_receipt_v1(uuid)'), ('public.customer_open_pilot_order_support_v1(uuid,text,uuid)'),
  ('public.hub_pilot_order_support_v1(text,integer)'), ('public.resolve_pilot_order_support_v1(uuid)')) methods(signature);
select ok(not has_table_privilege('authenticated', 'zooget_private.pilot_receipt_orders', 'SELECT')
  and not has_function_privilege('authenticated', 'zooget_private.open_order_support(uuid,text,uuid,boolean)', 'EXECUTE'),
  'Authenticated clients cannot bypass receipt and support scope');

create function pg_temp.aftercare_actor(n integer)
returns uuid language sql immutable as $$
  select ('f3300000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.aftercare_actor(n), '918' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from generate_series(1, 5) n;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('other-aftercare-hub', 'ramanathapuram', 'Other aftercare hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active) values
  ('ramanathapuram-city-center', pg_temp.aftercare_actor(2), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.aftercare_actor(3), 'dispatcher', true),
  ('other-aftercare-hub', pg_temp.aftercare_actor(4), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.aftercare_actor(5), 'admin', false);

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(2)::text, true);
select is(public.customer_pilot_order_receipt_v1(gen_random_uuid()), null, 'A staging caller cannot read a pilot receipt');
select throws_ok($$select * from public.customer_open_pilot_order_support_v1(gen_random_uuid(), 'payment', gen_random_uuid())$$,
  'P0001', 'aftercare_disabled', 'Pilot support intake stays disabled on staging');
select throws_ok($$select public.hub_pilot_order_support_v1('ramanathapuram-city-center')$$,
  'P0001', 'aftercare_disabled', 'Pilot support triage stays disabled on staging');
select throws_ok($$select * from public.resolve_pilot_order_support_v1(gen_random_uuid())$$,
  'P0001', 'aftercare_disabled', 'Pilot support resolution stays disabled on staging');
reset role;

do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('f3310000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 min', statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = 'f3310000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
values (pg_temp.aftercare_actor(1), statement_timestamp() - interval '1 hour', statement_timestamp() + interval '1 hour');
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('f3320000-0000-4000-8000-000000000001', 'pilot-aftercare-rice', 'Receipt rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', 'f3320000-0000-4000-8000-000000000001', 2800, 10, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('f3330000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  'f3320000-0000-4000-8000-000000000001', 'Aftercare-Fixture-Lot', 'Fixture supplier', 10, pg_temp.aftercare_actor(2));
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('f3340000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 500, 0, 25, 'Fixture aftercare pricing');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('f3340000-0000-4000-8000-000000000001', 'f3320000-0000-4000-8000-000000000001', 2800, 100, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = 'f3340000-0000-4000-8000-000000000001';

create temporary table aftercare_booking (reservation_id uuid, quote_id uuid);
grant select, insert on aftercare_booking to authenticated;
grant select on aftercare_booking to service_role;
set local role authenticated;
do $$
declare
  v_reservation_id uuid;
  v_quote_id uuid;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(1)::text, true);
  select r.reservation_id into strict v_reservation_id
  from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"f3320000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid(),
    'Private aftercare address', 'Private aftercare landmark') r;
  v_quote_id := (public.customer_checkout_quote_v1(v_reservation_id)->>'quote_id')::uuid;
  perform public.accept_checkout_quote_v1(v_reservation_id, v_quote_id);
  insert into aftercare_booking values (v_reservation_id, v_quote_id);
end;
$$;
reset role;

set constraints zooget_private.register_pilot_payment_receipt_case immediate;
set local role service_role;
do $$
declare
  booking aftercare_booking%rowtype;
begin
  select * into strict booking from aftercare_booking;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.aftercare_actor(1), booking.reservation_id, booking.quote_id, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(
    pg_temp.aftercare_actor(1), booking.reservation_id, booking.quote_id, 'order_AftercarePilot');
end;
$$;
select is(public.pilot_receive_razorpay_capture_v1('order_AftercarePilot', 'pay_AftercarePilot', 3325, 'INR'),
  'acknowledged', 'The canonical live capture converts the accepted quote into an order');
reset role;
create temporary table aftercare_order as
  select o.id, o.items, o.reservation_id from zooget_private.checkout_orders o join aftercare_booking b using (reservation_id);
grant select on aftercare_order to authenticated;

update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
update zooget_private.pilot_checkout_invites set revoked_at = statement_timestamp() where user_id = pg_temp.aftercare_actor(1);

-- A genuine refund for a different capture of the same reservation must never
-- appear on the verified order, even once the provider marks it processed.
set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_AftercarePilot', 'pay_AftercareExtra', 3325, 'INR'),
  'refund_required', 'A duplicate charge is routed to capture refund during the pause');
create temporary table aftercare_refund_case as
select case_id from public.pilot_settlement_evidence_v1(pg_temp.aftercare_actor(2), array['pay_AftercareExtra'], array[]::text[]);
select is((select status from public.pilot_capture_refund_v1(pg_temp.aftercare_actor(2), (select case_id from aftercare_refund_case),
  'prepare', 'Duplicate charge fixture', 'f3350000-0000-4000-8000-000000000001')), 'pending', 'Admin can prepare the duplicate charge refund');
select is((select status from public.record_pilot_capture_refund_v1(pg_temp.aftercare_actor(2),
  (select case_id from aftercare_refund_case), 'f3350000-0000-4000-8000-000000000001',
  'pay_AftercareExtra', 'order_AftercarePilot', 'rfnd_AftercareExtra', 3325, 'INR',
  'ZG-P-f3350000000040008000000000000001', 'processed')), 'processed', 'The isolated provider refund can settle');
select is(public.pilot_receive_razorpay_capture_v1('order_AftercarePilot', 'pay_AftercarePilot', 3326, 'INR'),
  'needs_review', 'A later contradictory webhook does not replace the canonical capture');
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(1)::text, true);
with receipt as (select public.customer_pilot_order_receipt_v1((select id from aftercare_order)) as payload)
select is((select payload - 'created_at' - 'items' - 'order_id' from receipt),
  '{"kind":"razorpay_live","status":"confirmed","subtotal_paise":2800,"delivery_fee_paise":500,
    "included_tax_paise":100,"additional_tax_paise":25,"paid_total_paise":3325,"currency":"INR",
    "processed_refund_paise":0,"pending_refund_paise":0,"failed_refund_paise":0,"tickets":[]}'::jsonb,
  'Owner sees accepted totals and no unrelated refund after pause, invite revocation and webhook conflict');
select is(public.customer_pilot_order_receipt_v1((select id from aftercare_order))->'items',
  (select items from aftercare_order), 'The receipt contains the saved order items');
select is(public.customer_order_receipt_v1((select id from aftercare_order)), null, 'The staging receipt excludes paid pilot orders');
select throws_ok($$select * from public.customer_open_order_support_v1((select id from aftercare_order), 'delivery', gen_random_uuid())$$,
  'P0001', 'aftercare_disabled', 'The old support route cannot touch paid pilot orders');

create temporary table opened_pilot_ticket as
select * from public.customer_open_pilot_order_support_v1((select id from aftercare_order), 'delivery',
  'f3360000-0000-4000-8000-000000000001');
select is((select status from opened_pilot_ticket), 'open', 'Owner opens a categorized case during the pause');
select is((select ticket_id from public.customer_open_pilot_order_support_v1((select id from aftercare_order), 'delivery',
  'f3360000-0000-4000-8000-000000000001')), (select ticket_id from opened_pilot_ticket), 'Retry returns the same case');
select throws_ok($$select * from public.customer_open_pilot_order_support_v1((select id from aftercare_order), 'payment',
  'f3360000-0000-4000-8000-000000000001')$$, 'P0001', 'request_conflict', 'A request cannot change a prior category');
select throws_ok($$select * from public.customer_open_pilot_order_support_v1((select id from aftercare_order), 'delivery', gen_random_uuid())$$,
  'P0001', 'ticket_already_open', 'One open case is allowed per order and category');
select is(jsonb_array_length(public.customer_pilot_order_receipt_v1((select id from aftercare_order))->'tickets'),
  1, 'The owner can read their case through the receipt');

select set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(3)::text, true);
select is(public.customer_pilot_order_receipt_v1((select id from aftercare_order)), null, 'A different authenticated user cannot read the receipt');
select throws_ok($$select * from public.customer_open_pilot_order_support_v1((select id from aftercare_order), 'payment', gen_random_uuid())$$,
  'P0001', 'forbidden', 'A different authenticated user cannot open a ticket for the order');
select throws_ok($$select public.hub_pilot_order_support_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Dispatch staff cannot read the pilot queue');
select throws_ok($$select * from public.resolve_pilot_order_support_v1((select ticket_id from opened_pilot_ticket))$$,
  'P0001', 'forbidden', 'Dispatch staff cannot resolve a customer ticket');

select set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(4)::text, true);
select throws_ok($$select public.hub_pilot_order_support_v1('other-aftercare-hub')$$,
  'P0001', 'forbidden', 'Another hub cannot be used to request the pilot queue');

select set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(5)::text, true);
select throws_ok($$select public.hub_pilot_order_support_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Inactive hub admins cannot read the pilot queue');

select set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(2)::text, true);
select is(public.customer_pilot_order_receipt_v1((select id from aftercare_order)), null, 'Even an admin cannot read a buyer-only receipt');
select is(public.hub_pilot_order_support_v1('ramanathapuram-city-center')->'tickets'->0->>'status',
  'open', 'Active city-center admin can triage pilot support during pause');
select is(public.hub_pilot_order_support_v1('ramanathapuram-city-center', 1),
  '{"tickets":[],"total_count":1}'::jsonb, 'Queue offset preserves the scoped total');
select throws_ok($$select public.hub_order_support_v1('ramanathapuram-city-center')$$,
  'P0001', 'aftercare_disabled', 'The staging queue cannot list pilot support cases');
select throws_ok($$select * from public.resolve_order_support_v1((select ticket_id from opened_pilot_ticket))$$,
  'P0001', 'aftercare_disabled', 'The staging resolver cannot close pilot support cases');
create temporary table resolved_pilot_ticket as
select * from public.resolve_pilot_order_support_v1((select ticket_id from opened_pilot_ticket));
select is((select status from resolved_pilot_ticket), 'resolved', 'Active city-center admin can resolve a pilot ticket');
select is((select resolved_at from public.resolve_pilot_order_support_v1((select ticket_id from opened_pilot_ticket))),
  (select resolved_at from resolved_pilot_ticket), 'Resolution retry preserves the original timestamp');

select set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(1)::text, true);
select is(public.customer_pilot_order_receipt_v1((select id from aftercare_order))->'tickets'->0->>'status',
  'resolved', 'The owner can see that support resolved the case');
reset role;

select is((select available_units from zooget_private.hub_catalog
  where hub_slug = 'ramanathapuram-city-center' and product_id = 'f3320000-0000-4000-8000-000000000001'),
  9, 'Aftercare and the duplicate charge refund do not change stock after the verified order');
select is((select count(*) from zooget_private.order_support_tickets where order_id = (select id from aftercare_order)),
  1::bigint, 'Only one support row was created');

-- Keep the subtotal and both local copies in sync but change a quoted line.
update zooget_private.checkout_orders o set items =
  jsonb_set(o.items, '{0,product_id}', to_jsonb('f3320000-0000-4000-8000-000000000099'::text))
where o.id = (select id from aftercare_order);
update zooget_private.checkout_reservations r set items =
  (select items from zooget_private.checkout_orders where id = (select id from aftercare_order))
where r.id = (select reservation_id from aftercare_order);
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.aftercare_actor(1)::text, true);
select is(public.customer_pilot_order_receipt_v1((select id from aftercare_order)), null,
  'A changed line cannot reuse a capture from the original accepted quote');
select throws_ok($$select * from public.customer_open_pilot_order_support_v1((select id from aftercare_order), 'other', gen_random_uuid())$$,
  'P0001', 'forbidden', 'No ticket can bind to a changed order snapshot');
reset role;

select * from finish();
rollback;
