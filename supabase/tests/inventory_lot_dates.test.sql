begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(27);

insert into auth.users(id) values ('44000000-0000-4000-8000-000000000001'), ('44000000-0000-4000-8000-000000000002');
insert into zooget_private.hub_staff_memberships(hub_slug,user_id,role,active)
values ('ramanathapuram-city-center','44000000-0000-4000-8000-000000000001','admin',true);
update zooget_private.hubs set enabled=true where slug='ramanathapuram-city-center';
insert into zooget_private.products(id,slug,name_en,name_ta,pack_size,category,enabled) values
  ('44000000-0000-4000-8000-000000000010','lot-dates-test-dated','Test red gram','சோதனை துவரம் பருப்பு','1 kg','pantry',true),
  ('44000000-0000-4000-8000-000000000020','lot-dates-test-legacy','Test soap','சோதனை சோப்பு','100 g','household',true);
insert into zooget_private.hub_catalog(hub_slug,product_id,price_paise,available_units,enabled) values
  ('ramanathapuram-city-center','44000000-0000-4000-8000-000000000010',7100,0,false),
  ('ramanathapuram-city-center','44000000-0000-4000-8000-000000000020',3100,0,false);

create function pg_temp.dated_fixture(p_code text, p_kind text, p_printed text, p_best text, p_until date, p_ref text)
returns jsonb language sql as $$
  select to_jsonb(r) from public.receive_inventory_lot_v2('ramanathapuram-city-center',
    '44000000-0000-4000-8000-000000000010',p_code,'Fixture supplier',5,p_kind,p_printed,p_best,p_until,p_ref) r
$$;
create function pg_temp.fixture_today() returns date language sql stable as $$
  select (statement_timestamp() at time zone 'Asia/Kolkata')::date
$$;
create function pg_temp.dated_receipt(p_code text)
returns jsonb language sql as $$
  select pg_temp.dated_fixture(p_code,'use_by',to_char(pg_temp.fixture_today()+90,'YYYY-MM'),
    to_char(pg_temp.fixture_today()+20,'YYYY-MM-DD'),pg_temp.fixture_today()+7,'QA-LOT-DATE-044')
$$;
create temporary table dated_snapshot(name text primary key, row_data jsonb not null);
grant select,insert on dated_snapshot to authenticated;

select ok(has_function_privilege('anon','public.storefront_catalog_v5(text)','execute')
  and not has_function_privilege('anon','public.hub_recall_lots_v2(text)','execute')
  and not has_function_privilege('anon','public.quarantine_inventory_lot_v1(text,uuid,integer,text)','execute')
  and not has_function_privilege('authenticated','zooget_private.catalog_lot_date_available(text,uuid,timestamptz)','execute'),
  'Only the public catalog projects shopper dates anonymously');
select is(zooget_private.printed_lot_date_end('2028-02'),date '2028-02-29','Month precision allows the leap month upper bound');
select throws_ok($$select zooget_private.printed_lot_date_end('2027-02-29')$$,'P0001','invalid_inventory_lot_dates',
  'Invalid calendar dates raise an inventory validation error');

set local role authenticated;
set local request.jwt.claims = '{"aal":"aal1"}';
set local request.jwt.claim.sub = '44000000-0000-4000-8000-000000000002';
select throws_ok($$select pg_temp.dated_receipt('LOT-A')$$,'P0001','forbidden','A customer cannot verify a supplier lot');
set local request.jwt.claim.sub = '44000000-0000-4000-8000-000000000001';
select is((select lot_code from public.receive_inventory_lot_v1('ramanathapuram-city-center',
  '44000000-0000-4000-8000-000000000020','LOT-NO-DATE','Fixture supplier',4)),'LOT-NO-DATE',
  'Existing v1 receiving still works for a product with no date policy');
select throws_ok($$select pg_temp.dated_fixture('LOT-A',null,to_char(pg_temp.fixture_today()+8,'YYYY-MM-DD'),null,
  pg_temp.fixture_today()+7,'QA-NO-KIND')$$,'P0001','invalid_inventory_lot_dates','A printed expiry requires its exact kind');
select throws_ok($$select pg_temp.dated_fixture('LOT-A','expiry',to_char(pg_temp.fixture_today()+1,'YYYY-MM-DD'),null,
  pg_temp.fixture_today()+2,'QA-LATE')$$,'P0001','invalid_inventory_lot_dates','Sale-through cannot exceed a printed expiry date');
select throws_ok($$select pg_temp.dated_fixture('LOT-A','expiry',to_char(pg_temp.fixture_today()+8,'YYYY-MM-DD'),null,
  pg_temp.fixture_today()+1,null)$$,'P0001','invalid_inventory_lot_dates','A dated receipt needs a verified reference');
select throws_ok($$select pg_temp.dated_fixture('LOT-OLD','expiry',to_char(pg_temp.fixture_today()-1,'YYYY-MM-DD'),null,
  pg_temp.fixture_today()-1,'QA-ALREADY-ENDED')$$,'P0001','lot_outside_sale_through','A new lot cannot already be beyond its approved date');
insert into dated_snapshot values ('received',pg_temp.dated_receipt('LOT-A'));
select ok((select row_data->>'date_status'='verified' and row_data->>'expiry_kind'='use_by'
  and char_length(row_data->>'printed_expiry')=7 and row_data->>'available_units'='5'
  and row_data->>'date_evidence_reference'='QA-LOT-DATE-044' from dated_snapshot where name='received'),
  'Verified receipt opens the one lot with both printed date precisions and private evidence');
select is(pg_temp.dated_receipt('LOT-A'),(select row_data from dated_snapshot where name='received'),
  'Exactly repeated receipt returns the same lot and stock count');
select throws_ok($$select pg_temp.dated_fixture('LOT-A','use_by',to_char(pg_temp.fixture_today()+90,'YYYY-MM'),
  to_char(pg_temp.fixture_today()+20,'YYYY-MM-DD'),pg_temp.fixture_today()+6,'QA-LOT-DATE-044')$$,
  'P0001','request_conflict','The same lot code cannot silently adopt a different cutoff');
select throws_ok($$select public.receive_inventory_lot_v1('ramanathapuram-city-center',
  '44000000-0000-4000-8000-000000000010','LOT-C','Fixture supplier',4)$$,
  'P0001','lot_dates_required','An older undated receiver cannot bypass an opted-in SKU');
select throws_ok($$select public.quarantine_inventory_lot_v1('ramanathapuram-city-center',
  (select (row_data->>'lot_id')::uuid from dated_snapshot where name='received'),5,'QA-ISOLATION')$$,
  'P0001','lot_date_not_expired','An open dated lot cannot be quarantined through the cutoff workflow');
reset role;

select ok(zooget_private.catalog_lot_date_available('ramanathapuram-city-center','44000000-0000-4000-8000-000000000010',
    ((pg_temp.fixture_today()+8)::timestamp at time zone 'Asia/Kolkata') - interval '1 microsecond')
  and not zooget_private.catalog_lot_date_available('ramanathapuram-city-center','44000000-0000-4000-8000-000000000010',
    (pg_temp.fixture_today()+8)::timestamp at time zone 'Asia/Kolkata'),
  'Inclusive sale-through ends precisely at local midnight');

set local role anon;
select ok((select expiry_kind='use_by' and char_length(printed_expiry)=7 and char_length(printed_best_before)=10
  and not (to_jsonb(c) ?| array['sell_through_on','date_evidence_reference','supplier','lot_id','date_verified_by'])
  from public.storefront_catalog_v5('ramanathapuram-city-center') c where slug='lot-dates-test-dated'),
  'V5 preserves the printed precision and returns no staff fields');
select ok((select expiry_kind is null and printed_expiry is null and printed_best_before is null
  from public.storefront_catalog_v5('ramanathapuram-city-center') where slug='lot-dates-test-legacy'),
  'Undated stock remains public with null dates');
reset role;

update zooget_private.inventory_lots set sell_through_on=pg_temp.fixture_today()-1
where lot_code='LOT-A' and product_id='44000000-0000-4000-8000-000000000010';
set local role anon;
select is((select count(*) from (
  select slug from public.storefront_catalog_v1('ramanathapuram-city-center')
  union all select slug from public.storefront_catalog_v2('ramanathapuram-city-center')
  union all select slug from public.storefront_catalog_v3('ramanathapuram-city-center')
  union all select slug from public.storefront_catalog_v4('ramanathapuram-city-center')
  union all select slug from public.storefront_catalog_v5('ramanathapuram-city-center')
) visible where slug='lot-dates-test-dated'),0::bigint,'All installed catalog versions exclude cutoff stock');
reset role;

set local role authenticated;
select is((select date_status from public.hub_recall_lots_v2('ramanathapuram-city-center') where lot_code='LOT-A'),
  'cutoff_passed','The active dated lot remains discoverable by the hub');
insert into dated_snapshot values ('quarantine',(select to_jsonb(q) from public.quarantine_inventory_lot_v1(
  'ramanathapuram-city-center',(select (row_data->>'lot_id')::uuid from dated_snapshot where name='received'),4,'QA-ISOLATION') q));
select ok((select row_data->>'date_status'='quarantined' and row_data->>'date_quarantined_units'='4'
  and row_data->>'date_quarantine_recorded_units'='5' and row_data->>'available_units'='0'
  and row_data->>'storefront_enabled'='false' from dated_snapshot where name='quarantine'),
  'Quarantine excludes the lot and keeps counted and recorded units as separate evidence');
select is((select to_jsonb(q) from public.quarantine_inventory_lot_v1('ramanathapuram-city-center',
  (select (row_data->>'lot_id')::uuid from dated_snapshot where name='received'),4,'QA-ISOLATION') q),
  (select row_data from dated_snapshot where name='quarantine'),'Lost quarantine response can be retried with exactly the same evidence');
select throws_ok($$select public.quarantine_inventory_lot_v1('ramanathapuram-city-center',
  (select (row_data->>'lot_id')::uuid from dated_snapshot where name='received'),5,'QA-ISOLATION')$$,
  'P0001','request_conflict','A retry cannot change the recorded count');
insert into dated_snapshot values ('replacement',pg_temp.dated_receipt('LOT-B'));
select ok((select row_data->>'date_status'='verified' and row_data->>'available_units'='5'
  from dated_snapshot where name='replacement'),
  'A new dated receipt replaces the quarantined lot after on-hand stock is isolated');
select ok((select not active and date_status='quarantined' and date_quarantine_reference='QA-ISOLATION'
  from public.hub_recall_lots_v2('ramanathapuram-city-center') where lot_code='LOT-A'),
  'A replacement preserves the historical lot and quarantine evidence');
select throws_ok($$select public.hub_pilot_recall_lots_v2('ramanathapuram-city-center')$$,
  'P0001','wrong_environment','Staging cannot use the paid-pilot read route');
reset role;
select zooget_private.designate_production_pilot();
set local role authenticated;
select throws_ok($$select public.hub_pilot_recall_lots_v2('ramanathapuram-city-center')$$,
  '42501','mfa_required','The designated pilot date roster requires verified staff MFA');
set local request.jwt.claims = '{"aal":"aal2"}';
select is((select date_status from public.hub_pilot_recall_lots_v2('ramanathapuram-city-center') where lot_code='LOT-B'),
  'verified','The authorized paid-pilot roster reads the exact verified listing');
reset role;

select * from finish();
rollback;
