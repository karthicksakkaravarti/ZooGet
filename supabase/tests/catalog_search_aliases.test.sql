begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(21);

insert into auth.users(id) values ('42400000-0000-4000-8000-000000000001');
insert into zooget_private.hub_staff_memberships(hub_slug,user_id,role,active)
values ('ramanathapuram-city-center','42400000-0000-4000-8000-000000000001','admin',true);
insert into zooget_private.hubs(slug,city_slug,name_en,name_ta,enabled)
values ('alias-test-other-hub','ramanathapuram','Other hub','மற்ற மையம்',true);
update zooget_private.hubs set enabled=true where slug='ramanathapuram-city-center';
insert into zooget_private.products(id,slug,name_en,name_ta,pack_size,category,image_url,enabled) values
  ('42400000-0000-4000-8000-000000000010','alias-test-visible','Red gram','துவரம் பருப்பு','1 kg','pantry','https://photos.example.com/gram.webp',true),
  ('42400000-0000-4000-8000-000000000020','alias-test-draft','Green gram','பாசிப் பருப்பு','500 g','pantry',null,true),
  ('42400000-0000-4000-8000-000000000030','alias-test-sold-out','Black gram','உளுந்து','500 g','pantry',null,true);
insert into zooget_private.hub_catalog(hub_slug,product_id,price_paise,available_units,enabled,aliases_en) values
  ('ramanathapuram-city-center','42400000-0000-4000-8000-000000000010',8500,12,true,'{}'),
  ('ramanathapuram-city-center','42400000-0000-4000-8000-000000000020',6000,0,false,array['Hidden moong']),
  ('ramanathapuram-city-center','42400000-0000-4000-8000-000000000030',9200,0,true,array['Sold out urad']),
  ('alias-test-other-hub','42400000-0000-4000-8000-000000000010',8700,15,true,array['Other hub red gram']);

create temporary table alias_revision(initial uuid, updated jsonb);
insert into alias_revision(initial) select admin_revision from zooget_private.hub_catalog
where hub_slug='ramanathapuram-city-center' and product_id='42400000-0000-4000-8000-000000000010';
grant select,update on alias_revision to authenticated;

create function pg_temp.save_search_aliases(p_aliases text[])
returns jsonb language sql as $$
  select public.admin_save_catalog_aliases_v1('ramanathapuram-city-center',
    '42400000-0000-4000-8000-000000000010',(select initial from alias_revision),p_aliases,array['துவரம்'])
$$;

select ok(has_function_privilege('anon','public.storefront_catalog_v3(text)','execute')
  and has_function_privilege('authenticated','public.admin_catalog_aliases_v1(text,uuid)','execute')
  and has_function_privilege('authenticated','public.admin_save_catalog_aliases_v1(text,uuid,uuid,text[],text[])','execute')
  and not has_function_privilege('anon','public.admin_catalog_aliases_v1(text,uuid)','execute')
  and not has_function_privilege('anon','public.admin_save_catalog_aliases_v1(text,uuid,uuid,text[],text[])','execute')
  and not has_function_privilege('authenticated','zooget_private.normalize_catalog_aliases(text[])','execute'),
  'Only shopper reads are available anonymously and normalization stays private');

set local role anon;
select is((select jsonb_build_array(aliases_en,aliases_ta) from public.storefront_catalog_v3('ramanathapuram-city-center')
  where slug='alias-test-visible'),'[[],[]]'::jsonb,'Existing rows have two empty alias arrays');
select is((select count(*) from public.storefront_catalog_v3('ramanathapuram-city-center')
  where slug in ('alias-test-draft','alias-test-sold-out')),0::bigint,'Hidden and sold-out aliases stay out of the catalog');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '42400000-0000-4000-8000-000000000001';
set local request.jwt.claims = '{"aal":"aal1"}';
select is(public.admin_catalog_aliases_v1('ramanathapuram-city-center','42400000-0000-4000-8000-000000000010')->'aliases_en',
  '[]'::jsonb,'An active staging admin can read the selected product aliases');
select throws_ok($$select public.admin_catalog_aliases_v1('alias-test-other-hub','42400000-0000-4000-8000-000000000010')$$,
  'P0001','forbidden','A city-center admin cannot read other hub aliases through the admin route');
select throws_ok($$select public.admin_save_catalog_aliases_v1('alias-test-other-hub',
  '42400000-0000-4000-8000-000000000010',(select initial from alias_revision),array['Dal'],'{}')$$,
  'P0001','forbidden','A city-center admin cannot change other hub aliases');

select throws_ok($$select pg_temp.save_search_aliases(array['Toor Dal','toor dal'])$$,
  'P0001','invalid_catalog_aliases','Case variants of an alias are duplicates');
select throws_ok($$select pg_temp.save_search_aliases(array['CAFÉ',U&'cafe\0301'])$$,
  'P0001','invalid_catalog_aliases','Accented uppercase and decomposed forms share a key on every database locale');
select throws_ok($$select pg_temp.save_search_aliases(array[U&'bad\0085alias'])$$,
  'P0001','invalid_catalog_aliases','Controls within an alias are rejected');
select throws_ok($$select pg_temp.save_search_aliases(array(select n::text from generate_series(1,9) n))$$,
  'P0001','invalid_catalog_aliases','Each language has at most eight aliases');
select throws_ok($$select pg_temp.save_search_aliases(array[repeat('அ',81)])$$,
  'P0001','invalid_catalog_aliases','Length is measured in Unicode code points');
select throws_ok($$select pg_temp.save_search_aliases(array[null::text])$$,
  'P0001','invalid_catalog_aliases','A null array element is rejected');

update alias_revision set updated=pg_temp.save_search_aliases(array['  Toor Dal  ',U&'Cafe\0301 gram']);
select ok((select updated->'aliases_en'='["Toor Dal","Café gram"]'::jsonb
  and updated->'aliases_ta'='["துவரம்"]'::jsonb and updated->>'revision' <> initial::text from alias_revision),
  'An admin saves trimmed NFC aliases and receives a new revision');
select is(pg_temp.save_search_aliases(array['Toor Dal','Café gram']),
  (select updated from alias_revision),'An exact retry after a lost response preserves the new revision');
select throws_ok($$select pg_temp.save_search_aliases(array['Overwrite'])$$,
  'P0001','stale_product','A stale editor cannot overwrite the current aliases');
reset role;

set local role anon;
select is((select jsonb_build_array(aliases_en,aliases_ta) from public.storefront_catalog_v3('ramanathapuram-city-center')
  where slug='alias-test-visible'),'[["Toor Dal","Café gram"],["துவரம்"]]'::jsonb,'Published products return both alias lists');
select is((select to_jsonb(c)-'aliases_en'-'aliases_ta' from public.storefront_catalog_v3('ramanathapuram-city-center') c where slug='alias-test-visible'),
  (select to_jsonb(c) from public.storefront_catalog_v2('ramanathapuram-city-center') c where slug='alias-test-visible'),
  'V3 preserves the previously public product, price, photo and pack');
select is((select to_jsonb(aliases_en) from public.storefront_catalog_v3('alias-test-other-hub') where slug='alias-test-visible'),
  '["Other hub red gram"]'::jsonb,'The same SKU can have different hub-specific aliases');
reset role;

select zooget_private.designate_production_pilot();
set local role authenticated;
select throws_ok($$select public.admin_catalog_aliases_v1('ramanathapuram-city-center','42400000-0000-4000-8000-000000000010')$$,
  'P0001','forbidden','Designated pilot reads require verified admin MFA');
select throws_ok($$select pg_temp.save_search_aliases(array['Toor Dal'])$$,
  '42501','mfa_required','Designated pilot writes require verified admin MFA');
set local request.jwt.claims = '{"aal":"aal2"}';
select is(public.admin_save_catalog_aliases_v1('ramanathapuram-city-center',
  '42400000-0000-4000-8000-000000000010',(select (updated->>'revision')::uuid from alias_revision),'{}','{}')->'aliases_ta',
  '[]'::jsonb,'Verified pilot admins can clear both lists');
reset role;

select * from finish();
rollback;
