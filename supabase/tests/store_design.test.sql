begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select ok((select bool_and(has_function_privilege('authenticated', rpc, 'execute')
    and not has_function_privilege('anon', rpc, 'execute')
    and not has_function_privilege('service_role', rpc, 'execute'))
  from unnest(array['public.storefront_home_v2(text)', 'public.admin_home_v2(text)',
    'public.admin_publish_home_v2(text,integer,jsonb)', 'public.admin_undo_home_v2(text,integer)']) rpc),
  'Only authenticated sessions can call the Home RPCs');
select ok((select relrowsecurity from pg_class where oid = 'zooget_private.store_design_revisions'::regclass)
  and (select bool_and(not has_table_privilege(r, 'zooget_private.store_design_revisions', 'select,insert,update,delete')
    and not has_function_privilege(r, 'zooget_private.validate_store_design(text,jsonb)', 'execute')
    and not has_function_privilege(r, 'zooget_private.write_store_design_revision(text,integer,jsonb,boolean)', 'execute'))
    from unnest(array['anon','authenticated','service_role']) r),
  'RLS is enabled and no API role can use private history or helpers');

create function pg_temp.hid(n integer) returns uuid language sql immutable as $$
  select ('460a0000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;
create function pg_temp.home_login(n integer, aal text default 'aal1') returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.hid(n), 'role', 'authenticated', 'aal', aal)::text, true);
end;
$$;
select ok((select public and file_size_limit = 2097152 and allowed_mime_types = array['image/jpeg']
  from storage.buckets where id = 'storefront-media'),'Public delivery accepts only JPEGs up to 2 MiB');

create temporary table initial as select layout from zooget_private.store_design_revisions
  where hub_slug = 'ramanathapuram-city-center' and revision = 1;
grant select on initial to authenticated;
create function pg_temp.default_home() returns jsonb language sql stable as $$
  select layout from initial;
$$;
select is(pg_temp.default_home()->'schema','2'::jsonb,'The migrated layout uses schema 2');
select is(pg_temp.default_home()->>'themeId','winter','Default theme is winter');
select is(pg_temp.default_home()->>'defaultTabId','all','Customers start on All');
select is(jsonb_path_query_array(pg_temp.default_home(),'$.blocks[*].kind'),
  '["search","tabs","campaign","collections","shelf","grid"]'::jsonb,'Migrated section order matches V1');
select is(pg_temp.default_home()#>>'{blocks,2,ta}','குளிர்காலச் சலுகை','Migrated Tamil campaign copy');

create function pg_temp.custom_home() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'schema',2,'themeId','my-theme_2','defaultTabId','special',
    'themes',jsonb_build_array(jsonb_build_object('id','my-theme_2','name',repeat('அ',40),
      'header','#aAbbCC','rail','#0011AA','canvas','#eeeeee','ink','#090919','accent','#F9ABCD',
      'tile','#ca92d3','decoration','plain','radius',32)),
    'tabs',(layout->'tabs') || jsonb_build_array(jsonb_build_object('id','special','en','My picks','ta','சிறப்பு',
      'image',pg_temp.hid(42)||'.jpg','source','manual','icon','snacks','productIds',array[pg_temp.hid(2),pg_temp.hid(1)])),
    'blocks',jsonb_build_array(
      (layout#>'{blocks,2}') || jsonb_build_object('kind','banner','en','','ta','','image',pg_temp.hid(42)||'.jpg',
        'size',400,'target','special','background','#AABBcc','foreground','#FFFFFF','align','right'),
      (layout#>'{blocks,0}') || jsonb_build_object('kind','text','en','Good, news: today!','ta',repeat('அ',160)),
      (layout#>'{blocks,1}') || '{"kind":"spacer","size":8,"hidden":true}',
      (layout#>'{blocks,5}') || '{"id":"grid2","tabIds":["all","special"],"columns":1,"source":"manual"}',
      (layout#>'{blocks,5}') || jsonb_build_object('columns',3,'source','manual',
        'productIds',(select jsonb_agg(pg_temp.hid(n) order by n desc) from generate_series(101,200) n))
    )) from initial;
$$;

-- Single-property mutations start from the valid seed to test each rule independently.
create function pg_temp.change(path text[], value jsonb) returns jsonb language sql stable as $$
  select jsonb_set(pg_temp.default_home(),path,value);
$$;
create function pg_temp.many_items(key text, total integer) returns jsonb language sql stable as $$
  select jsonb_agg((pg_temp.default_home()->key->0) || jsonb_build_object('id','item-'||n)
    || case when key='blocks' then '{"kind":"grid"}'::jsonb else '{}'::jsonb end)
    from generate_series(1,total) n;
$$;

create function pg_temp.snapshot(rev integer, layout jsonb, can_undo boolean)
returns jsonb language sql immutable as $$
  select jsonb_build_object('revision',rev,'layout',layout,'canUndo',can_undo);
$$;

insert into auth.users(id) select pg_temp.hid(n) from generate_series(21,25) n;
insert into zooget_private.hubs(slug,city_slug,name_en,name_ta)
values ('other-home-hub','ramanathapuram','Other','மற்ற மையம்');
insert into zooget_private.hub_staff_memberships(hub_slug,user_id,role,active) values
  ('ramanathapuram-city-center',pg_temp.hid(21),'admin',true),
  ('ramanathapuram-city-center',pg_temp.hid(22),'admin',false),
  ('other-home-hub',pg_temp.hid(23),'admin',true),
  ('ramanathapuram-city-center',pg_temp.hid(24),'picker',true);
insert into zooget_private.products(id,slug,name_en,name_ta,pack_size,category,enabled)
select pg_temp.hid(n),'home-test-' || n,'Item ' || n,'பொருள் ' || n,'1 kg','pantry',true
from (select generate_series(1,14) union all select generate_series(101,201)) ids(n);
insert into zooget_private.hub_catalog(hub_slug,product_id,price_paise,available_units,enabled)
select case when n = 14 then 'other-home-hub' else 'ramanathapuram-city-center' end,
  pg_temp.hid(n),1000+n,case when n = 1 then 0 else 3 end,true from (select generate_series(1,14) union all select generate_series(101,201)) ids(n);
create temporary table before_publish as select * from zooget_private.hub_catalog;

set local role authenticated;
set local request.jwt.claims = '{}';
select throws_ok($$select public.storefront_home_v2('ramanathapuram-city-center')$$,
  'P0001','forbidden','An authenticated role without a subject cannot fetch Home');
set local request.jwt.claims = '{"sub":"460a0000-0000-4000-8000-000000000025","is_anonymous":true}';
select throws_ok($$select public.storefront_home_v2('ramanathapuram-city-center')$$,
  'P0001','forbidden','An anonymous Auth user cannot fetch Home');
select pg_temp.home_login(25);
select is(public.storefront_home_v2('ramanathapuram-city-center'),
  pg_temp.snapshot(1,pg_temp.default_home(),false),'Signed-in shoppers see only the published winter settings');
select throws_ok($$select public.storefront_home_v2('other-home-hub')$$,
  'P0001','forbidden','No cross-hub Home reads');
select throws_ok($$select public.admin_home_v2('ramanathapuram-city-center')$$,
  'P0001','forbidden','A shopper cannot open the editor');
select throws_ok($$select public.admin_publish_home_v2('ramanathapuram-city-center',1,null)$$,
  'P0001','forbidden','A shopper cannot publish or probe validation');
select throws_ok($$insert into storage.objects(bucket_id,name) values ('storefront-media',pg_temp.hid(42)||'.jpg')$$,
  '42501',null,'A shopper cannot upload');
select pg_temp.home_login(24);
select throws_ok($$select public.admin_undo_home_v2('ramanathapuram-city-center',1)$$,
  'P0001','forbidden','A picker cannot undo');
select throws_ok($$insert into storage.objects(bucket_id,name) values ('storefront-media',pg_temp.hid(42)||'.jpg')$$,
  '42501',null,'A picker cannot upload');
select pg_temp.home_login(22);
select throws_ok($$select public.admin_publish_home_v2('ramanathapuram-city-center',1,pg_temp.custom_home())$$,
  'P0001','forbidden','An inactive admin cannot publish');
select throws_ok($$insert into storage.objects(bucket_id,name) values ('storefront-media',pg_temp.hid(42)||'.jpg')$$,
  '42501',null,'An inactive admin cannot upload');
select pg_temp.home_login(23);
select throws_ok($$select public.admin_publish_home_v2('ramanathapuram-city-center',1,pg_temp.custom_home())$$,
  'P0001','forbidden','An admin from a different hub cannot publish here');
select throws_ok($$select public.admin_publish_home_v2('other-home-hub',1,pg_temp.custom_home())$$,
  'P0001','forbidden','The first release is confined to city center');

select throws_ok($$insert into storage.objects(bucket_id,name) values ('storefront-media',pg_temp.hid(42)||'.jpg')$$,
  '42501',null,'A different hub admin cannot upload');
set local request.jwt.claims = '{"sub":"460a0000-0000-4000-8000-000000000021","is_anonymous":true}';
select throws_ok($$select public.admin_publish_home_v2('ramanathapuram-city-center',1,pg_temp.default_home())$$,
  'P0001','forbidden','Anonymous authentication cannot publish, even with a membership');
select pg_temp.home_login(21);
select is(public.admin_home_v2('ramanathapuram-city-center'),pg_temp.snapshot(1,pg_temp.default_home(),false),
  'The editor receives a single versioned object');
select throws_ok($$select public.admin_undo_home_v2('ramanathapuram-city-center',1)$$,
  'P0001','nothing_to_undo','Cannot undo the initial publication');
select throws_ok($$select public.admin_publish_home_v2('ramanathapuram-city-center',null,pg_temp.custom_home())$$,
  'P0001','stale_revision','A revision is mandatory');

select throws_ok(format('insert into storage.objects(bucket_id,name) values (''storefront-media'',%L)',name),
  '42501',null,'Reject upload path ' || name) from (values
  ('hero.jpg'),(upper(pg_temp.hid(41)::text)||'.jpg'),('nested/'||pg_temp.hid(41)||'.jpg'),(pg_temp.hid(41)||'.svg')
) paths(name);
select lives_ok($$insert into storage.objects(bucket_id,name,metadata)
  values ('storefront-media',pg_temp.hid(42)||'.jpg','{"size":2097152,"mimetype":"image/jpeg"}')$$,
  'Admin can upload a JPEG under an immutable UUID key');
select is_empty($$select name from storage.objects where bucket_id='storefront-media'$$,
  'An upload does not grant bucket listing access');
select is_empty($$update storage.objects set name=pg_temp.hid(43)||'.jpg'
  where bucket_id='storefront-media' returning name$$,'Clients cannot overwrite a published file');
reset role;
-- Simulate incomplete or unusable objects. Storage itself enforces MIME and
-- size on HTTP uploads. Publishing must still validate stored metadata.
insert into storage.objects(bucket_id,name,metadata) values
  ('storefront-media',pg_temp.hid(43)||'.jpg',null),
  ('storefront-media',pg_temp.hid(44)||'.jpg','{"size":128,"mimetype":"image/svg+xml"}'),
  ('storefront-media',pg_temp.hid(45)||'.jpg','{"size":2097153,"mimetype":"image/jpeg"}');
set local role authenticated;

select throws_ok(format('select public.admin_publish_home_v2(''ramanathapuram-city-center'',1,%L::jsonb)', payload),
  'P0001','invalid_home_layout','Reject ' || problem)
from (values
  ('SQL null',null::jsonb),('JSON null','null'::jsonb),('non-object','[]'::jsonb),
  ('legacy schema',public.storefront_home_v1('ramanathapuram-city-center')->'layout'),
  ('missing key',pg_temp.default_home()-'blocks'),
  ('unexpected field',pg_temp.default_home() || '{"price":1}'),
  ('schema type',pg_temp.default_home() || '{"schema":"2"}'),
  ('empty themes',pg_temp.default_home() || '{"themes":[]}'),
  ('unlisted theme',pg_temp.default_home() || '{"themeId":"custom"}'),
  ('duplicate theme',pg_temp.change('{themes,1,id}','"winter"')),
  ('21 themes',pg_temp.default_home() || jsonb_build_object('themes',pg_temp.many_items('themes',21),'themeId','item-1')),
  ('unsupported palette field',pg_temp.change('{themes,0,price}','1')),
  ('palette missing color',pg_temp.change('{themes,0}',(pg_temp.default_home()#>'{themes,0}')-'ink')),
  ('malformed RGB',pg_temp.change('{themes,0,rail}','"#ff4"')),
  ('unsupported decoration',pg_temp.change('{themes,0,decoration}','"script"')),
  ('null theme color',pg_temp.change('{themes,0,header}','null')),
  ('radius 33',pg_temp.change('{themes,1,radius}','33')),
  ('fractional radius',pg_temp.change('{themes,1,radius}','1.5')),
  ('empty theme name',pg_temp.change('{themes,1,name}','""')),
  ('Unicode whitespace',pg_temp.change('{themes,1,name}',to_jsonb(chr(65279)||chr(160)))),
  ('41-character name',pg_temp.change('{themes,1,name}',to_jsonb(repeat('அ',41)))),
  ('null tabs',pg_temp.default_home() || '{"tabs":null}'),
  ('empty tabs',pg_temp.default_home() || '{"tabs":[]}'),
  ('25 tabs',pg_temp.default_home() || jsonb_build_object('tabs',pg_temp.many_items('tabs',25),'defaultTabId','item-1',
    'blocks',pg_temp.many_items('blocks',1))),
  ('unknown default tab',pg_temp.default_home() || '{"defaultTabId":"custom"}'),
  ('duplicate tab',pg_temp.change('{tabs,2,id}','"all"')),
  ('tab extras',pg_temp.change('{tabs,2,url}','"https://invalid.example"')),
  ('tab icon',pg_temp.change('{tabs,2,icon}','"random"')),
  ('unknown selector',pg_temp.change('{tabs,2,source}','"clearance"')),
  ('blank tab name',pg_temp.change('{tabs,2,ta}','"   "')),
  ('newline',pg_temp.change('{tabs,2,en}','"a\nb"')),
  ('C1 control',pg_temp.change('{tabs,2,ta}',to_jsonb('அ'||chr(133)))),
  ('line separator',pg_temp.change('{tabs,2,ta}',to_jsonb('அ'||chr(8232)))),
  ('paragraph separator',pg_temp.change('{tabs,2,en}',to_jsonb('a'||chr(8233)))),
  ('invalid ID character',pg_temp.change('{tabs,2,id}','"tab id"')),
  ('49-character ID',pg_temp.change('{tabs,2,id}',to_jsonb(repeat('b',49)))),
  ('numeric ID',pg_temp.change('{tabs,2,id}','5')),
  ('tab image URL',pg_temp.change('{tabs,2,image}','"https://invalid.example/unsafe.jpg"')),
  ('missing object',pg_temp.change('{tabs,2,image}',to_jsonb(pg_temp.hid(46)||'.jpg'))),
  ('unfinished upload',pg_temp.change('{blocks,0,image}',to_jsonb(pg_temp.hid(43)||'.jpg'))),
  ('incorrect MIME',pg_temp.change('{blocks,0,image}',to_jsonb(pg_temp.hid(44)||'.jpg'))),
  ('oversized image',pg_temp.change('{blocks,0,image}',to_jsonb(pg_temp.hid(45)||'.jpg'))),
  ('malformed product IDs',pg_temp.change('{tabs,2,productIds}','[null]')),
  ('unknown product',pg_temp.change('{tabs,2,productIds}',to_jsonb(array[pg_temp.hid(99)]))),
  ('uppercase product ID',pg_temp.change('{tabs,2,productIds}',to_jsonb(array[upper(pg_temp.hid(1)::text)]))),
  ('other hub listing',pg_temp.change('{blocks,4,productIds}',to_jsonb(array[pg_temp.hid(14)]))),
  ('duplicate product',pg_temp.change('{blocks,4,productIds}',to_jsonb(array[pg_temp.hid(1),pg_temp.hid(1)]))),
  ('101 products',pg_temp.change('{tabs,0,productIds}',(select jsonb_agg(pg_temp.hid(n)) from generate_series(101,201) n))),
  ('empty blocks',pg_temp.default_home() || '{"blocks":[]}'),
  ('65 blocks',pg_temp.change('{blocks}',pg_temp.many_items('blocks',65))),
  ('duplicate block',pg_temp.change('{blocks,1,id}','"search"')),
  ('unknown block',pg_temp.change('{blocks,1,kind}','"checkout"')),
  ('extraneous action',pg_temp.change('{blocks,1,action}','"javascript"')),
  ('duplicate search',pg_temp.change('{blocks,1,kind}','"search"')),
  ('duplicate tabs even when hidden',pg_temp.change('{blocks,0}',(pg_temp.default_home()#>'{blocks,0}') ||
    '{"kind":"tabs","hidden":true}')),
  ('every block hidden',pg_temp.change('{blocks}',jsonb_build_array((pg_temp.default_home()#>'{blocks,0}') || '{"hidden":true}'))),
  ('nonboolean visibility',pg_temp.change('{blocks,2,hidden}','"false"')),
  ('unknown target',pg_temp.change('{blocks,2,target}','"nonexistent"')),
  ('non-string target',pg_temp.change('{blocks,2,target}','null')),
  ('duplicate tab references',pg_temp.change('{blocks,2,tabIds}','["all","all"]')),
  ('unknown tab reference',pg_temp.change('{blocks,2,tabIds}','["nonexistent"]')),
  ('nested tab reference',pg_temp.change('{blocks,2,tabIds}','[["all"]]')),
  ('invalid text type',pg_temp.change('{blocks,2,en}','1')),
  ('161 Unicode characters',pg_temp.change('{blocks,2,ta}',to_jsonb(repeat('அ',161)))),
  ('blank text',pg_temp.change('{blocks,1,kind}','"text"')),
  ('blank banner without image',pg_temp.change('{blocks,1,kind}','"banner"')),
  ('non-bilingual banner',pg_temp.change('{blocks,1}',(pg_temp.default_home()#>'{blocks,1}') ||
    '{"kind":"banner","en":"Today"}')),
  ('background injection',pg_temp.change('{blocks,2,background}','"url(abc)"')),
  ('invalid foreground',pg_temp.change('{blocks,2,foreground}','"#000000ff"')),
  ('alignment',pg_temp.change('{blocks,2,align}','"justify"')),
  ('size bounds',pg_temp.change('{blocks,2,size}','401')),
  ('column bounds',pg_temp.change('{blocks,2,columns}','4')),
  ('numeric string',pg_temp.change('{blocks,2,columns}','"2"')),
  ('oversized layout',pg_temp.change('{blocks}',(select jsonb_agg(b || jsonb_build_object('productIds',
    (select jsonb_agg(pg_temp.hid(n)) from generate_series(101,161) n)))
    from jsonb_array_elements(pg_temp.many_items('blocks',64)) b)))
) bad(problem,payload);

select is(public.admin_home_v2('ramanathapuram-city-center'),pg_temp.snapshot(1,pg_temp.default_home(),false),
  'All rejected operations leave the current layout and revision intact');
select is(public.admin_publish_home_v2('ramanathapuram-city-center',1,pg_temp.custom_home()),
  pg_temp.snapshot(2,pg_temp.custom_home(),true),'Publish preserves custom theme, ordered tabs, 100 picks, JPEG banner, hidden spacer and Tamil copy');
select throws_ok($$select public.admin_publish_home_v2('ramanathapuram-city-center',1,pg_temp.default_home())$$,
  'P0001','stale_revision','A stale tab cannot overwrite a newer publication');
select throws_ok($$select public.admin_undo_home_v2('ramanathapuram-city-center',1)$$,
  'P0001','stale_revision','A stale tab cannot undo a newer publication');
select pg_temp.home_login(25);
select is(public.storefront_home_v2('ramanathapuram-city-center'),pg_temp.snapshot(2,pg_temp.custom_home(),true),
  'A shopper sees the new layout without the identity of the publisher');
reset role;

select zooget_private.designate_production_pilot();
set local role authenticated;
select pg_temp.home_login(21);
select throws_ok($$select public.admin_home_v2('ramanathapuram-city-center')$$,
  'P0001','forbidden','Pilot editor requires MFA');
select throws_ok($$select public.admin_publish_home_v2('ramanathapuram-city-center',2,pg_temp.default_home())$$,
  '42501','mfa_required','Pilot publish requires MFA');
select throws_ok($$select public.admin_undo_home_v2('ramanathapuram-city-center',2)$$,
  '42501','mfa_required','Pilot undo requires MFA');
select throws_ok($$insert into storage.objects(bucket_id,name) values ('storefront-media',pg_temp.hid(47)||'.jpg')$$,
  '42501',null,'Pilot upload requires MFA');
select pg_temp.home_login(21,'aal2');
select lives_ok($$insert into storage.objects(bucket_id,name,metadata)
  values ('storefront-media',pg_temp.hid(47)||'.jpg','{"size":200,"mimetype":"image/jpeg"}')$$,
  'A verified pilot admin can upload');
select is(public.storefront_home_v1('ramanathapuram-city-center')->>'revision','1','V1 stays on its own revision');
select is(public.storefront_home_v1('ramanathapuram-city-center')#>>'{layout,schema}','1','V1 clients only see V1 layouts');
select is(public.admin_publish_home_v2('ramanathapuram-city-center',2,
    pg_temp.change('{blocks}',pg_temp.many_items('blocks',1))),
  pg_temp.snapshot(3,pg_temp.change('{blocks}',pg_temp.many_items('blocks',1)),true),
  'A verified admin can publish the minimal layout');
select is(public.admin_undo_home_v2('ramanathapuram-city-center',3),pg_temp.snapshot(4,pg_temp.custom_home(),true),
  'Undo restores the exact prior layout under a new revision');
select is(public.admin_undo_home_v2('ramanathapuram-city-center',4),pg_temp.snapshot(5,pg_temp.default_home(),false),
  'Repeated undo reaches the initial layout without cycling');
select throws_ok($$select public.admin_undo_home_v2('ramanathapuram-city-center',5)$$,
  'P0001','nothing_to_undo','An exhausted undo stack never republishes a discarded version');
reset role;

select is((select array_agg(operation order by revision) from zooget_private.store_design_revisions
  where hub_slug='ramanathapuram-city-center' and (revision=1 or published_by=pg_temp.hid(21))),
  array['seed','publish','publish','undo','undo'],'Only successful revisions are recorded, with their actor');
select results_eq($$select * from zooget_private.hub_catalog order by hub_slug,product_id$$,
  $$select * from before_publish order by hub_slug,product_id$$,'Home never changes listings, stock, prices or revisions');
select is_empty($$select * from zooget_private.checkout_reservations$$,'Home never reserves inventory');
select * from finish();
rollback;
