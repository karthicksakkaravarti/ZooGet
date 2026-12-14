begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok((select bool_and(has_function_privilege('service_role', f.signature, 'execute')
    and not has_function_privilege('anon', f.signature, 'execute')
    and not has_function_privilege('authenticated', f.signature, 'execute'))
  from (values ('public.pilot_settlement_access_v1(uuid)'),
    ('public.pilot_settlement_evidence_v1(uuid,text[],text[])')) f(signature)),
  'Only the trusted settlement Edge role can pass an authenticated actor or read evidence');

create function pg_temp.settlement_actor(n integer)
returns uuid language sql immutable as $$
  select ('f2200000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.settlement_actor(n), '917' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from generate_series(1, 5) n;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('other-settlement-hub', 'ramanathapuram', 'Other settlement hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', pg_temp.settlement_actor(2), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.settlement_actor(3), 'admin', false),
  ('ramanathapuram-city-center', pg_temp.settlement_actor(4), 'dispatcher', true),
  ('other-settlement-hub', pg_temp.settlement_actor(5), 'admin', true);

set local role service_role;
select is(public.pilot_settlement_access_v1(pg_temp.settlement_actor(2)), false,
  'Even a hub admin cannot access paid settlement reports on staging');
select throws_ok($$select * from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
  array[]::text[], array[]::text[])$$, '42501', 'forbidden', 'Evidence RPC independently checks production designation');
reset role;

do $$ begin perform zooget_private.designate_production_pilot(); end $$;
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('f2210000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 min', statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = 'f2210000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
values (pg_temp.settlement_actor(1), statement_timestamp() - interval '1 hour', statement_timestamp() + interval '1 hour');
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('f2220000-0000-4000-8000-000000000001', 'pilot-settlement-rice', 'Settlement rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', 'f2220000-0000-4000-8000-000000000001', 2800, 10, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('f2230000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  'f2220000-0000-4000-8000-000000000001', 'Settlement-Fixture-Lot', 'Fixture supplier', 10, pg_temp.settlement_actor(2));
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('f2240000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 500, 0, 25, 'Fixture settlement pricing');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('f2240000-0000-4000-8000-000000000001', 'f2220000-0000-4000-8000-000000000001', 2800, 100, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = 'f2240000-0000-4000-8000-000000000001';

create temporary table settlement_booking (reservation_id uuid, quote_id uuid);
grant select, insert on settlement_booking to authenticated;
grant select on settlement_booking to service_role;
set local role authenticated;
do $$
declare
  v_reservation_id uuid;
  v_quote_id uuid;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.settlement_actor(1)::text, true);
  select r.reservation_id into strict v_reservation_id
  from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"f2220000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid(),
    'Settlement fixture address', 'Settlement fixture landmark') r;
  v_quote_id := (public.customer_checkout_quote_v1(v_reservation_id)->>'quote_id')::uuid;
  perform public.accept_checkout_quote_v1(v_reservation_id, v_quote_id);
  insert into settlement_booking values (v_reservation_id, v_quote_id);
end;
$$;
reset role;

-- Register the initially unmatched case immediately inside this rollback-only test.
set constraints zooget_private.register_pilot_payment_receipt_case immediate;
set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_SettlementOne', 'pay_SettlementPrimary', 3325, 'INR'),
  'unmatched', 'A signed capture before binding is retained');
select results_eq(
  $$select kind, provider_id, provider_payment_id, provider_order_id, amount_paise, currency, verified
    from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2), array['pay_SettlementPrimary'], array[]::text[])$$,
  $$values ('payment'::text, 'pay_SettlementPrimary'::text, 'pay_SettlementPrimary'::text,
    'order_SettlementOne'::text, 3325::bigint, 'INR'::text, false)$$,
  'An unmatched signed receipt is visible without being treated as a verified capture');
create temporary table settlement_primary_case as
select case_id from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2), array['pay_SettlementPrimary'], array[]::text[]);
do $$
declare
  booking settlement_booking%rowtype;
begin
  select * into strict booking from settlement_booking;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.settlement_actor(1), booking.reservation_id, booking.quote_id, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(
    pg_temp.settlement_actor(1), booking.reservation_id, booking.quote_id, 'order_SettlementOne');
end;
$$;
reset role;

update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';

set local role service_role;
select is(public.pilot_settlement_access_v1(pg_temp.settlement_actor(2)), true,
  'Active city-center admins retain settlement access during a checkout pause');
select results_eq($$select public.pilot_settlement_access_v1(pg_temp.settlement_actor(n)) from unnest(array[1,3,4,5]) n$$,
  $$values (false), (false), (false), (false)$$, 'Buyer, disabled admin, dispatcher and other hub admin cannot access settlements');
select throws_ok($$select * from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(5),
  array['pay_SettlementPrimary'], array[]::text[])$$, '42501', 'forbidden', 'An evidence query also denies an admin from another hub');
select is(public.pilot_receive_razorpay_capture_v1('order_SettlementOne', 'pay_SettlementPrimary', 3325, 'INR'),
  'acknowledged', 'The originally unbound capture can settle its accepted quote while the pilot is paused');
select results_eq(
  $$select case_id, verified from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
    array['pay_SettlementPrimary','pay_UnregisteredMerchantPayment'], array['rfnd_UnregisteredMerchantRefund'])$$,
  $$select case_id, true from settlement_primary_case$$,
  'Only registered pilot evidence is returned, preserving its opaque case through reconciliation');
select is(public.pilot_receive_razorpay_capture_v1('order_SettlementOne', 'pay_SettlementLate', 3325, 'INR'),
  'refund_required', 'A later capture of the same order requires a refund');
create temporary table settlement_refund_case as
select case_id from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2), array['pay_SettlementLate'], array[]::text[]);
select is((select status from public.pilot_capture_refund_v1(pg_temp.settlement_actor(2),
  (select case_id from settlement_refund_case), 'prepare', 'Duplicate capture fixture', 'f2250000-0000-4000-8000-000000000001')),
  'pending', 'The real paid-pilot refund ledger accepts the duplicate capture during the pause');
create function pg_temp.settlement_refund_status(p_status text)
returns text language sql as $$
  select r.status from public.record_pilot_capture_refund_v1(pg_temp.settlement_actor(2),
    (select case_id from settlement_refund_case), 'f2250000-0000-4000-8000-000000000001',
    'pay_SettlementLate', 'order_SettlementOne', 'rfnd_SettlementLate', 3325, 'INR',
    'ZG-P-f2250000000040008000000000000001', p_status) r;
$$;
select is(pg_temp.settlement_refund_status('pending'), 'pending', 'Provider refund ID is recorded before processing');
select results_eq(
  $$select kind, provider_id, provider_payment_id, provider_order_id, case_id, amount_paise, currency, verified
  from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2), array[]::text[], array['rfnd_SettlementLate'])$$,
  $$select 'refund'::text, 'rfnd_SettlementLate'::text, 'pay_SettlementLate'::text, 'order_SettlementOne'::text,
    case_id, 3325::bigint, 'INR'::text, false from settlement_refund_case$$,
  'A known refund ID returns only its selected row and remains unverified while pending');
select is(pg_temp.settlement_refund_status('processed'), 'processed', 'A verified provider refund can be recorded while paused');
select results_eq(
  $$select case_id, verified from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
    array[]::text[], array['rfnd_SettlementLate'])$$,
  $$select case_id, true from settlement_refund_case$$,
  'The processed refund now matches its canonical capture and opaque case');
select is(public.pilot_receive_razorpay_capture_v1('order_SettlementOne', 'pay_SettlementLate', 3326, 'INR'),
  'needs_review', 'Divergent provider evidence is recorded on the later capture');
select results_eq(
  $$select kind, verified from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
    array['pay_SettlementLate'], array['rfnd_SettlementLate']) order by kind$$,
  $$values ('payment'::text, false), ('refund'::text, false)$$,
  'A conflict invalidates both the related capture and previously processed refund for settlement review');

select throws_ok($$select * from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
  null, array[]::text[])$$, 'P0001', 'invalid_request', 'Evidence lookups require explicit arrays');
select throws_ok($$select * from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
  array[]::text[], array['pay_WrongKind',null])$$, 'P0001', 'invalid_request', 'Cross-kind and null provider IDs are rejected');
select throws_ok($$select * from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
  array['pay_SettlementPrimary','pay_SettlementPrimary'], array[]::text[])$$,
  'P0001', 'invalid_request', 'Repeated provider IDs are rejected');
select throws_ok($$select * from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
  array(select 'pay_Fixture' || n from generate_series(1,101) n), array[]::text[])$$,
  'P0001', 'invalid_request', 'A lookup batch cannot request more than one hundred payment IDs');
reset role;

update zooget_private.hub_staff_memberships set active = false
where hub_slug = 'ramanathapuram-city-center' and user_id = pg_temp.settlement_actor(2) and role = 'admin';
set local role service_role;
select throws_ok($$select * from public.pilot_settlement_evidence_v1(pg_temp.settlement_actor(2),
  array['pay_SettlementPrimary'], array[]::text[])$$,
  '42501', 'forbidden', 'Each evidence call checks that the admin still has access');
reset role;

select * from finish();
rollback;
