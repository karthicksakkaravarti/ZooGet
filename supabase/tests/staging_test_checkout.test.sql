begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(22);

select is_empty($$select * from zooget_private.staging_checkout_testers$$, 'test placement is opt-in per tester');
select ok(
  has_function_privilege('service_role', 'public.place_staging_test_order_v1(uuid,uuid)', 'EXECUTE')
    and not has_function_privilege('anon', 'public.place_staging_test_order_v1(uuid,uuid)', 'EXECUTE')
    and not has_function_privilege('authenticated', 'public.place_staging_test_order_v1(uuid,uuid)', 'EXECUTE')
    and not has_table_privilege('authenticated', 'zooget_private.staging_checkout_testers', 'SELECT')
    and not has_table_privilege('service_role', 'zooget_private.staging_checkout_testers', 'INSERT'),
  'only the server can call test placement and tester grants remain private'
);

insert into auth.users (id)
select ('13000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid
from generate_series(1, 4) as s(i);
insert into zooget_private.staging_checkout_testers (user_id)
values ('13000000-0000-4000-8000-000000000001'),
       ('13000000-0000-4000-8000-000000000003'),
       ('13000000-0000-4000-8000-000000000004');

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('33000000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('23000000-0000-4000-8000-000000000001', 'staging-checkout-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '23000000-0000-4000-8000-000000000001', 4500, 14, true);

create temporary table test_holds (label text primary key, reservation_id uuid not null);
create temporary table test_confirmation (reservation_id uuid, order_id uuid, amount_paise bigint, currency text);

set local request.jwt.claim.sub = '13000000-0000-4000-8000-000000000001';
insert into test_holds select 'main', reservation_id from public.reserve_checkout_v1(9.5, 78.5,
  '[{"product_id":"23000000-0000-4000-8000-000000000001","quantity":2}]', gen_random_uuid());
set local request.jwt.claim.sub = '13000000-0000-4000-8000-000000000002';
insert into test_holds select 'unlisted', reservation_id from public.reserve_checkout_v1(9.5, 78.5,
  '[{"product_id":"23000000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid());
set local request.jwt.claim.sub = '13000000-0000-4000-8000-000000000003';
insert into test_holds select 'provider', reservation_id from public.reserve_checkout_v1(9.5, 78.5,
  '[{"product_id":"23000000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid());
set local request.jwt.claim.sub = '13000000-0000-4000-8000-000000000004';
insert into test_holds select 'stock', reservation_id from public.reserve_checkout_v1(9.5, 78.5,
  '[{"product_id":"23000000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid());

select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000002',
    (select reservation_id from test_holds where label = 'unlisted'))$$,
  'P0001', 'forbidden', 'a valid customer outside the tester allowlist cannot confirm a test order'
);
select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000001',
    (select reservation_id from test_holds where label = 'provider'))$$,
  'P0001', 'reservation_expired', 'an allowlisted tester cannot confirm another customer hold'
);

update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000001',
    (select reservation_id from test_holds where label = 'main'))$$,
  'P0001', 'checkout_closed', 'an existing hold still obeys the current checkout switch'
);
update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';

update zooget_private.service_zones set enabled = false where id = '33000000-0000-4000-8000-000000000001';
select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000001',
    (select reservation_id from test_holds where label = 'main'))$$,
  'P0001', 'outside_zone', 'test confirmation locks and checks current coverage'
);
update zooget_private.service_zones set enabled = true where id = '33000000-0000-4000-8000-000000000001';

insert into test_confirmation
select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000001',
  (select reservation_id from test_holds where label = 'main'));

select ok((select order_id is not null and amount_paise = 9000 and currency = 'INR' from test_confirmation),
  'test confirmation creates an order with the authoritative reservation amount');
select is((select available_units from zooget_private.hub_catalog
  where hub_slug = 'ramanathapuram-city-center' and product_id = '23000000-0000-4000-8000-000000000001'), 12,
  'confirmed test order deducts the purchased quantity exactly once');
select ok((select p.provider_order_id = 'sandbox_order_' || replace(p.reservation_id::text, '-', '')
  and c.provider_payment_id = 'sandbox_payment_' || replace(p.reservation_id::text, '-', '')
  and c.disposition = 'confirmed'
  from test_confirmation as t
  join zooget_private.checkout_payments as p using (reservation_id)
  join zooget_private.checkout_captures as c using (reservation_id)),
  'the ledger identifies the sandbox order and capture with distinct synthetic IDs');
select ok((select r.released_at is not null from zooget_private.checkout_reservations as r
  join test_confirmation as t on t.reservation_id = r.id), 'confirmation releases the original hold');

set local request.jwt.claim.sub = '13000000-0000-4000-8000-000000000001';
select is((select order_id from public.customer_orders_v2()), (select order_id from test_confirmation),
  'the confirmed test order appears in the customer Orders RPC');
set local request.jwt.claim.sub = '13000000-0000-4000-8000-000000000002';
select is_empty($$select * from public.customer_orders_v2()$$, 'the test order remains private to its customer');

update zooget_private.checkout_reservations
set created_at = clock_timestamp() - interval '1 hour', expires_at = clock_timestamp() - interval '1 minute'
where id = (select reservation_id from test_holds where label = 'main');
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
select results_eq(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000001',
    (select reservation_id from test_holds where label = 'main'))$$,
  $$select * from test_confirmation$$, 'a retry after expiry and checkout closure recovers the same confirmation'
);
select ok((select count(*) = 1 from zooget_private.checkout_captures as c
  join test_confirmation as t using (reservation_id))
  and (select available_units = 12 from zooget_private.hub_catalog
    where hub_slug = 'ramanathapuram-city-center' and product_id = '23000000-0000-4000-8000-000000000001'),
  'the repeat does not create a second capture or deduct more stock');
delete from zooget_private.staging_checkout_testers where user_id = '13000000-0000-4000-8000-000000000001';
select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000001',
    (select reservation_id from test_holds where label = 'main'))$$,
  'P0001', 'forbidden', 'removing tester access also blocks checkout reconciliation'
);
update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';

do $$
begin
  perform * from public.prepare_checkout_payment_v1('13000000-0000-4000-8000-000000000003',
    (select reservation_id from test_holds where label = 'provider'));
end;
$$;
select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000003',
    (select reservation_id from test_holds where label = 'provider'))$$,
  'P0001', 'payment_conflict', 'an unbound gateway attempt cannot be converted into a test order'
);
do $$
begin
  perform * from public.bind_checkout_payment_v1('13000000-0000-4000-8000-000000000003',
    (select reservation_id from test_holds where label = 'provider'), 'order_ExistingTestGateway', 4500, 'INR');
end;
$$;
select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000003',
    (select reservation_id from test_holds where label = 'provider'))$$,
  'P0001', 'payment_conflict', 'a bound gateway attempt is also left untouched'
);

update zooget_private.hub_catalog set available_units = 0
where hub_slug = 'ramanathapuram-city-center' and product_id = '23000000-0000-4000-8000-000000000001';
select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000004',
    (select reservation_id from test_holds where label = 'stock'))$$,
  'P0001', 'stock_unavailable', 'failed stock confirmation still rejects the staged order'
);
select is_empty(
  $$select * from zooget_private.checkout_payments
    where reservation_id = (select reservation_id from test_holds where label = 'stock')$$,
  'the failure rolls back its staged payment attempt'
);
select ok((select released_at is null from zooget_private.checkout_reservations
  where id = (select reservation_id from test_holds where label = 'stock')),
  'failed settlement does not consume the hold');
update zooget_private.checkout_reservations
set created_at = clock_timestamp() - interval '1 hour', expires_at = clock_timestamp() - interval '1 minute'
where id = (select reservation_id from test_holds where label = 'stock');
select throws_ok(
  $$select * from public.place_staging_test_order_v1('13000000-0000-4000-8000-000000000004',
    (select reservation_id from test_holds where label = 'stock'))$$,
  'P0001', 'reservation_expired', 'a fresh confirmation cannot settle the expired hold'
);
select is_empty($$select * from zooget_private.checkout_captures
  where provider_payment_id like 'sandbox_payment_%' and disposition = 'refund_required'$$,
  'no simulated payment enters refund review');

select * from finish();
rollback;
