begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(28);

insert into auth.users (id) values
  ('10000000-0000-4000-8000-000000000001'),
  ('10000000-0000-4000-8000-000000000002');
set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000001';

create temporary table checkout_test_results (label text primary key, result jsonb);
grant insert on checkout_test_results to authenticated;

select ok(
  not has_function_privilege('anon', 'public.reserve_checkout_v1(double precision, double precision, jsonb, uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.release_checkout_v1(uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.reserve_checkout_v1(double precision, double precision, jsonb, uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.release_checkout_v1(uuid)', 'EXECUTE'),
  'Only signed-in client roles can reserve or release a hold'
);
select ok(
  not has_schema_privilege('authenticated', 'zooget_private', 'USAGE')
  and (select count(*) = 2 from pg_class
    where relnamespace = 'zooget_private'::regnamespace
      and relname in ('checkout_reservations', 'checkout_reservation_items') and relrowsecurity),
  'Reservation records are private and have row-level security enabled'
);

insert into zooget_private.service_zones (hub_slug, area, enabled)
values (
  'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326),
  true
);
update zooget_private.hubs set enabled = true where slug = 'ramanathapuram-city-center';

select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'checkout_closed', 'Checkout stays off by default even with delivery coverage'
);

update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta, enabled, checkout_enabled)
values ('other-hub', 'ramanathapuram', 'Other hub', 'மற்ற மையம்', true, true);
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('other-hub', extensions.st_geomfromtext('POLYGON((80 9, 81 9, 81 10, 80 10, 80 9))', 4326), true);

select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 80.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'outside_zone', 'Other hub coverage cannot authorize city-center checkout'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1('NaN', 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'outside_zone', 'Nonfinite coordinates are rejected'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5, '[]', '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'invalid_basket', 'An empty basket is rejected'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1},{"product_id":"20000000-0000-4000-8000-000000000001","quantity":2}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'invalid_basket', 'Duplicate product lines are rejected'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1.5}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'invalid_basket', 'Fractional quantities are rejected'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":100}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'invalid_basket', 'Quantities above 99 are rejected'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"not-a-uuid","quantity":1}]', '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'invalid_basket', 'Malformed identifiers are rejected'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    (select jsonb_agg(jsonb_build_object('product_id', gen_random_uuid(), 'quantity', 1)) from generate_series(1, 51)),
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'invalid_basket', 'More than 50 unique items are rejected'
);

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values
  ('20000000-0000-4000-8000-000000000001', 'test-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true),
  ('20000000-0000-4000-8000-000000000002', 'test-dal', 'Dal', 'பருப்பு', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values
  ('ramanathapuram-city-center', '20000000-0000-4000-8000-000000000001', 9000, 1, true),
  ('ramanathapuram-city-center', '20000000-0000-4000-8000-000000000002', 3500, 2, true);

select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":2},{"product_id":"20000000-0000-4000-8000-000000000002","quantity":1}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'stock_unavailable', 'An unfulfillable multi-line request fails atomically'
);
select is_empty(
  $$select id from zooget_private.checkout_reservations$$,
  'A failed basket does not create a partial reservation'
);

set local role authenticated;
insert into checkout_test_results (label, result)
select 'first', to_jsonb(reservation) from public.reserve_checkout_v1(9.5, 78.5,
  '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1,"unit_price_paise":1},{"product_id":"20000000-0000-4000-8000-000000000002","quantity":1.0}]',
  '30000000-0000-4000-8000-000000000001') as reservation;
reset role;

select is(
  (select result->>'subtotal_paise' from checkout_test_results where label = 'first'), '12500',
  'The reservation subtotal uses current server-side prices'
);
select is(
  (select result->'items'->0 from checkout_test_results where label = 'first'),
  '{"product_id":"20000000-0000-4000-8000-000000000001","name_en":"Rice","name_ta":"அரிசி","quantity":1,"unit_price_paise":9000}'::jsonb,
  'The response snapshots names, units, and the authoritative price'
);
select is(
  (select expires_at - created_at from zooget_private.checkout_reservations), interval '10 minutes',
  'The initial hold lasts ten minutes'
);
select is(
  (select available_units from zooget_private.hub_catalog where product_id = '20000000-0000-4000-8000-000000000001'),
  1, 'A hold keeps physical on-hand stock unchanged'
);
select results_eq(
  $$select slug from public.storefront_catalog_v1('ramanathapuram-city-center')$$,
  $$values ('test-dal'::text)$$,
  'The catalog hides fully reserved stock and lists partially reserved stock'
);

update zooget_private.hub_catalog set price_paise = 11000
where product_id = '20000000-0000-4000-8000-000000000001';
update zooget_private.products set name_en = 'Renamed rice'
where id = '20000000-0000-4000-8000-000000000001';
select is(
  (select to_jsonb(reservation) from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000002","quantity":1},{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]',
    '30000000-0000-4000-8000-000000000001') as reservation),
  (select result from checkout_test_results where label = 'first'),
  'A reordered retry returns the original hold, price, name, and expiry'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'request_conflict', 'An existing request ID cannot be reused for a different basket'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000002","quantity":1}]',
    '30000000-0000-4000-8000-000000000002')$$,
  'P0001', 'hold_exists', 'One owner cannot make two active holds'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000002';
select is(
  public.release_checkout_v1((select (result->>'reservation_id')::uuid from checkout_test_results where label = 'first')),
  false, 'Another signed-in customer cannot release the hold'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'stock_unavailable', 'A second customer cannot claim the reserved last unit or replay another customer’s request'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000001';
select is(
  public.release_checkout_v1((select (result->>'reservation_id')::uuid from checkout_test_results where label = 'first')),
  true, 'The owner can release the hold'
);
select is(
  public.release_checkout_v1((select (result->>'reservation_id')::uuid from checkout_test_results where label = 'first')),
  true, 'Repeated owner release is idempotent'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1},{"product_id":"20000000-0000-4000-8000-000000000002","quantity":1}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'reservation_expired', 'A released request cannot be brought back to life'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000002';
insert into checkout_test_results (label, result)
select 'replacement', to_jsonb(reservation) from public.reserve_checkout_v1(9.5, 78.5,
  '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]',
  '30000000-0000-4000-8000-000000000001') as reservation;
update zooget_private.checkout_reservations
set created_at = clock_timestamp() - interval '20 minutes', expires_at = clock_timestamp() - interval '10 minutes'
where id = (select (result->>'reservation_id')::uuid from checkout_test_results where label = 'replacement');

select ok(
  not public.release_checkout_v1(
    (select (result->>'reservation_id')::uuid from checkout_test_results where label = 'replacement')
  ) and (select count(*) = 2 from public.storefront_catalog_v1('ramanathapuram-city-center')),
  'An untouched expired hold is no longer releasable and immediately frees its stock'
);
select throws_ok(
  $$select * from public.reserve_checkout_v1(9.5, 78.5,
    '[{"product_id":"20000000-0000-4000-8000-000000000001","quantity":1}]',
    '30000000-0000-4000-8000-000000000001')$$,
  'P0001', 'reservation_expired', 'An expired request ID cannot start a new reservation'
);

select * from finish();
rollback;
