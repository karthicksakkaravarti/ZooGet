begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(30);

create function pg_temp.dated_id(p_number integer)
returns uuid language sql immutable as $$
  select ('44100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;

create function pg_temp.dated_hold(p_buyer integer, p_request integer, p_addressed boolean)
returns uuid language plpgsql as $$
declare
  v_items jsonb := jsonb_build_array(jsonb_build_object('product_id', pg_temp.dated_id(11), 'quantity', 1));
begin
  perform set_config('request.jwt.claim.sub', pg_temp.dated_id(p_buyer)::text, true);
  if p_addressed then
    return (select r.reservation_id from public.reserve_checkout_v2(9.5, 78.5, v_items, pg_temp.dated_id(p_request),
      'Dated fixture address', 'Dated fixture landmark') r);
  end if;
  return (select r.reservation_id from public.reserve_checkout_v1(9.5, 78.5, v_items, pg_temp.dated_id(p_request)) r);
end;
$$;

create temporary table dated_checkout_fixture (label text primary key, reservation_id uuid not null, quote jsonb);
grant select, insert, update on dated_checkout_fixture to authenticated;
grant select on dated_checkout_fixture to service_role;

create function pg_temp.dated_reservation(p_label text)
returns uuid language sql stable as $$
  select f.reservation_id from pg_temp.dated_checkout_fixture f where f.label = p_label;
$$;

create function pg_temp.dated_quote(p_label text)
returns uuid language sql stable as $$
  select (f.quote->>'quote_id')::uuid from pg_temp.dated_checkout_fixture f where f.label = p_label;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.dated_id(n), '91910441' || lpad(n::text, 4, '0'), statement_timestamp()
from generate_series(1, 8) n;
update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values (pg_temp.dated_id(21), 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled) values
  (pg_temp.dated_id(11), 'dated-checkout-fixture', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true),
  (pg_temp.dated_id(12), 'undated-checkout-fixture', 'Fixture soap', 'சோப்பு', '1 pack', 'household', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled, requires_lot_dates) values
  ('ramanathapuram-city-center', pg_temp.dated_id(11), 2500, 20, true, true),
  ('ramanathapuram-city-center', pg_temp.dated_id(12), 1250, 20, true, false);
insert into zooget_private.inventory_lots
  (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_at, received_by,
    expiry_kind, printed_expiry, sell_through_on, date_evidence_reference, date_verified_at, date_verified_by)
values (pg_temp.dated_id(31), 'ramanathapuram-city-center', pg_temp.dated_id(11), 'QA-Dated-Lot', 'Fixture supplier',
  20, statement_timestamp() - interval '3 days', pg_temp.dated_id(8), 'expiry',
  to_char((statement_timestamp() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD'),
  (statement_timestamp() at time zone 'Asia/Kolkata')::date + 1, 'QA-LOT-044', statement_timestamp(), pg_temp.dated_id(8));

select ok((select zooget_private.catalog_lot_date_available(l.hub_slug, l.product_id,
    ((l.sell_through_on + 1)::timestamp at time zone 'Asia/Kolkata') - interval '1 microsecond')
    from zooget_private.inventory_lots l where l.lot_id = pg_temp.dated_id(31)),
  'The lot is saleable just before the next UTC-converted local midnight');
select ok((select not zooget_private.catalog_lot_date_available(l.hub_slug, l.product_id,
    (l.sell_through_on + 1)::timestamp at time zone 'Asia/Kolkata')
    from zooget_private.inventory_lots l where l.lot_id = pg_temp.dated_id(31)),
  'At the exact cutoff instant the lot is unavailable');

insert into zooget_private.staging_checkout_testers (user_id) select pg_temp.dated_id(n) from generate_series(1, 3) n;
set local role authenticated;
insert into dated_checkout_fixture values
  ('staging_bound', pg_temp.dated_hold(1, 101, false)),
  ('staging_legacy', pg_temp.dated_hold(2, 102, false)),
  ('staging_unprepared', pg_temp.dated_hold(3, 103, true));
set local role service_role;
select is((select status from public.staging_razorpay_checkout_attempt_v1(
  pg_temp.dated_id(1), pg_temp.dated_reservation('staging_bound'), true)), 'pending', 'Staging prepare works while the lot is saleable');
select is((select provider_order_id from public.bind_checkout_payment_v1(pg_temp.dated_id(1),
  pg_temp.dated_reservation('staging_bound'), 'order_QaDatedStage', 2500, 'INR')),
  'order_QaDatedStage', 'Staging can bind an eligible provider order');
select is((select status from public.prepare_checkout_payment_v1(pg_temp.dated_id(2), pg_temp.dated_reservation('staging_legacy'))),
  'pending', 'The ordinary staging payment branch can also prepare before cutoff');
reset role;

-- Advance this fixture's lot past its cutoff without expiring any customer's hold.
update zooget_private.inventory_lots set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date - 1
where lot_id = pg_temp.dated_id(31);
set local role authenticated;
select is(pg_temp.dated_hold(1, 101, false), pg_temp.dated_reservation('staging_bound'),
  'A replay of an existing v1 hold retains its identity across the cutoff');
select is(pg_temp.dated_hold(3, 103, true), pg_temp.dated_reservation('staging_unprepared'),
  'An existing addressed hold also replays through v2');
select throws_ok($$select pg_temp.dated_hold(4, 104, false)$$, 'P0001', 'stock_unavailable',
  'A new v1 reserve cannot take the cut-off lot');
select throws_ok($$select pg_temp.dated_hold(4, 105, true)$$, 'P0001', 'stock_unavailable',
  'A new addressed v2 reserve cannot take the cut-off lot');
set local request.jwt.claim.sub = '44100000-0000-4000-8000-000000000004';
select is((select subtotal_paise from public.reserve_checkout_v1(9.5, 78.5,
  jsonb_build_array(jsonb_build_object('product_id', pg_temp.dated_id(12), 'quantity', 1)), pg_temp.dated_id(106))),
  1250::bigint, 'An unrelated undated household item still reserves normally');
set local role service_role;
select throws_ok($$select * from public.staging_razorpay_checkout_attempt_v1(
  pg_temp.dated_id(3), pg_temp.dated_reservation('staging_unprepared'), true)$$,
  'P0001', 'reservation_expired', 'A stale addressed basket cannot start a new Razorpay test attempt');
select throws_ok($$select * from public.place_staging_test_order_v1(
  pg_temp.dated_id(3), pg_temp.dated_reservation('staging_unprepared'))$$,
  'P0001', 'reservation_expired', 'No-charge sandbox uses the same checked preparation path');
select throws_ok($$select * from public.bind_checkout_payment_v1(pg_temp.dated_id(2),
  pg_temp.dated_reservation('staging_legacy'), 'legacy_dated_fixture', 2500, 'INR')$$,
  'P0001', 'reservation_expired', 'The legacy staging first bind cannot bypass cutoff');
select is((select provider_order_id from public.bind_checkout_payment_v1(pg_temp.dated_id(1),
  pg_temp.dated_reservation('staging_bound'), 'order_QaDatedStage', 2500, 'INR')),
  'order_QaDatedStage', 'An exact repeat of a historical binding still returns that binding');
select is((select status from public.record_staging_razorpay_capture_v1('order_QaDatedStage', 'pay_QaDatedStage', 2500, 'INR')),
  'refund_required', 'A Razorpay test capture after cutoff is durably refundable');
reset role;
select ok(not exists (select 1 from zooget_private.checkout_orders where reservation_id = pg_temp.dated_reservation('staging_bound'))
  and (select available_units = 20 from zooget_private.hub_catalog where product_id = pg_temp.dated_id(11)),
  'The staged cut-off capture creates no order and leaves stock unchanged');

-- A genuine designation requires a pristine checkout ledger. Remove only this test's staged rows.
delete from zooget_private.checkout_captures where provider_payment_id = 'pay_QaDatedStage';
delete from zooget_private.checkout_payments p using zooget_private.checkout_reservations r
where p.reservation_id = r.id and r.user_id in (pg_temp.dated_id(1), pg_temp.dated_id(2), pg_temp.dated_id(3));
delete from zooget_private.checkout_reservations
where user_id in (pg_temp.dated_id(1), pg_temp.dated_id(2), pg_temp.dated_id(3), pg_temp.dated_id(4));
delete from zooget_private.staging_checkout_testers where user_id in (pg_temp.dated_id(1), pg_temp.dated_id(2), pg_temp.dated_id(3));
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 minutes', statement_timestamp() + interval '30 minutes', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug where z.id = pg_temp.dated_id(21);
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.dated_id(n), statement_timestamp() - interval '1 day', statement_timestamp() + interval '1 day'
from generate_series(4, 8) n;
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values (pg_temp.dated_id(32), 'ramanathapuram-city-center', 200, 0, 0, 'QA dated checkout pricing');
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values (pg_temp.dated_id(32), pg_temp.dated_id(11), 2500, 0, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.dated_id(32);
update zooget_private.inventory_lots set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date + 1
where lot_id = pg_temp.dated_id(31);

set local role authenticated;
insert into dated_checkout_fixture values ('paid_unquoted', pg_temp.dated_hold(4, 114, true));
insert into dated_checkout_fixture values ('paid_unaccepted', pg_temp.dated_hold(5, 115, true));
update dated_checkout_fixture set quote = public.customer_checkout_quote_v1(reservation_id) where label = 'paid_unaccepted';
insert into dated_checkout_fixture values ('paid_unprepared', pg_temp.dated_hold(6, 116, true));
update dated_checkout_fixture set quote = public.accept_checkout_quote_v1(reservation_id,
  (public.customer_checkout_quote_v1(reservation_id)->>'quote_id')::uuid) where label = 'paid_unprepared';
insert into dated_checkout_fixture values ('paid_unbound', pg_temp.dated_hold(7, 117, true));
update dated_checkout_fixture set quote = public.accept_checkout_quote_v1(reservation_id,
  (public.customer_checkout_quote_v1(reservation_id)->>'quote_id')::uuid) where label = 'paid_unbound';
insert into dated_checkout_fixture values ('paid_bound', pg_temp.dated_hold(8, 118, true));
update dated_checkout_fixture set quote = public.accept_checkout_quote_v1(reservation_id,
  (public.customer_checkout_quote_v1(reservation_id)->>'quote_id')::uuid) where label = 'paid_bound';
set local role service_role;
select is((select status from public.pilot_checkout_payment_attempt_v1(pg_temp.dated_id(7),
  pg_temp.dated_reservation('paid_unbound'), pg_temp.dated_quote('paid_unbound'), true)),
  'pending', 'A live dated lot allows the original paid preparation');
select is((select status from public.pilot_checkout_payment_attempt_v1(pg_temp.dated_id(8),
  pg_temp.dated_reservation('paid_bound'), pg_temp.dated_quote('paid_bound'), true)),
  'pending', 'The buyer who will be captured also prepares before cutoff');
select is((select provider_order_id from public.pilot_bind_checkout_payment_v1(pg_temp.dated_id(8),
  pg_temp.dated_reservation('paid_bound'), pg_temp.dated_quote('paid_bound'), 'order_QaDatedPilot')),
  'order_QaDatedPilot', 'A live dated lot allows the original paid binding');
reset role;
update zooget_private.inventory_lots set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date - 1
where lot_id = pg_temp.dated_id(31);

set local role authenticated;
set local request.jwt.claim.sub = '44100000-0000-4000-8000-000000000004';
select throws_ok($$select public.customer_checkout_quote_v1(pg_temp.dated_reservation('paid_unquoted'))$$,
  'P0001', 'reservation_expired', 'A fresh quote refuses a lot that crossed cutoff');
set local request.jwt.claim.sub = '44100000-0000-4000-8000-000000000005';
select throws_ok($$select public.accept_checkout_quote_v1(pg_temp.dated_reservation('paid_unaccepted'), pg_temp.dated_quote('paid_unaccepted'))$$,
  'P0001', 'reservation_expired', 'A previously offered quote cannot gain new consent after cutoff');
set local request.jwt.claim.sub = '44100000-0000-4000-8000-000000000008';
select is(public.accept_checkout_quote_v1(pg_temp.dated_reservation('paid_bound'), pg_temp.dated_quote('paid_bound')),
  (select quote from dated_checkout_fixture where label = 'paid_bound'), 'Existing consent replays without repricing or clearing it');
set local role service_role;
select throws_ok($$select * from public.pilot_checkout_payment_attempt_v1(pg_temp.dated_id(6),
  pg_temp.dated_reservation('paid_unprepared'), pg_temp.dated_quote('paid_unprepared'), true)$$,
  'P0001', 'reservation_expired', 'A previously accepted quote cannot start a new payment after cutoff');
select throws_ok($$select * from public.pilot_bind_checkout_payment_v1(pg_temp.dated_id(7),
  pg_temp.dated_reservation('paid_unbound'), pg_temp.dated_quote('paid_unbound'), 'order_QaDatedPilotUnbound')$$,
  'P0001', 'reservation_expired', 'A new paid first binding cannot expose an unbound provider order');
select is((select status from public.pilot_record_checkout_capture_v1('order_QaDatedPilot', 'pay_QaDatedPilot', 2700, 'INR')),
  'refund_required', 'A captured payment past cutoff retains the normal refund disposition');
reset role;
update zooget_private.inventory_lots set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date + 1
where lot_id = pg_temp.dated_id(31);
set local role service_role;
select is((select status from public.pilot_record_checkout_capture_v1('order_QaDatedPilot', 'pay_QaDatedPilot', 2700, 'INR')),
  'refund_required', 'An exact late capture retry stays refundable even when the fixture lot is made saleable again');
reset role;
select ok((select count(*) = 1 and min(amount_paise) = 2700 from zooget_private.checkout_captures
  where provider_payment_id = 'pay_QaDatedPilot') and not exists (
    select 1 from zooget_private.checkout_orders where reservation_id = pg_temp.dated_reservation('paid_bound'))
  and (select available_units = 20 from zooget_private.hub_catalog where product_id = pg_temp.dated_id(11)),
  'Cut-off captures keep the actual amount once, create no order, and leave stock untouched');

set local role service_role;
select is((select provider_order_id from public.pilot_bind_checkout_payment_v1(pg_temp.dated_id(7),
  pg_temp.dated_reservation('paid_unbound'), pg_temp.dated_quote('paid_unbound'), 'order_QaDatedPilotFresh')),
  'order_QaDatedPilotFresh', 'A valid paid binding succeeds while the lot is within its cutoff');
select is((select status from public.pilot_record_checkout_capture_v1('order_QaDatedPilotFresh', 'pay_QaDatedPilotFresh', 2700, 'INR')),
  'confirmed', 'A capture before cutoff confirms an eligible dated order');
reset role;
select ok((select available_units = 19 from zooget_private.hub_catalog where product_id = pg_temp.dated_id(11))
  and exists (select 1 from zooget_private.checkout_orders o join zooget_private.order_inventory_lots t on t.order_id = o.id
    where o.reservation_id = pg_temp.dated_reservation('paid_unbound') and t.lot_id = pg_temp.dated_id(31)),
  'A successful dated capture decrements stock and records the original lot');

select * from finish();
rollback;
