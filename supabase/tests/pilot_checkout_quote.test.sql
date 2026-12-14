begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(47);

create function pg_temp.quote_buyer(p_number integer)
returns uuid language sql immutable as $$
  select ('1a100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;

create function pg_temp.quote_product(p_number integer)
returns uuid language sql immutable as $$
  select ('2a100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;

create function pg_temp.quote_hold(p_product integer, p_quantity integer default 1)
returns uuid language sql as $$
  select r.reservation_id
  from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.quote_product(p_product), 'quantity', p_quantity)),
    gen_random_uuid(), 'Quote fixture address', 'Quote fixture landmark') r;
$$;

create temporary table pilot_quote_fixtures (
  label text primary key,
  reservation_id uuid not null,
  offered jsonb,
  accepted jsonb
);
grant select, insert, update on pilot_quote_fixtures to authenticated;
grant select on pilot_quote_fixtures to service_role;

create function pg_temp.quote_reservation(p_label text)
returns uuid language sql stable as $$
  select f.reservation_id from pg_temp.pilot_quote_fixtures f where f.label = p_label;
$$;

create function pg_temp.offered_quote_id(p_label text)
returns uuid language sql stable as $$
  select (f.offered->>'quote_id')::uuid from pg_temp.pilot_quote_fixtures f where f.label = p_label;
$$;

select ok((select count(*) = 3 and bool_and(t.relrowsecurity) from pg_class t
  where t.relnamespace = 'zooget_private'::regnamespace
    and t.relname in ('pilot_pricing_policies', 'pilot_product_prices', 'pilot_checkout_quotes'))
  and not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name)
    cross join unnest(array['pilot_pricing_policies', 'pilot_product_prices', 'pilot_checkout_quotes']) t(table_name)
    where has_table_privilege(r.role_name, 'zooget_private.' || t.table_name,
      'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
  ), 'Pricing approvals and quote records are private from every API role');
select ok((select bool_and(has_function_privilege('authenticated', f.signature, 'EXECUTE')
    and not has_function_privilege('anon', f.signature, 'EXECUTE')
    and not has_function_privilege('service_role', f.signature, 'EXECUTE'))
  from (values ('public.customer_checkout_quote_v1(uuid)'), ('public.accept_checkout_quote_v1(uuid,uuid)')) f(signature)),
  'Only authenticated customers can request or accept a checkout quote');

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.quote_buyer(n), '918' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from generate_series(1, 5) n;

do $$ begin perform zooget_private.designate_production_pilot(); end $$;
update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('2a100000-0000-4000-8000-000000000011', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 minutes',
  statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = '2a100000-0000-4000-8000-000000000011';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.quote_buyer(n), statement_timestamp() - interval '1 day', statement_timestamp() + interval '1 day'
from generate_series(1, 5) n;

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.quote_product(1), 'quote-priced-fixture', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true),
  (pg_temp.quote_product(2), 'quote-unpriced-fixture', 'Fixture lentils', 'பருப்பு', '1 kg', 'pantry', true),
  (pg_temp.quote_product(3), 'quote-mismatched-fixture', 'Fixture oats', 'ஓட்ஸ்', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', pg_temp.quote_product(1), 4000, 20, true),
  ('ramanathapuram-city-center', pg_temp.quote_product(2), 2100, 20, true),
  ('ramanathapuram-city-center', pg_temp.quote_product(3), 2500, 20, true);
insert into zooget_private.inventory_lots
  (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('2a100000-0000-4000-8000-000000000015', 'ramanathapuram-city-center', pg_temp.quote_product(1),
  'Quote-Lot-A', 'QA lot fixture', 20, pg_temp.quote_buyer(1));

set local role authenticated;
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000001';
insert into pilot_quote_fixtures (label, reservation_id) values ('first', pg_temp.quote_hold(1, 2));
select throws_ok($$select public.customer_checkout_quote_v1(pg_temp.quote_reservation('first'))$$,
  'P0001', 'pricing_unavailable', 'Checkout cannot quote without an approved active pricing revision');
set local role service_role;
select throws_ok($$select * from public.prepare_checkout_payment_v1(
  pg_temp.quote_buyer(1), pg_temp.quote_reservation('first'))$$,
  'P0001', 'quote_required', 'A hold with no quote cannot prepare payment');
reset role;

insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('3a100000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 900, 40, 55, 'Pilot quote fixture revision one');
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('3a100000-0000-4000-8000-000000000001', pg_temp.quote_product(1), 4000, 120, 70),
  ('3a100000-0000-4000-8000-000000000001', pg_temp.quote_product(3), 2600, 0, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = '3a100000-0000-4000-8000-000000000001';

set local role authenticated;
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000003';
insert into pilot_quote_fixtures (label, reservation_id) values ('unpriced', pg_temp.quote_hold(2));
select throws_ok($$select public.customer_checkout_quote_v1(pg_temp.quote_reservation('unpriced'))$$,
  'P0001', 'pricing_unavailable', 'An unapproved basket item blocks the whole quote');
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000004';
insert into pilot_quote_fixtures (label, reservation_id) values ('mismatch', pg_temp.quote_hold(3));
select throws_ok($$select public.customer_checkout_quote_v1(pg_temp.quote_reservation('mismatch'))$$,
  'P0001', 'pricing_unavailable', 'An approved unit price that differs from the held unit price blocks quoting');
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000005';
insert into pilot_quote_fixtures (label, reservation_id) values ('expired', pg_temp.quote_hold(1));
select throws_ok($$select public.customer_checkout_quote_v1(pg_temp.quote_reservation('first'))$$,
  'P0001', 'forbidden', 'Another shopper cannot read the owner quote');
reset role;
update zooget_private.checkout_reservations
set created_at = statement_timestamp() - interval '30 minutes', expires_at = statement_timestamp() - interval '1 minute'
where id = pg_temp.quote_reservation('expired');
set local role authenticated;
select throws_ok($$select public.customer_checkout_quote_v1(pg_temp.quote_reservation('expired'))$$,
  'P0001', 'reservation_expired', 'An expired hold cannot receive a new quote');
reset role;
select is_empty('select 1 from zooget_private.pilot_checkout_quotes',
  'Refused quote requests do not leave partial quote records');

set local role authenticated;
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000001';
update pilot_quote_fixtures set offered = public.customer_checkout_quote_v1(reservation_id) where label = 'first';
select is((select offered->>'reservation_id' from pilot_quote_fixtures where label = 'first'),
  pg_temp.quote_reservation('first')::text, 'The quote identifies its owning reservation');
select is((select offered->>'pricing_revision' from pilot_quote_fixtures where label = 'first'),
  '3a100000-0000-4000-8000-000000000001', 'The quote pins one approved pricing revision');
select is((select offered - array['quote_id', 'reservation_id', 'pricing_revision', 'expires_at', 'accepted_at', 'items',
    'delivery_included_tax_paise', 'delivery_additional_tax_paise'] from pilot_quote_fixtures where label = 'first'),
  '{"merchandise_paise":8000,"delivery_fee_paise":900,"included_tax_paise":280,"additional_tax_paise":195,
    "payable_paise":9095,"currency":"INR"}'::jsonb,
  'Included tax is disclosed once and only additional tax increases the payable total');
select is((select offered->>'accepted_at' from pilot_quote_fixtures where label = 'first'),
  null, 'Displaying a quote does not accept it');
select is(public.customer_checkout_quote_v1(pg_temp.quote_reservation('first')),
  (select offered from pilot_quote_fixtures where label = 'first'),
  'Repeating the quote read returns the same frozen quote');

set local role service_role;
select throws_ok($$select * from public.prepare_checkout_payment_v1(
  pg_temp.quote_buyer(1), pg_temp.quote_reservation('first'))$$,
  'P0001', 'quote_required', 'An offered but unaccepted quote cannot prepare payment');
reset role;
select is_empty($$select 1 from zooget_private.checkout_payments where reservation_id = pg_temp.quote_reservation('first')$$,
  'Missing consent creates no partial payment ledger row');
select ok((select q.expires_at <= r.expires_at and q.delivery_included_tax_paise = 40
    and q.delivery_additional_tax_paise = 55
    and q.items = jsonb_build_array(jsonb_build_object('product_id', pg_temp.quote_product(1),
      'quantity', 2, 'unit_price_paise', 4000, 'included_tax_paise', 240, 'additional_tax_paise', 140))
  from zooget_private.pilot_checkout_quotes q join zooget_private.checkout_reservations r on r.id = q.reservation_id
  where q.quote_id = pg_temp.offered_quote_id('first')),
  'The quote cannot outlive its hold and keeps the delivery tax components and basket audit');
select throws_ok($$update zooget_private.pilot_product_prices set additional_tax_paise = 0
  where pricing_revision = '3a100000-0000-4000-8000-000000000001'$$,
  'P0001', 'pricing_revision_immutable', 'A published pricing revision cannot be edited in place');

set local role authenticated;
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000002';
select throws_ok($$select public.accept_checkout_quote_v1(pg_temp.quote_reservation('first'),
    pg_temp.offered_quote_id('first'))$$, 'P0001', 'forbidden',
  'Another shopper cannot consent to the owner quote');
insert into pilot_quote_fixtures (label, reservation_id) values ('late', pg_temp.quote_hold(1, 2));
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000005';
insert into pilot_quote_fixtures (label, reservation_id) values ('awaiting', pg_temp.quote_hold(1));
update pilot_quote_fixtures set offered = public.customer_checkout_quote_v1(reservation_id) where label = 'awaiting';
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000001';
select throws_ok($$select public.accept_checkout_quote_v1(pg_temp.quote_reservation('first'),
    pg_temp.offered_quote_id('awaiting'))$$, 'P0001', 'quote_mismatch',
  'A quote from a different hold cannot consent to the displayed amount');
update pilot_quote_fixtures set accepted = public.accept_checkout_quote_v1(reservation_id, (offered->>'quote_id')::uuid)
where label = 'first';
select ok((select (accepted->>'accepted_at')::timestamptz is not null and accepted->>'payable_paise' = '9095'
    and accepted->>'quote_id' = offered->>'quote_id' from pilot_quote_fixtures where label = 'first'),
  'The owner explicitly consents to the displayed amount on the same quote');
select is(public.accept_checkout_quote_v1(pg_temp.quote_reservation('first'), pg_temp.offered_quote_id('first')),
  (select accepted from pilot_quote_fixtures where label = 'first'),
  'Repeating consent keeps the original acceptance timestamp and amount');
reset role;
select throws_ok($$update zooget_private.pilot_checkout_quotes set accepted_at = null
    where quote_id = pg_temp.offered_quote_id('first')$$,
  'P0001', 'quote_immutable', 'Existing consent evidence cannot be cleared');

update zooget_private.pilot_pricing_policies set active = false where revision = '3a100000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('3a100000-0000-4000-8000-000000000002', 'ramanathapuram-city-center', 1100, 60, 80, 'Pilot quote fixture revision two');
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('3a100000-0000-4000-8000-000000000002', pg_temp.quote_product(1), 4000, 130, 85);
update zooget_private.pilot_pricing_policies set active = true where revision = '3a100000-0000-4000-8000-000000000002';
set local role authenticated;
select is(public.customer_checkout_quote_v1(pg_temp.quote_reservation('first')),
  (select accepted from pilot_quote_fixtures where label = 'first'),
  'A new approved pricing revision does not replace the earlier accepted quote');
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000002';
update pilot_quote_fixtures set offered = public.customer_checkout_quote_v1(reservation_id) where label = 'late';
select ok((select offered->>'pricing_revision' = '3a100000-0000-4000-8000-000000000002'
    and offered->>'payable_paise' = '9350' from pilot_quote_fixtures where label = 'late'),
  'A hold quoted for the first time uses the new approved pricing revision');
update pilot_quote_fixtures set accepted = public.accept_checkout_quote_v1(reservation_id, (offered->>'quote_id')::uuid)
where label = 'late';

set local role service_role;
select is((select amount_paise from public.prepare_checkout_payment_v1(pg_temp.quote_buyer(1),
    pg_temp.quote_reservation('first'))), 9095::bigint, 'Payment prepare uses the consented payable instead of merchandise');
select throws_ok($$select * from public.bind_checkout_payment_v1(pg_temp.quote_buyer(1),
    pg_temp.quote_reservation('first'), 'order_PilotQuotePayable', 8000, 'INR')$$,
  'P0001', 'payment_mismatch', 'Provider binding at the merchandise-only amount is rejected');
select is((select amount_paise from public.bind_checkout_payment_v1(pg_temp.quote_buyer(1),
    pg_temp.quote_reservation('first'), 'order_PilotQuotePayable', 9095, 'INR')),
  9095::bigint, 'Provider binding uses the accepted total including delivery and additional tax');
select is((select amount_paise from public.prepare_checkout_payment_v1(pg_temp.quote_buyer(2),
    pg_temp.quote_reservation('late'))), 9350::bigint, 'A newer quote independently prepares its own payable');
select is((select provider_order_id from public.bind_checkout_payment_v1(pg_temp.quote_buyer(2),
    pg_temp.quote_reservation('late'), 'order_PilotQuoteLate', 9350, 'INR')),
  'order_PilotQuoteLate', 'The late-capture fixture has a valid payable and provider binding');
reset role;
select is((select p.pilot_quote_id from zooget_private.checkout_payments p
  where p.reservation_id = pg_temp.quote_reservation('first')), pg_temp.offered_quote_id('first'),
  'The payment ledger points to the exact accepted quote');

update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000001';
select is(public.customer_checkout_quote_v1(pg_temp.quote_reservation('first')),
  (select accepted from pilot_quote_fixtures where label = 'first'),
  'Pausing checkout still lets the owner read a quote they already accepted');
select is(public.accept_checkout_quote_v1(pg_temp.quote_reservation('first'), pg_temp.offered_quote_id('first')),
  (select accepted from pilot_quote_fixtures where label = 'first'),
  'An exact consent replay during a pause preserves the accepted record');
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000005';
select throws_ok($$select public.accept_checkout_quote_v1(pg_temp.quote_reservation('awaiting'),
    pg_temp.offered_quote_id('awaiting'))$$, 'P0001', 'checkout_closed',
  'Pausing checkout prevents fresh consent on an unaccepted quote');
set local request.jwt.claim.sub = '1a100000-0000-4000-8000-000000000002';
select ok(public.release_checkout_v1(pg_temp.quote_reservation('late')),
  'The buyer can still release a bound reservation after intake pauses');

set local role service_role;
select is((select amount_paise from public.get_checkout_payment_v1(pg_temp.quote_buyer(1),
    pg_temp.quote_reservation('first'))), 9095::bigint, 'Payment status still exposes the linked payable after intake pauses');
select throws_ok($$select * from public.record_checkout_capture_v1(
    'order_PilotQuotePayable', 'pay_PilotQuoteWrongAmount', 8000, 'INR')$$,
  'P0001', 'payment_mismatch', 'Capture at the merchandise-only amount is rejected');
select is((select status from public.record_checkout_capture_v1(
    'order_PilotQuotePayable', 'pay_PilotQuotePayable', 9095, 'INR')), 'confirmed',
  'A correctly priced bound payment can settle a lot-tracked basket after intake pauses');
select is((select amount_paise from public.record_checkout_capture_v1(
    'order_PilotQuotePayable', 'pay_PilotQuotePayable', 9095, 'INR')), 9095::bigint,
  'Capture replay returns the same accepted payable');
select is((select status from public.record_checkout_capture_v1(
    'order_PilotQuoteLate', 'pay_PilotQuoteLate', 9350, 'INR')), 'refund_required',
  'A late capture after release records the accepted amount for refund without placing an order');
reset role;

select is((select o.subtotal_paise from zooget_private.checkout_orders o
    where o.reservation_id = pg_temp.quote_reservation('first')), 8000::bigint,
  'The created order keeps its merchandise subtotal independently of the paid amount');
select is((select amount_paise from zooget_private.checkout_captures
    where provider_payment_id = 'pay_PilotQuotePayable'), 9095::bigint, 'The gateway ledger retains the full accepted capture amount');
select is((select l.quantity from zooget_private.order_inventory_lots l
    join zooget_private.checkout_orders o on o.id = l.order_id
    where o.reservation_id = pg_temp.quote_reservation('first') and l.lot_id = '2a100000-0000-4000-8000-000000000015'),
  2, 'Paid pilot checkout preserves the tracked lot for both units');
select is((select available_units from zooget_private.hub_catalog
    where hub_slug = 'ramanathapuram-city-center' and product_id = pg_temp.quote_product(1)), 18,
  'Only the confirmed order consumed inventory');
select is((select amount_paise from zooget_private.checkout_captures
    where provider_payment_id = 'pay_PilotQuoteLate'), 9350::bigint, 'The refund-required record retains the newer accepted payable');
select is_empty($$select 1 from zooget_private.checkout_orders where reservation_id = pg_temp.quote_reservation('late')$$,
  'The late capture creates no confirmed order');
select is_empty($$select 1 from zooget_private.checkout_captures where provider_payment_id = 'pay_PilotQuoteWrongAmount'$$,
  'An amount mismatch leaves no capture record');

select * from finish();
rollback;
