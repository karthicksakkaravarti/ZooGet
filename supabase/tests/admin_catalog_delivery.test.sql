begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(39);

select ok((select bool_and(
  has_function_privilege('authenticated', signature, 'EXECUTE')
  and not has_function_privilege('anon', signature, 'EXECUTE')
  and not has_function_privilege('service_role', signature, 'EXECUTE'))
  from (values ('public.admin_hub_access_v1(text)'), ('public.admin_catalog_v1(text)'),
    ('public.admin_save_product_v1(text,jsonb)'), ('public.admin_delivery_area_v1(text)'),
    ('public.admin_save_delivery_area_v1(text,jsonb)')) as functions(signature)),
  'Only authenticated callers may execute admin endpoints');
select ok(not has_schema_privilege('authenticated', 'zooget_private', 'USAGE'),
  'Authenticated clients have no direct access to private tables');

with fixture_users as (
  insert into auth.users(id) values
    ('51000000-0000-4000-8000-000000000001'),
    ('51000000-0000-4000-8000-000000000002'),
    ('51000000-0000-4000-8000-000000000003'),
    ('51000000-0000-4000-8000-000000000004')
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;
insert into zooget_private.hubs(slug, city_slug, name_en, name_ta)
values ('admin-test-other-hub', 'ramanathapuram', 'Other', 'மற்றவை');
insert into zooget_private.hub_staff_memberships(hub_slug,user_id,role,active) values
  ('ramanathapuram-city-center','51000000-0000-4000-8000-000000000001','admin',true),
  ('ramanathapuram-city-center','51000000-0000-4000-8000-000000000002','picker',true),
  ('ramanathapuram-city-center','51000000-0000-4000-8000-000000000003','admin',false);

create temporary table admin_cases (label text primary key, payload jsonb not null);
grant select, insert on admin_cases to authenticated;
insert into admin_cases values
  ('product_input', '{"slug":"admin-test-rice","name_en":"Test rice","name_ta":"சோதனை அரிசி",
    "pack_size":"1 kg","category":"pantry","price_paise":4500,"available_units":8,"enabled":true}'),
  ('polygon', '{"type":"Polygon","coordinates":[[[78.82,9.36],[78.84,9.36],[78.84,9.38],[78.82,9.38],[78.82,9.36]]]}');

set local role authenticated;
set local request.jwt.claim.sub = '51000000-0000-4000-8000-000000000002';
select is(public.admin_hub_access_v1('ramanathapuram-city-center'), false, 'Picker cannot access admin controls');
select throws_ok($$select public.admin_catalog_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Picker cannot read private catalog');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload from admin_cases where label = 'product_input'))$$,
  'P0001', 'forbidden', 'Picker cannot write catalog');
select throws_ok($$select public.admin_save_delivery_area_v1('ramanathapuram-city-center', '{}'::jsonb)$$,
  'P0001', 'forbidden', 'Picker cannot write coverage');
set local request.jwt.claim.sub = '51000000-0000-4000-8000-000000000003';
select is(public.admin_hub_access_v1('ramanathapuram-city-center'), false, 'Inactive admin cannot manage the hub');
set local request.jwt.claim.sub = '51000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(public.admin_hub_access_v1('ramanathapuram-city-center'), true, 'Active admin can manage the pilot hub');
select is(public.admin_hub_access_v1('admin-test-other-hub'), false, 'An admin cannot manage another hub');
select throws_ok($$select public.hub_fulfillment_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Catalog administration confers no fulfillment queue access');
select is(public.admin_catalog_v1('ramanathapuram-city-center'), '[]'::jsonb, 'Admin reads an empty hub catalog');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"price_paise":10.5}'::jsonb from admin_cases where label = 'product_input'))$$,
  'P0001', 'invalid_product', 'Reject fractional paise');
insert into admin_cases values ('product_created', public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload from admin_cases where label = 'product_input')));
select is(public.admin_catalog_v1('ramanathapuram-city-center'),
  (select jsonb_build_array(payload) from admin_cases where label = 'product_created'),
  'New product, price, and stock are saved in one write');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload from admin_cases where label = 'product_input'))$$,
  'P0001', 'duplicate_slug', 'The same slug cannot create another product');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"slug":"renamed-rice"}'::jsonb from admin_cases where label = 'product_created'))$$,
  'P0001', 'invalid_product', 'Editing preserves the product slug');
insert into admin_cases values ('product_updated', public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"price_paise":5500,"available_units":10}'::jsonb from admin_cases where label = 'product_created')));
select ok((select payload @> '{"price_paise":5500,"available_units":10}' from admin_cases where label = 'product_updated'),
  'Admin edits price and on-hand quantity');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload from admin_cases where label = 'product_created'))$$,
  'P0001', 'stale_product', 'An older product revision cannot overwrite a newer one');

insert into admin_cases values ('area_empty', public.admin_delivery_area_v1('ramanathapuram-city-center'));
select ok((select payload @> '{"polygon":null,"enabled":false,"legacy_active_zones":0}'
  from admin_cases where label = 'area_empty'), 'Delivery area starts closed');
select throws_ok($$select public.admin_save_delivery_area_v1('ramanathapuram-city-center',
  (select payload || '{"polygon":{"type":"Polygon","coordinates":[[[78.82,9.36],[78.84,9.38],[78.84,9.36],[78.82,9.38],[78.82,9.36]]]},"enabled":true}'
  from admin_cases where label = 'area_empty'))$$,
  'P0001', 'invalid_polygon', 'Reject a polygon with intersecting sides');
select throws_ok($$select public.admin_save_delivery_area_v1('ramanathapuram-city-center',
  (select payload || '{"enabled":true}' from admin_cases where label = 'area_empty'))$$,
  'P0001', 'invalid_polygon', 'Cannot enable delivery without a polygon');
insert into admin_cases values ('area_draft', public.admin_save_delivery_area_v1('ramanathapuram-city-center',
  jsonb_build_object('polygon', (select payload from admin_cases where label = 'polygon'),
    'enabled', false, 'revision', (select payload->>'revision' from admin_cases where label = 'area_empty'))));
select is((select serviceable from public.check_serviceability_v1(9.37, 78.83)), false,
  'Saving a draft does not open delivery');
select throws_ok($$select public.admin_save_delivery_area_v1('ramanathapuram-city-center',
  (select payload from admin_cases where label = 'area_empty'))$$,
  'P0001', 'stale_area', 'An older delivery area revision cannot overwrite a newer one');

reset role;
insert into zooget_private.service_zones(id,hub_slug,area,enabled) values (
  '52000000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78.81 9.35,78.85 9.35,78.85 9.39,78.81 9.39,78.81 9.35))',4326),true);
update zooget_private.hubs set enabled = true where slug = 'ramanathapuram-city-center';
set local role authenticated;
insert into admin_cases values ('area_legacy_draft', public.admin_save_delivery_area_v1('ramanathapuram-city-center',
  public.admin_delivery_area_v1('ramanathapuram-city-center') || '{"enabled":false}'::jsonb));
select is((select serviceable from public.check_serviceability_v1(9.37, 78.83)), true,
  'Saving a draft preserves a previously serving hub and its legacy coverage');
select throws_ok($$select public.admin_save_delivery_area_v1('ramanathapuram-city-center',
  (select payload || '{"enabled":true}' from admin_cases where label = 'area_legacy_draft'))$$,
  'P0001', 'legacy_zones_active', 'Opening the pilot cannot unexpectedly activate overlapping legacy coverage');
select is((public.admin_delivery_area_v1('ramanathapuram-city-center')->>'legacy_active_zones')::integer, 1,
  'A failed publication preserves the legacy zone');

reset role;
update zooget_private.service_zones set enabled = false where id = '52000000-0000-4000-8000-000000000001';
set local role authenticated;
insert into admin_cases values ('area_enabled', public.admin_save_delivery_area_v1('ramanathapuram-city-center',
  (select payload || '{"enabled":true}' from admin_cases where label = 'area_legacy_draft')));
select is((select serviceable from public.check_serviceability_v1(9.37, 78.83)), true,
  'The customer app sees enabled coverage inside the admin polygon');
select is((select serviceable from public.check_serviceability_v1(9.36, 78.82)), true,
  'The customer app accepts a point on the delivery boundary');
select is((select serviceable from public.check_serviceability_v1(9.35, 78.83)), false,
  'The customer app rejects a point outside the enabled polygon');
select results_eq($$select slug, price_paise from public.storefront_catalog_v1('ramanathapuram-city-center')$$,
  $$values ('admin-test-rice'::text, 5500)$$, 'Existing customer RPC reads the product and price saved by the admin');

reset role;
select is((select checkout_enabled from zooget_private.hubs where slug = 'ramanathapuram-city-center'), false,
  'Opening coverage leaves checkout independently disabled');
update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';

set local role authenticated;
set local request.jwt.claim.sub = '51000000-0000-4000-8000-000000000004';
select lives_ok($$select * from public.reserve_checkout_v1(9.37,78.83,
  jsonb_build_array(jsonb_build_object('product_id',
    (select payload->>'id' from admin_cases where label = 'product_created'), 'quantity',2)),
  '53000000-0000-4000-8000-000000000001')$$, 'Create a real active checkout hold for this product');

set local request.jwt.claim.sub = '51000000-0000-4000-8000-000000000001';
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"available_units":1}' from admin_cases where label = 'product_updated'))$$,
  'P0001','insufficient_stock','Stock cannot fall below active holds');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"enabled":false}' from admin_cases where label = 'product_updated'))$$,
  'P0001','insufficient_stock','Hiding a product cannot invalidate an existing hold');

reset role;
-- This is the same inventory column updated on a successful capture.
update zooget_private.hub_catalog set available_units = 9
where product_id = (select (payload->>'id')::uuid from admin_cases where label = 'product_created');
set local role authenticated;
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload from admin_cases where label = 'product_updated'))$$,
  'P0001','stale_product','A change to stock outside the portal invalidates the prior revision');

reset role;
insert into zooget_private.hub_catalog(hub_slug,product_id,price_paise,available_units,enabled)
select 'admin-test-other-hub', (payload->>'id')::uuid, 5200, 20, true
from admin_cases where label = 'product_created';
set local role authenticated;
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  public.admin_catalog_v1('ramanathapuram-city-center')->0 || '{"name_en":"Shared rename"}'::jsonb)$$,
  'P0001','product_shared','An admin cannot rename a product shared with another hub');
select lives_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  public.admin_catalog_v1('ramanathapuram-city-center')->0 || '{"price_paise":6000}'::jsonb)$$,
  'Per-hub pricing still works for shared products');
select lives_ok($$select public.admin_save_delivery_area_v1('ramanathapuram-city-center',
  public.admin_delivery_area_v1('ramanathapuram-city-center') || '{"enabled":false}'::jsonb)$$,
  'Admin can pause delivery while retaining the saved polygon');
select is((select serviceable from public.check_serviceability_v1(9.37, 78.83)), false,
  'Pausing coverage closes delivery for the customer app');
reset role;
select is((select checkout_enabled from zooget_private.hubs where slug = 'ramanathapuram-city-center'), true,
  'Pausing coverage leaves the prior checkout setting intact');

select * from finish();
rollback;
