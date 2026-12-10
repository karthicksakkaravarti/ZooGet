begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(12);

select is_empty(
  $$select * from public.storefront_catalog_v1('ramanathapuram-city-center')$$,
  'The initial deployment exposes no sample products'
);
select is(
  (select serviceable from public.check_serviceability_v1(9.37, 78.83)), false,
  'The city center is closed until a verified zone is enabled'
);
select ok(
  not has_schema_privilege('anon', 'zooget_private', 'USAGE')
  and not has_schema_privilege('authenticated', 'zooget_private', 'USAGE'),
  'Client roles cannot access the private schema'
);
select ok(
  has_function_privilege('anon', 'public.storefront_catalog_v1(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.check_serviceability_v1(double precision, double precision)', 'EXECUTE'),
  'Client roles can call the narrow storefront RPCs'
);
select is(
  (select count(*) from pg_class where relnamespace = 'zooget_private'::regnamespace
    and relname in ('cities', 'hubs', 'service_zones', 'products', 'hub_catalog')
    and relkind = 'r' and relrowsecurity), 5::bigint,
  'The private foundation tables have row-level security enabled'
);

-- This synthetic rectangle exists only inside the rolled-back test transaction.
insert into zooget_private.service_zones (hub_slug, area, enabled)
values (
  'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326),
  true
);
select is(
  (select serviceable from public.check_serviceability_v1(9.5, 78.5)), false,
  'An enabled zone on a disabled hub remains closed'
);

update zooget_private.hubs set enabled = true where slug = 'ramanathapuram-city-center';

select is(
  (select serviceable from public.check_serviceability_v1(9.5, 78.5)), true,
  'A point in the enabled polygon is serviceable'
);
select is(
  (select serviceable from public.check_serviceability_v1(9.5, 78)), true,
  'A point on the approved boundary is serviceable'
);
select is(
  (select serviceable from public.check_serviceability_v1(9.5, 77.99)), false,
  'A point outside the approved polygon is rejected'
);
select ok(
  not (select serviceable from public.check_serviceability_v1(91, 78))
  and not (select serviceable from public.check_serviceability_v1(null, 78))
  and not (select serviceable from public.check_serviceability_v1('NaN', 78)),
  'Out-of-range, null, and nonfinite coordinates are rejected'
);

insert into zooget_private.products (slug, name_en, name_ta, pack_size, category, enabled)
values
  ('available', 'Available', 'உள்ளது', '1 kg', 'pantry', true),
  ('out-of-stock', 'Out of stock', 'கையிருப்பில் இல்லை', '1 kg', 'pantry', true),
  ('disabled-product', 'Disabled product', 'முடக்கப்பட்டது', '1 kg', 'pantry', false),
  ('disabled-listing', 'Disabled listing', 'முடக்கப்பட்டது', '1 kg', 'pantry', true);

insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
select 'ramanathapuram-city-center', id, 4500,
  case when slug = 'out-of-stock' then 0 else 1 end, slug <> 'disabled-listing'
from zooget_private.products
where slug in ('available', 'out-of-stock', 'disabled-product', 'disabled-listing');

select results_eq(
  $$select slug, price_paise from public.storefront_catalog_v1('ramanathapuram-city-center')$$,
  $$values ('available'::text, 4500::integer)$$,
  'The public catalog lists only enabled products with available stock at the requested hub'
);
select is_empty(
  $$select * from public.storefront_catalog_v1('unknown-hub')$$,
  'An unknown hub exposes no catalog'
);

select * from finish();
rollback;
