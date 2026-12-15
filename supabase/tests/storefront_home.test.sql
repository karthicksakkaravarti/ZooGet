begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select ok((select bool_and(has_function_privilege('authenticated', rpc, 'execute')
    and not has_function_privilege('anon', rpc, 'execute')
    and not has_function_privilege('service_role', rpc, 'execute'))
  from unnest(array['public.storefront_home_v1(text)', 'public.admin_home_v1(text)',
    'public.admin_publish_home_v1(text,integer,jsonb)', 'public.admin_undo_home_v1(text,integer)']) rpc),
  'Only authenticated sessions can call the Home RPCs');
select ok((select relrowsecurity from pg_class where oid = 'zooget_private.home_revisions'::regclass)
  and (select bool_and(not has_table_privilege(r, 'zooget_private.home_revisions', 'select,insert,update,delete')
    and not has_function_privilege(r, 'zooget_private.validate_home_layout(text,jsonb)', 'execute')
    and not has_function_privilege(r, 'zooget_private.write_home_revision(text,integer,jsonb,boolean)', 'execute'))
    from unnest(array['anon','authenticated','service_role']) r),
  'RLS is enabled and no API role can use private history or helpers');

create function pg_temp.hid(n integer) returns uuid language sql immutable as $$
  select ('459a0000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;
create function pg_temp.home_login(n integer, aal text default 'aal1') returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.hid(n), 'role', 'authenticated', 'aal', aal)::text, true);
end;
$$;
create function pg_temp.default_home() returns jsonb language sql immutable as $$
  select '{"schema":1,"theme":"winter","bannerEn":"Winter sale","bannerTa":"குளிர்காலச் சலுகை",
    "sections":["campaign","collections","featured","products"],"featuredIds":[]}'::jsonb;
$$;
create function pg_temp.leaf_home() returns jsonb language sql immutable as $$
  select pg_temp.default_home() || jsonb_build_object('theme','leaf','bannerEn','Fresh today',
    'bannerTa',repeat('அ',60), 'sections',jsonb_build_array('featured','products','collections'),
    'featuredIds',(select jsonb_agg(pg_temp.hid(n) order by n desc) from generate_series(1,12) n));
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
from generate_series(1,14) n;
insert into zooget_private.hub_catalog(hub_slug,product_id,price_paise,available_units,enabled)
select case when n = 14 then 'other-home-hub' else 'ramanathapuram-city-center' end,
  pg_temp.hid(n),1000+n,case when n = 1 then 0 else 3 end,true from generate_series(1,14) n;
create temporary table before_publish as select * from zooget_private.hub_catalog;

set local role authenticated;
set local request.jwt.claims = '{}';
select throws_ok($$select public.storefront_home_v1('ramanathapuram-city-center')$$,
  'P0001','forbidden','An authenticated role without a subject cannot fetch Home');
set local request.jwt.claims = '{"sub":"459a0000-0000-4000-8000-000000000025","is_anonymous":true}';
select throws_ok($$select public.storefront_home_v1('ramanathapuram-city-center')$$,
  'P0001','forbidden','An anonymous Auth user cannot fetch Home');
select pg_temp.home_login(25);
select is(public.storefront_home_v1('ramanathapuram-city-center'),
  pg_temp.snapshot(1,pg_temp.default_home(),false),'Signed-in shoppers see only the published winter settings');
select throws_ok($$select public.storefront_home_v1('other-home-hub')$$,
  'P0001','forbidden','No cross-hub Home reads');
select throws_ok($$select public.admin_home_v1('ramanathapuram-city-center')$$,
  'P0001','forbidden','A shopper cannot open the editor');
select throws_ok($$select public.admin_publish_home_v1('ramanathapuram-city-center',1,null)$$,
  'P0001','forbidden','A shopper cannot publish or probe validation');
select pg_temp.home_login(24);
select throws_ok($$select public.admin_undo_home_v1('ramanathapuram-city-center',1)$$,
  'P0001','forbidden','A picker cannot undo');
select pg_temp.home_login(22);
select throws_ok($$select public.admin_publish_home_v1('ramanathapuram-city-center',1,pg_temp.leaf_home())$$,
  'P0001','forbidden','An inactive admin cannot publish');
select pg_temp.home_login(23);
select throws_ok($$select public.admin_publish_home_v1('ramanathapuram-city-center',1,pg_temp.leaf_home())$$,
  'P0001','forbidden','An admin from a different hub cannot publish here');
select throws_ok($$select public.admin_publish_home_v1('other-home-hub',1,pg_temp.leaf_home())$$,
  'P0001','forbidden','The first release is confined to city center');

select pg_temp.home_login(21);
select is(public.admin_home_v1('ramanathapuram-city-center'),pg_temp.snapshot(1,pg_temp.default_home(),false),
  'The editor receives a single versioned object');
select throws_ok($$select public.admin_undo_home_v1('ramanathapuram-city-center',1)$$,
  'P0001','nothing_to_undo','Cannot undo the initial publication');
select throws_ok($$select public.admin_publish_home_v1('ramanathapuram-city-center',null,pg_temp.leaf_home())$$,
  'P0001','stale_revision','A revision is mandatory');

select throws_ok(format('select public.admin_publish_home_v1(''ramanathapuram-city-center'',1,%L::jsonb)', payload),
  'P0001','invalid_home_layout','Reject ' || problem)
from (values
  ('SQL null',null::jsonb), ('JSON null','null'::jsonb), ('non-object','[]'::jsonb),
  ('missing key',pg_temp.default_home()-'featuredIds'),
  ('unexpected key',pg_temp.default_home() || '{"price":1}'),
  ('unrecognized schema',pg_temp.default_home() || '{"schema":2}'),
  ('string schema',pg_temp.default_home() || '{"schema":"1"}'),
  ('bad theme',pg_temp.default_home() || '{"theme":"ocean"}'),
  ('empty English',pg_temp.default_home() || '{"bannerEn":""}'),
  ('blank Tamil',pg_temp.default_home() || '{"bannerTa":"  "}'),
  ('nontext banner',pg_temp.default_home() || '{"bannerTa":3}'),
  ('newline',pg_temp.default_home() || '{"bannerEn":"a\nb"}'),
  ('C1 control',pg_temp.default_home() || jsonb_build_object('bannerTa','அ' || chr(133))),
  ('line separator',pg_temp.default_home() || jsonb_build_object('bannerEn','a' || chr(8232) || 'b')),
  ('paragraph separator',pg_temp.default_home() || jsonb_build_object('bannerTa','அ' || chr(8233))),
  ('61 Unicode characters',pg_temp.default_home() || jsonb_build_object('bannerTa',repeat('அ',61))),
  ('empty list',pg_temp.default_home() || '{"sections":[]}'),
  ('no products section',pg_temp.default_home() || '{"sections":["featured"]}'),
  ('nested section',pg_temp.default_home() || '{"sections":["products",["campaign"]]}'),
  ('unsupported section',pg_temp.default_home() || '{"sections":["products","checkout"]}'),
  ('duplicate section',pg_temp.default_home() || '{"sections":["products","products"]}'),
  ('wrong section type',pg_temp.default_home() || '{"sections":"products"}'),
  ('null references',pg_temp.default_home() || '{"featuredIds":null}'),
  ('non-UUID',pg_temp.default_home() || '{"featuredIds":["tea"]}'),
  ('null product ID',pg_temp.default_home() || '{"featuredIds":[null]}'),
  ('unknown product',pg_temp.default_home() || jsonb_build_object('featuredIds',array[pg_temp.hid(99)])),
  ('non-hub product',pg_temp.default_home() || jsonb_build_object('featuredIds',array[pg_temp.hid(14)])),
  ('duplicate UUID with different case',pg_temp.default_home() ||
    jsonb_build_object('featuredIds',array[pg_temp.hid(1)::text,upper(pg_temp.hid(1)::text)])),
  ('13 references',pg_temp.default_home() || jsonb_build_object('featuredIds',
    (select jsonb_agg(pg_temp.hid(n)) from generate_series(1,13) n)))
) bad(problem,payload);

select is(public.admin_home_v1('ramanathapuram-city-center'),pg_temp.snapshot(1,pg_temp.default_home(),false),
  'All rejected operations leave the current layout and revision intact');
select is(public.admin_publish_home_v1('ramanathapuram-city-center',1,pg_temp.leaf_home()),
  pg_temp.snapshot(2,pg_temp.leaf_home(),true),'Publish preserves order, 12 references and a 60-character Tamil banner');
select throws_ok($$select public.admin_publish_home_v1('ramanathapuram-city-center',1,pg_temp.default_home())$$,
  'P0001','stale_revision','A stale tab cannot overwrite a newer publication');
select throws_ok($$select public.admin_undo_home_v1('ramanathapuram-city-center',1)$$,
  'P0001','stale_revision','A stale tab cannot undo a newer publication');
select pg_temp.home_login(25);
select is(public.storefront_home_v1('ramanathapuram-city-center'),pg_temp.snapshot(2,pg_temp.leaf_home(),true),
  'A shopper sees the new layout without the identity of the publisher');
reset role;

select zooget_private.designate_production_pilot();
set local role authenticated;
select pg_temp.home_login(21);
select throws_ok($$select public.admin_home_v1('ramanathapuram-city-center')$$,
  'P0001','forbidden','Pilot editor requires MFA');
select throws_ok($$select public.admin_publish_home_v1('ramanathapuram-city-center',2,pg_temp.default_home())$$,
  '42501','mfa_required','Pilot publish requires MFA');
select throws_ok($$select public.admin_undo_home_v1('ramanathapuram-city-center',2)$$,
  '42501','mfa_required','Pilot undo requires MFA');
select pg_temp.home_login(21,'aal2');
select is(public.admin_publish_home_v1('ramanathapuram-city-center',2,
    pg_temp.default_home() || '{"theme":"sunrise","sections":["products"]}'),
  pg_temp.snapshot(3,pg_temp.default_home() || '{"theme":"sunrise","sections":["products"]}',true),
  'A verified admin can publish the minimal layout');
select is(public.admin_undo_home_v1('ramanathapuram-city-center',3),pg_temp.snapshot(4,pg_temp.leaf_home(),true),
  'Undo restores the exact prior layout under a new revision');
select is(public.admin_undo_home_v1('ramanathapuram-city-center',4),pg_temp.snapshot(5,pg_temp.default_home(),false),
  'Repeated undo reaches the initial layout without cycling');
select throws_ok($$select public.admin_undo_home_v1('ramanathapuram-city-center',5)$$,
  'P0001','nothing_to_undo','An exhausted undo stack never republishes a discarded version');
reset role;

select is((select array_agg(operation order by revision) from zooget_private.home_revisions
  where hub_slug='ramanathapuram-city-center' and (revision=1 or published_by=pg_temp.hid(21))),
  array['seed','publish','publish','undo','undo'],'Only successful revisions are recorded, with their actor');
select results_eq($$select * from zooget_private.hub_catalog order by hub_slug,product_id$$,
  $$select * from before_publish order by hub_slug,product_id$$,'Home never changes listings, stock, prices or revisions');
select is_empty($$select * from zooget_private.checkout_reservations$$,'Home never reserves inventory');
select * from finish();
rollback;
