begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(22);

insert into auth.users(id) values ('43000000-0000-4000-8000-000000000001'), ('43000000-0000-4000-8000-000000000002');
insert into zooget_private.hub_staff_memberships(hub_slug,user_id,role,active)
values ('ramanathapuram-city-center','43000000-0000-4000-8000-000000000001','admin',true);
update zooget_private.hubs set enabled=true where slug='ramanathapuram-city-center';

insert into zooget_private.products(id,slug,name_en,name_ta,pack_size,category,enabled) values
  ('43000000-0000-4000-8000-000000000010','pack-test-red-gram','Red gram','துவரம் பருப்பு','500 g','pantry',true),
  ('43000000-0000-4000-8000-000000000020','pack-test-green-gram','Green gram','பாசிப் பருப்பு','250 g','pantry',true);
insert into zooget_private.hub_catalog(hub_slug,product_id,price_paise,available_units,enabled) values
  ('ramanathapuram-city-center','43000000-0000-4000-8000-000000000010',7500,12,true),
  ('ramanathapuram-city-center','43000000-0000-4000-8000-000000000020',4600,0,false);

create temporary table pack_test_snapshots (name text primary key, value jsonb not null);
grant select,insert on pack_test_snapshots to authenticated;

create function pg_temp.pack_product(p_product_id uuid default '43000000-0000-4000-8000-000000000010')
returns jsonb language sql as $$
  select public.admin_catalog_pack_v1('ramanathapuram-city-center', p_product_id)
$$;

create function pg_temp.save_pack(p_mrp integer, p_en text, p_ta text, p_source text, p_snapshot text default 'initial')
returns jsonb language sql as $$
  select public.admin_save_catalog_pack_v1('ramanathapuram-city-center',
    '43000000-0000-4000-8000-000000000010',(select (value->>'revision')::uuid from pack_test_snapshots where name=p_snapshot),
    p_mrp,p_en,p_ta,p_source)
$$;

select ok(has_function_privilege('anon','public.storefront_catalog_v4(text)','execute')
  and not has_function_privilege('anon','public.admin_catalog_pack_v1(text,uuid)','execute')
  and has_function_privilege('authenticated','public.admin_catalog_pack_v1(text,uuid)','execute')
  and not has_function_privilege('anon','public.admin_save_catalog_pack_v1(text,uuid,uuid,integer,text,text,text)','execute')
  and has_function_privilege('authenticated','public.admin_save_catalog_pack_v1(text,uuid,uuid,integer,text,text,text)','execute')
  and not has_function_privilege('authenticated','zooget_private.normalize_catalog_pack_label(text)','execute'),
  'Shoppers can fetch the v4 catalog, while staff verification remains gated');

set local role anon;
select is((select jsonb_build_array(printed_mrp_paise,label_en,label_ta) from public.storefront_catalog_v4('ramanathapuram-city-center')
  where slug='pack-test-red-gram'),'[null,null,null]'::jsonb,'Previously installed catalog rows retain null disclosure fields');
select is((select count(*) from public.storefront_catalog_v4('ramanathapuram-city-center') where slug='pack-test-green-gram'),
  0::bigint,'V4 excludes hidden drafts');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '43000000-0000-4000-8000-000000000002';
set local request.jwt.claims = '{"aal":"aal1"}';
select throws_ok($$select pg_temp.pack_product()$$,'P0001','forbidden','A buyer cannot open the staff record');
select throws_ok($$select pg_temp.save_pack(8000,null,null,'QA-PACK-001')$$,'P0001','forbidden','A buyer cannot verify a printed MRP');
set local request.jwt.claim.sub = '43000000-0000-4000-8000-000000000001';

insert into pack_test_snapshots values ('initial',pg_temp.pack_product());
select throws_ok($$select pg_temp.save_pack(8000,'Label',null,'QA-PACK-001')$$,
  'P0001','invalid_catalog_pack','Labels must be provided in both languages');
select throws_ok($$select pg_temp.save_pack(8000,U&'Bad\0085text','பொதி','QA-PACK-001')$$,
  'P0001','invalid_catalog_pack','Disallowed control codes cannot be published');
select throws_ok($$select pg_temp.save_pack(8000,repeat('அ',1001),'பொதி','QA-PACK-001')$$,
  'P0001','invalid_catalog_pack','Each label is limited to 1000 Unicode code points');
select throws_ok($$select pg_temp.save_pack(8000,null,null,'https://example.test/secret?token=x')$$,
  'P0001','invalid_catalog_pack','The source must be an internal reference code');
select throws_ok($$select pg_temp.save_pack(7499,null,null,'QA-PACK-001')$$,
  'P0001','printed_price_conflict','A cap below the already listed unit price fails');

insert into pack_test_snapshots values ('labels',pg_temp.save_pack(null,U&' Cafe\0301 gram\000A500 g ','பொதி விவரம்','QA-PACK-001'));
select ok((select value->'printed_mrp_paise'='null'::jsonb
  and value->>'label_en'=E'Café gram\n500 g' and value->>'label_ta'='பொதி விவரம்'
  and value->>'evidence_reference'='QA-PACK-001' and value->>'verified_at' is not null
  from pack_test_snapshots where name='labels'),'Label-only verification records normalized bilingual details and a private source');
select is(pg_temp.save_pack(null,E'Café gram\n500 g','பொதி விவரம்','QA-PACK-001'),
  (select value from pack_test_snapshots where name='labels'),'An exact retry returns the original revision and verification time');
select throws_ok($$select pg_temp.save_pack(null,'Different','பொதி','QA-PACK-001')$$,
  'P0001','stale_product','A stale session cannot replace the current verification');

insert into pack_test_snapshots values ('mrp',pg_temp.save_pack(8000,null,null,'QA-PACK-002','labels'));
select ok((select value->>'printed_mrp_paise'='8000' and value->'label_en'='null'::jsonb
  and value->'label_ta'='null'::jsonb from pack_test_snapshots where name='mrp'),'An approved printed price may be recorded on its own');
select throws_ok($$select pg_temp.save_pack(null,'Label','பொதி','QA-PACK-003','mrp')$$,
  'P0001','printed_price_required','A normal disclosure edit cannot erase a verified price cap');
select throws_ok($$select public.admin_save_product_v1('ramanathapuram-city-center',(
    select r || '{"price_paise":8001}'::jsonb from jsonb_array_elements(public.admin_catalog_v1('ramanathapuram-city-center')) r
    where r->>'slug'='pack-test-red-gram'
  ))$$, '23514', null, 'The existing catalog editor cannot raise the selling price above MRP');

insert into pack_test_snapshots values ('final',pg_temp.save_pack(8000,'Approved details','சரிபார்த்த விவரம்','QA-PACK-004','mrp'));
select ok((select r.available_units=12 and r.enabled and r.price_paise=7500
  from jsonb_to_recordset(public.admin_catalog_v1('ramanathapuram-city-center'))
    r(id uuid,available_units int,enabled bool,price_paise int)
  where r.id='43000000-0000-4000-8000-000000000010'), 'Disclosure verification preserves the listed price, stock and visibility');
reset role;

select ok((select pack_verified_by='43000000-0000-4000-8000-000000000001' and pack_verified_at is not null
  from zooget_private.hub_catalog where hub_slug='ramanathapuram-city-center'
    and product_id='43000000-0000-4000-8000-000000000010'),'Verification records the real staff identity privately');

set local role anon;
select ok((select printed_mrp_paise=8000 and label_en='Approved details' and label_ta='சரிபார்த்த விவரம்'
  and (to_jsonb(v)-'printed_mrp_paise'-'label_en'-'label_ta') =
  (select to_jsonb(old) from public.storefront_catalog_v3('ramanathapuram-city-center') old where old.slug=v.slug)
  from public.storefront_catalog_v4('ramanathapuram-city-center') v where v.slug='pack-test-red-gram'),
  'Shopper v4 exposes only approved pack fields in addition to v3');
reset role;

select zooget_private.designate_production_pilot();
set local role authenticated;
select throws_ok($$select pg_temp.pack_product()$$,'P0001','forbidden','Paid pilot reads require verified admin MFA');
select throws_ok($$select pg_temp.save_pack(8000,'New details','விவரம்','QA-PACK-005','final')$$,'42501','mfa_required',
  'Paid pilot writes require verified admin MFA');
set local request.jwt.claims = '{"aal":"aal2"}';
select is(pg_temp.save_pack(8000,'New details','விவரம்','QA-PACK-005','final')->>'label_en',
  'New details','A verified pilot admin can correct the bilingual label');
reset role;

select * from finish();
rollback;
