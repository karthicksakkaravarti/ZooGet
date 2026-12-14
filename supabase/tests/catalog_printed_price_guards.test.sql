begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(19);

create function pg_temp.mrp_id(p_number integer)
returns uuid language sql immutable as $$
  select ('43100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;

create function pg_temp.save_mrp(p_paise integer)
returns jsonb language sql as $$
  select public.admin_save_catalog_pack_v1('ramanathapuram-city-center', pg_temp.mrp_id(11),
    (public.admin_catalog_pack_v1('ramanathapuram-city-center', pg_temp.mrp_id(11))->>'revision')::uuid,
    p_paise, null, null, 'PACK-QA-0043');
$$;

create temporary table printed_price_fixture (label text primary key, reservation_id uuid, quote jsonb);
grant select, insert, update on printed_price_fixture to authenticated;
grant select on printed_price_fixture to service_role;

insert into auth.users (id, phone, phone_confirmed_at) values
  (pg_temp.mrp_id(1), '919104310001', statement_timestamp()),
  (pg_temp.mrp_id(2), '919104310002', statement_timestamp());
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', pg_temp.mrp_id(1), 'admin', true);
update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values (pg_temp.mrp_id(21), 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled) values
  (pg_temp.mrp_id(11), 'printed-price-fixture', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true),
  (pg_temp.mrp_id(12), 'unverified-price-fixture', 'Fixture dal', 'பருப்பு', '500 g', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled) values
  ('ramanathapuram-city-center', pg_temp.mrp_id(11), 10000, 20, true),
  ('ramanathapuram-city-center', pg_temp.mrp_id(12), 1250, 20, true);

select ok(not has_function_privilege('anon', 'zooget_private.check_active_catalog_mrp(text,uuid,integer)', 'execute')
  and not has_function_privilege('authenticated', 'zooget_private.check_active_catalog_mrp(text,uuid,integer)', 'execute')
  and not has_function_privilege('service_role', 'zooget_private.check_active_catalog_mrp(text,uuid,integer)', 'execute'),
  'Only the controlled catalog editor can run the private MRP gate');

set local role authenticated;
set local request.jwt.claim.sub = '43100000-0000-4000-8000-000000000002';
insert into printed_price_fixture (label, reservation_id)
select 'staging', r.reservation_id from public.reserve_checkout_v1(9.5, 78.5,
  jsonb_build_array(jsonb_build_object('product_id', pg_temp.mrp_id(11), 'quantity', 1)), gen_random_uuid()) r;
reset role;
update zooget_private.hub_catalog set price_paise = 9800 where product_id = pg_temp.mrp_id(11);

set local role authenticated;
set local request.jwt.claim.sub = '43100000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.save_mrp(9900)$$,
  'P0001', 'printed_price_conflict', 'A lower cap waits for an incompatible frozen staging hold');
set local request.jwt.claim.sub = '43100000-0000-4000-8000-000000000002';
select ok(public.release_checkout_v1((select reservation_id from printed_price_fixture where label = 'staging')),
  'Customer releases the original unmodified staging hold');
reset role;

insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
select pg_temp.mrp_id(n), 'ramanathapuram-city-center', 1000, 20, 200, 'QA pricing revision ' || n
from generate_series(31, 34) n;
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values (pg_temp.mrp_id(31), pg_temp.mrp_id(11), 9800, 300, 101);

set local role authenticated;
set local request.jwt.claim.sub = '43100000-0000-4000-8000-000000000001';
select is(pg_temp.save_mrp(9900)->>'printed_mrp_paise', '9900',
  'A released hold and an unpublished pricing draft do not block recording verified MRP');
reset role;
select throws_ok($$update zooget_private.hub_catalog set price_paise = 9901 where product_id = pg_temp.mrp_id(11)$$,
  '23514', null, 'The listing cannot exceed its printed MRP through an ordinary catalog write');
select throws_ok($$update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.mrp_id(31)$$,
  'P0001', 'printed_price_conflict', 'An old draft above subsequently recorded MRP cannot activate');
select throws_ok($$insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise) values
  (pg_temp.mrp_id(32), pg_temp.mrp_id(12), 1250, 0, 0),
  (pg_temp.mrp_id(32), pg_temp.mrp_id(11), 9800, 300, 101)$$,
  'P0001', 'printed_price_conflict', 'An over-MRP line rejects the entire batch of approved prices');
select is_empty($$select 1 from zooget_private.pilot_product_prices where pricing_revision = pg_temp.mrp_id(32)$$,
  'A failed approval creates no partial finance rows');
select throws_ok($$insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise) values
  (pg_temp.mrp_id(34), pg_temp.mrp_id(11), 2147483647, 0, 2147483647)$$,
  'P0001', 'printed_price_conflict', 'Paise comparisons safely handle the sum of two int32 amounts');
select lives_ok($$insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise) values
  (pg_temp.mrp_id(32), pg_temp.mrp_id(11), 9800, 300, 100),
  (pg_temp.mrp_id(32), pg_temp.mrp_id(12), 1250, 25, 0)$$,
  'Equality is allowed, included tax is already in the price, and legacy products can omit MRP');
update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.mrp_id(32);

-- Designation requires a pristine checkout ledger. Keep the staged rehearsal separate from it.
delete from zooget_private.checkout_reservations
where id = (select reservation_id from printed_price_fixture where label = 'staging');
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 minutes',
  statement_timestamp() + interval '30 minutes', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug where z.id = pg_temp.mrp_id(21);
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
values (pg_temp.mrp_id(2), statement_timestamp() - interval '1 day', statement_timestamp() + interval '1 day');

set local role authenticated;
set local request.jwt.claims = '{"aal":"aal2"}';
set local request.jwt.claim.sub = '43100000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.save_mrp(9850)$$, 'P0001', 'printed_price_conflict',
  'A price disclosure cannot fall below the tax-inclusive active item offer');
set local request.jwt.claim.sub = '43100000-0000-4000-8000-000000000002';
insert into printed_price_fixture (label, reservation_id)
select 'pilot', r.reservation_id from public.reserve_checkout_v2(9.5, 78.5,
  jsonb_build_array(jsonb_build_object('product_id', pg_temp.mrp_id(11), 'quantity', 2),
    jsonb_build_object('product_id', pg_temp.mrp_id(12), 'quantity', 1)),
  gen_random_uuid(), 'MRP fixture address', 'MRP fixture landmark') r;
reset role;

select throws_ok($$insert into zooget_private.pilot_checkout_quotes
  (reservation_id, pricing_revision, merchandise_paise, delivery_fee_paise, delivery_included_tax_paise,
    delivery_additional_tax_paise, included_tax_paise, additional_tax_paise, items, expires_at)
select r.id, pg_temp.mrp_id(32), r.subtotal_paise, 0, 0, 0, 0, 201,
  jsonb_build_array(jsonb_build_object('product_id', pg_temp.mrp_id(11), 'quantity', 2,
    'unit_price_paise', 9800, 'included_tax_paise', 0, 'additional_tax_paise', 201)), r.expires_at
from zooget_private.checkout_reservations r where r.id = (select reservation_id from printed_price_fixture where label = 'pilot')$$,
  'P0001', 'pricing_unavailable', 'The frozen quote guard rejects even a one-paisa line excess on an unmanaged SKU');

set local role authenticated;
update printed_price_fixture set quote = public.customer_checkout_quote_v1(reservation_id) where label = 'pilot';
select is((select quote->>'payable_paise' from printed_price_fixture where label = 'pilot'), '22250',
  'The quote allows exact MRP per unit plus separate delivery fee and delivery tax');
update printed_price_fixture set quote = public.accept_checkout_quote_v1(reservation_id, (quote->>'quote_id')::uuid)
where label = 'pilot';
reset role;

insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values (pg_temp.mrp_id(33), pg_temp.mrp_id(11), 9800, 300, 50),
  (pg_temp.mrp_id(33), pg_temp.mrp_id(12), 1250, 25, 0);
update zooget_private.pilot_pricing_policies set active = false where revision = pg_temp.mrp_id(32);
update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.mrp_id(33);

set local role authenticated;
set local request.jwt.claim.sub = '43100000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.save_mrp(9850)$$, 'P0001', 'printed_price_conflict',
  'An incompatible live quote still prevents lowering MRP after its pricing revision is retired');
reset role;

set local role service_role;
select is((select a.amount_paise from printed_price_fixture f cross join lateral
  public.pilot_checkout_payment_attempt_v1(pg_temp.mrp_id(2), f.reservation_id, (f.quote->>'quote_id')::uuid, true) a
  where f.label = 'pilot'), 22250::bigint, 'Payment preparation keeps the original accepted amount');
select is((select a.amount_paise from printed_price_fixture f cross join lateral
  public.pilot_bind_checkout_payment_v1(pg_temp.mrp_id(2), f.reservation_id, (f.quote->>'quote_id')::uuid, 'order_QaMrpQuote') a
  where f.label = 'pilot'), 22250::bigint, 'The accepted quote binds at the original amount');
select is((select status from public.record_checkout_capture_v1('order_QaMrpQuote', 'pay_QaMrpQuote', 22250, 'INR')),
  'confirmed', 'The already bound payment settles at its frozen amount');
reset role;

set local role authenticated;
select is(pg_temp.save_mrp(9850)->>'printed_mrp_paise', '9850',
  'A completed order no longer prevents recording the corrected MRP');
set local request.jwt.claim.sub = '43100000-0000-4000-8000-000000000002';
select is((select public.customer_checkout_quote_v1(reservation_id) from printed_price_fixture where label = 'pilot'),
  (select quote from printed_price_fixture where label = 'pilot'), 'Correcting MRP never rewrites a historic accepted quote');
reset role;

select * from finish();
rollback;
