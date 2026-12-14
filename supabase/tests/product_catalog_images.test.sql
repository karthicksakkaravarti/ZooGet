begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(22);

select ok(
  has_function_privilege('anon', 'public.storefront_catalog_v2(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.storefront_catalog_v2(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.admin_save_product_v1(text,jsonb)', 'EXECUTE'),
  'Customers can read the photo catalog and only authenticated callers can reach admin save'
);

insert into auth.users(id) values
  ('a3500000-0000-4000-8000-000000000001'),
  ('a3500000-0000-4000-8000-000000000002');
insert into zooget_private.hub_staff_memberships(hub_slug, user_id, role, active) values
  ('ramanathapuram-city-center', 'a3500000-0000-4000-8000-000000000001', 'admin', true),
  ('ramanathapuram-city-center', 'a3500000-0000-4000-8000-000000000002', 'picker', true);
update zooget_private.hubs set enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.hubs(slug, city_slug, name_en, name_ta, enabled)
values ('image-test-other-hub', 'ramanathapuram', 'Other', 'மற்றவை', true);

create temporary table image_cases (label text primary key, payload jsonb not null);
grant select, insert on image_cases to authenticated;
insert into image_cases values ('image_input', '{
  "slug":"image-test-rice","name_en":"Test rice","name_ta":"சோதனை அரிசி",
  "pack_size":"1 kg","category":"pantry","price_paise":4500,"available_units":8,"enabled":true,
  "image_url":"https://photos.example.com/catalog/ponni%20rice.webp"
}');

set local role authenticated;
set local request.jwt.claim.sub = 'a3500000-0000-4000-8000-000000000002';
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload from image_cases where label = 'image_input'))$$,
  'P0001', 'forbidden', 'A picker cannot add catalog photography');

set local request.jwt.claim.sub = 'a3500000-0000-4000-8000-000000000001';
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":42}' from image_cases where label = 'image_input'))$$,
  'P0001', 'invalid_product_image', 'An image URL must be a string or null');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":"http://photos.example.com/photo.webp"}' from image_cases where label = 'image_input'))$$,
  'P0001', 'invalid_product_image', 'An insecure URL is rejected');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":"https://photos.example.com/photo.webp?token=private"}'
    from image_cases where label = 'image_input'))$$,
  'P0001', 'invalid_product_image', 'A signed or query-based URL is rejected');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":"https://admin:secret@photos.example.com/photo.webp"}'
    from image_cases where label = 'image_input'))$$,
  'P0001', 'invalid_product_image', 'URL credentials are rejected');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":"https://photos.example.com/photo.webp#part"}'
    from image_cases where label = 'image_input'))$$,
  'P0001', 'invalid_product_image', 'Image URL fragments are rejected');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":"https://images.Internal/photo.webp"}' from image_cases where label = 'image_input'))$$,
  'P0001', 'invalid_product_image', 'A local DNS suffix is rejected');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":"https://127.0.0.1/photo.webp"}' from image_cases where label = 'image_input'))$$,
  'P0001', 'invalid_product_image', 'An IP literal is rejected');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || jsonb_build_object('image_url', 'https://photos.example.com/' || repeat('x', 512))
    from image_cases where label = 'image_input'))$$,
  'P0001', 'invalid_product_image', 'The public product photo path is bounded');
select is(public.admin_catalog_v1('ramanathapuram-city-center'), '[]'::jsonb,
  'Rejected image values leave no product or stock row');

insert into image_cases values ('image_created', public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload from image_cases where label = 'image_input')));
select is(
  (public.admin_catalog_v1('ramanathapuram-city-center')->0)->>'image_url',
  'https://photos.example.com/catalog/ponni%20rice.webp',
  'Admin reads the saved product photo'
);
select ok(not ((select to_jsonb(row) from public.storefront_catalog_v1('ramanathapuram-city-center') as row) ? 'image_url'),
  'The v1 catalog response stays compatible with released apps');
select results_eq(
  $$select slug, price_paise, image_url from public.storefront_catalog_v2('ramanathapuram-city-center')$$,
  $$values ('image-test-rice'::text, 4500, 'https://photos.example.com/catalog/ponni%20rice.webp'::text)$$,
  'The new customer endpoint reads the public photo alongside its SKU and price'
);
select is_empty($$select * from public.storefront_catalog_v2('image-test-other-hub')$$,
  'A hub without a listing does not expose a product photo');

insert into image_cases values ('legacy_update', public.admin_save_product_v1('ramanathapuram-city-center',
  (select (payload - 'image_url') || '{"price_paise":4600}' from image_cases where label = 'image_created')));
select ok((select payload @> '{"price_paise":4600,"image_url":"https://photos.example.com/catalog/ponni%20rice.webp"}'
  from image_cases where label = 'legacy_update'), 'An older editor preserves the photo when changing a price');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":null}' from image_cases where label = 'image_created'))$$,
  'P0001', 'stale_product', 'A stale editor cannot overwrite the image');

reset role;
insert into zooget_private.hub_catalog(hub_slug, product_id, price_paise, available_units, enabled)
select 'image-test-other-hub', (payload->>'id')::uuid, 4600, 8, true from image_cases where label = 'legacy_update';
set local role authenticated;
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"image_url":null}' from image_cases where label = 'legacy_update'))$$,
  'P0001', 'product_shared', 'A hub admin cannot change cross-hub metadata for a shared SKU');
reset role;
delete from zooget_private.hub_catalog where hub_slug = 'image-test-other-hub';

set local role authenticated;
insert into image_cases values ('image_hidden', public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"enabled":false}' from image_cases where label = 'legacy_update')));
select is_empty($$select * from public.storefront_catalog_v2('ramanathapuram-city-center')$$,
  'A hidden product exposes no photo through the customer catalog');

insert into image_cases values ('image_cleared', public.admin_save_product_v1('ramanathapuram-city-center',
  (select payload || '{"enabled":true,"image_url":null}' from image_cases where label = 'image_hidden')));
select ok((select payload @> '{"enabled":true,"image_url":null}' from image_cases where label = 'image_cleared'),
  'The admin can remove a photo without removing its product');

set local role anon;
select results_eq(
  $$select slug, image_url from public.storefront_catalog_v2('ramanathapuram-city-center')$$,
  $$values ('image-test-rice'::text, null::text)$$,
  'The catalog keeps a shop item visible when it has no photo'
);

reset role;
update zooget_private.hub_catalog set available_units = 0 where hub_slug = 'ramanathapuram-city-center';
select is_empty($$select * from public.storefront_catalog_v2('ramanathapuram-city-center')$$,
  'The photo catalog still excludes out-of-stock items');

select * from finish();
rollback;
