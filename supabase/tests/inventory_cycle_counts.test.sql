begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(42);

create function pg_temp.id(p_number integer) returns uuid language sql immutable as $$
  select ('45300000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid
$$;

create function pg_temp.hub() returns text language sql immutable as $$ select 'ramanathapuram-city-center' $$;

with fixture_users as (
  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.id(n), '917' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
  from generate_series(1, 8) n
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;

insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('other-count-hub', 'ramanathapuram', 'Other count hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  (pg_temp.hub(), pg_temp.id(2), 'picker', true, null),
  (pg_temp.hub(), pg_temp.id(3), 'admin', true, null),
  (pg_temp.hub(), pg_temp.id(4), 'admin', true, null),
  ('other-count-hub', pg_temp.id(5), 'admin', true, null),
  (pg_temp.hub(), pg_temp.id(6), 'picker', false, null),
  (pg_temp.hub(), pg_temp.id(7), 'rider', true, 'Fixture rider');

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
select pg_temp.id(n), 'cycle-count-fixture-' || n, 'Fixture product ' || n, 'சோதனை பொருள்', '1 kg', 'pantry', true
from generate_series(11, 18) n;
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled, requires_lot_dates)
select pg_temp.hub(), pg_temp.id(n), 2500, 12, true, true from generate_series(11, 18) n;
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by,
  expiry_kind, printed_expiry, sell_through_on, date_evidence_reference, date_verified_at, date_verified_by)
select pg_temp.id(n + 10), pg_temp.hub(), pg_temp.id(n), 'COUNT-' || n, 'Fixture supplier', 12, pg_temp.id(3),
  'expiry', to_char((now() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD'),
  (now() at time zone 'Asia/Kolkata')::date + 1, 'Fixture date evidence', now(), pg_temp.id(3)
from generate_series(11, 18) n;

create temporary table snapshots (label text primary key, value jsonb not null);
grant select, insert on snapshots to authenticated;

create function pg_temp.save_preview(p_label text, p_product integer)
returns void language sql as $$
  insert into snapshots values (p_label, public.inventory_cycle_count_lot_v1(pg_temp.hub(), pg_temp.id(p_product + 10)))
$$;

create function pg_temp.report(
  p_label text, p_product integer, p_count integer, p_request integer, p_reference text default 'COUNT-QA-001'
)
returns jsonb language sql as $$
  select to_jsonb(c) from snapshots s cross join lateral public.report_inventory_cycle_count_v1(
    pg_temp.hub(), pg_temp.id(p_product + 10), (s.value->>'catalog_revision')::uuid,
    s.value->>'activity_revision', p_count, 'Physical shelf count', p_reference, pg_temp.id(p_request)
  ) c where s.label = p_label
$$;

create function pg_temp.approve(p_label text, p_request integer, p_reference text default 'APPROVAL-QA-001')
returns jsonb language sql as $$
  select to_jsonb(c) from snapshots s cross join lateral public.approve_inventory_cycle_count_v1(
    pg_temp.hub(), (s.value->>'count_id')::uuid, (s.value->>'catalog_revision')::uuid, p_reference, pg_temp.id(p_request)
  ) c where s.label = p_label
$$;

select ok(not has_function_privilege('anon', 'public.inventory_cycle_count_lot_v1(text,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.hub_inventory_cycle_counts_v1(text,uuid)', 'execute')
  and not has_function_privilege('service_role', 'public.approve_inventory_cycle_count_v1(text,uuid,uuid,text,uuid)', 'execute')
  and not has_table_privilege('authenticated', 'zooget_private.inventory_cycle_counts', 'SELECT'),
  'Count evidence and adjustment are accessible through staff RPCs only');

set local role authenticated;
set local request.jwt.claims = '{"aal":"aal1"}';
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000002';
select is((select count(*) from public.hub_inventory_cycle_count_lots_v1(pg_temp.hub(), 'cOuNt-11')), 1::bigint,
  'An active staging picker can look up a saleable lot by code');
select is(public.inventory_cycle_count_lot_v1(pg_temp.hub(), pg_temp.id(21))->>'expected_shelf_units', '12',
  'Without orders or holds all initial stock is expected on the saleable shelf');
select throws_ok($$select * from public.hub_inventory_cycle_count_lots_v1('other-count-hub')$$, 'P0001', 'forbidden',
  'The staff inventory API does not cross hub boundaries');
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000007';
select throws_ok($$select * from public.hub_inventory_cycle_counts_v1(pg_temp.hub())$$, 'P0001', 'forbidden',
  'An active rider does not receive cycle count evidence');
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000006';
select throws_ok($$select public.inventory_cycle_count_lot_v1(pg_temp.hub(), pg_temp.id(21))$$, 'P0001', 'forbidden',
  'An inactive picker cannot open a count');
reset role;

select zooget_private.designate_production_pilot();
set local role authenticated;
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000002';
select throws_ok($$select public.inventory_cycle_count_lot_v1(pg_temp.hub(), pg_temp.id(21))$$, '42501', 'mfa_required',
  'A designated pilot picker must be verified');
reset role;

set local request.jwt.claims = '{"aal":"aal2"}';
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = pg_temp.hub();
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values (pg_temp.id(40), pg_temp.hub(), extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true where hub_slug = pg_temp.hub();
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values (pg_temp.hub(), now() - interval '30 minutes', now() + interval '1 hour', 20);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision
from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug where z.id = pg_temp.id(40);
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.id(n), now() - interval '1 hour', now() + interval '1 hour' from unnest(array[1,8]) n;

insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values (pg_temp.id(41), pg_temp.hub(), 500, 0, 25, 'Fixture cycle count pricing');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
select pg_temp.id(41), pg_temp.id(n), 2500, 100, 0 from generate_series(11,18) n;
update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.id(41);

create function pg_temp.reserve(p_product integer, p_qty integer, p_buyer integer)
returns uuid language plpgsql as $$
declare
  v_result uuid;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.id(p_buyer)::text, true);
  select reservation_id into strict v_result from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.id(p_product), 'quantity', p_qty)),
    gen_random_uuid(), 'Synthetic delivery address', 'Synthetic delivery landmark');
  return v_result;
end;
$$;

create function pg_temp.pay(p_product integer, p_qty integer)
returns uuid language plpgsql as $$
declare
  v_hold uuid := pg_temp.reserve(p_product, p_qty, 1);
  v_quote uuid := (public.customer_checkout_quote_v1(v_hold)->>'quote_id')::uuid;
  v_amount bigint := (public.accept_checkout_quote_v1(v_hold, v_quote)->>'payable_paise')::bigint;
begin
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.id(1), v_hold, v_quote, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(pg_temp.id(1), v_hold, v_quote, 'order_CycleCount' || p_product);
  if public.pilot_receive_razorpay_capture_v1('order_CycleCount' || p_product, 'pay_CycleCount' || p_product, v_amount, 'INR')
    <> 'acknowledged' then raise exception 'Synthetic capture did not settle'; end if;
  return (select id from zooget_private.checkout_orders where reservation_id = v_hold);
end;
$$;

insert into snapshots values ('main_order', to_jsonb(pg_temp.pay(11, 2))),
  ('stale_order', to_jsonb(pg_temp.pay(13, 2))), ('zero_order', to_jsonb(pg_temp.pay(14, 2))),
  ('unverified_order', to_jsonb(pg_temp.pay(17, 2))), ('discrepancy_order', to_jsonb(pg_temp.pay(18, 2)));
insert into snapshots values ('hold', to_jsonb(pg_temp.reserve(11, 2, 8)));

-- Keep this fixture conservative even when the tied payment and order exist.
delete from zooget_private.order_inventory_lots where order_id =
  (select (value #>> '{}')::uuid from snapshots where label = 'unverified_order');

set local role authenticated;
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000002';
select pg_temp.save_preview('main', 11);
select ok((select value->>'available_units' = '10' and value->>'unseparated_order_units' = '2'
  and value->>'expected_shelf_units' = '12' and value->>'reserved_units' = '2'
  and char_length(value->>'activity_revision') = 128 from snapshots where label = 'main'),
  'The shelf counts unseparated paid units and does not subtract virtual unpaid holds');
select throws_ok($$select pg_temp.report('main',11,9,50,null)$$, 'P0001', 'invalid_cycle_count',
  'A count must link physical evidence');

insert into snapshots values ('count_main',pg_temp.report('main',11,9,51));
select ok((select value->>'expected_units' = '10' and value->>'target_units' = '7'
  and value->>'expected_shelf_units' = '12' and value->>'allocated_shortage_units' = '0'
  and value->>'approval_block_reason' is null from snapshots where label = 'count_main'),
  'An observed shelf shortage derives the lower ledger after preserving paid allocations');
select is(pg_temp.report('main',11,9,51), (select value from snapshots where label='count_main'),
  'An exact report retry preserves the original row and timestamp');
select throws_ok($$select pg_temp.report('main',11,8,51)$$, 'P0001', 'request_conflict',
  'A report retry cannot change physical evidence');
select throws_ok($$select pg_temp.approve('count_main',52)$$, 'P0001', 'forbidden',
  'The reporting picker cannot approve a correction');

set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000003';
insert into snapshots values ('count_reserved',pg_temp.report('main',11,3,53));
select ok((select value->>'approval_block_reason' = 'cycle_count_reserved_stock' and value->>'target_units' = '1'
  from snapshots where label = 'count_reserved'), 'The count is recorded even when its proposed correction would undercut holds');
select pg_temp.save_preview('surplus', 12);
insert into snapshots values ('count_surplus',pg_temp.report('surplus',12,15,54));
select is((select value->>'approval_block_reason' from snapshots where label = 'count_surplus'), 'cycle_count_not_adjustable',
  'A surplus is recorded without offering a stock increase');
select throws_ok($$select pg_temp.approve('count_surplus',55)$$, 'P0001', 'cycle_count_self_approval',
  'An administrator cannot self-approve a count they recorded');
set local request.jwt.claims = '{"aal":"aal1"}';
select throws_ok($$select pg_temp.approve('count_main',52)$$, '42501', 'mfa_required',
  'The ledger correction requires a verified admin session');
set local request.jwt.claims = '{"aal":"aal2"}';
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000004';
select throws_ok($$select pg_temp.approve('count_reserved',74)$$, 'P0001', 'cycle_count_reserved_stock',
  'Even a separately approved case cannot take units promised to an active unpaid hold');
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000003';
insert into snapshots values ('approved_main',pg_temp.approve('count_main',52));
select ok((select value->>'approved_units' = '7' and value->>'approved_by' = pg_temp.id(3)::text
  and value->>'approval_reference' = 'APPROVAL-QA-001' and value->>'resulting_catalog_revision' <> value->>'catalog_revision'
  from snapshots where label='approved_main'), 'A different MFA admin approves the exact downward adjustment');
select is(pg_temp.approve('count_main',52), (select value from snapshots where label = 'approved_main'),
  'A retry returns the same approval without adjusting a second time');
select throws_ok($$select pg_temp.approve('count_main',52,'DIFFERENT-QA')$$, 'P0001', 'request_conflict',
  'Approval retries cannot alter the recorded evidence');
reset role;

select is((select available_units from zooget_private.hub_catalog where product_id = pg_temp.id(11)),7,
  'Only the derived unallocated inventory was adjusted');
select ok((select o.status = 'confirmed' and t.quantity = 2 and t.picked_at is null from zooget_private.checkout_orders o
  join zooget_private.order_inventory_lots t on t.order_id = o.id
  where o.id = (select (value #>> '{}')::uuid from snapshots where label = 'main_order')),
  'Approval leaves the captured order and exact lot allocation untouched');
select is(zooget_private.reserved_units(pg_temp.hub(),pg_temp.id(11),clock_timestamp()),2::bigint,
  'Approval does not release a protected unpaid hold');

set local role authenticated;
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000002';
select pg_temp.save_preview('before_hold',12);
insert into snapshots values ('count_before_hold',pg_temp.report('before_hold',12,9,75));
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000008';
select public.release_checkout_v1((select (value #>> '{}')::uuid from snapshots where label='hold'));
insert into snapshots values ('new_hold',to_jsonb(pg_temp.reserve(12,2,8)));
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000002';
select throws_ok($$select pg_temp.report('before_hold',12,9,76)$$, 'P0001', 'stale_cycle_count',
  'A new exact hold invalidates the physical count preview without changing the stock revision');
select pg_temp.save_preview('with_hold',12);
insert into snapshots values ('count_with_hold',pg_temp.report('with_hold',12,9,77));
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000004';
select throws_ok($$select pg_temp.approve('count_before_hold',78)$$, 'P0001', 'stale_cycle_count',
  'A new hold invalidates an earlier approval even when the lower count could protect it');
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000008';
select public.release_checkout_v1((select (value #>> '{}')::uuid from snapshots where label='new_hold'));
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000004';
select throws_ok($$select pg_temp.approve('count_with_hold',79)$$, 'P0001', 'stale_cycle_count',
  'A released hold invalidates the exact approval allocation snapshot');
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
  jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
select pg_temp.save_preview('before_pick',13);
insert into snapshots values ('count_before_pick',pg_temp.report('before_pick',13,9,56));
select status from public.advance_order_fulfillment_v1(
  (select (value #>> '{}')::uuid from snapshots where label='stale_order'),'start_picking',pg_temp.id(57),null,null);
select public.confirm_pilot_picked_lot_v1(
  (select (value #>> '{}')::uuid from snapshots where label='stale_order'),pg_temp.id(13),'COUNT-13');
select throws_ok($$select pg_temp.report('before_pick',13,9,58)$$, 'P0001', 'stale_cycle_count',
  'A physical count preview cannot outlive changed paid picking with unchanged stock revision');
select pg_temp.save_preview('after_pick',13);
select ok((select value->>'unseparated_order_units' = '0' and value->>'expected_shelf_units' = '10'
  from snapshots where label='after_pick'), 'Confirmed physically segregated units are no longer expected on the shelf');

select pg_temp.save_preview('zero',14);
insert into snapshots values ('count_zero',pg_temp.report('zero',14,1,59));
select ok((select value->>'allocated_shortage_units' = '1' and value->>'target_units' = '0'
  from snapshots where label='count_zero'), 'Physical under-allocation is recorded separately from the zero sellable target');

select pg_temp.save_preview('expiry',16);
insert into snapshots values ('count_expiry',pg_temp.report('expiry',16,7,60));
select pg_temp.save_preview('recall',15);
insert into snapshots values ('count_recall',pg_temp.report('recall',15,7,61));
select pg_temp.save_preview('unverified',17);
insert into snapshots values ('count_unverified',pg_temp.report('unverified',17,7,62));
select ok((select value->>'approval_block_reason' = 'cycle_count_unverified_allocations'
  and value->>'target_units' is null from snapshots where label='count_unverified'),
  'An incomplete accepted-order trace allows an observation but prevents invented arithmetic');
select pg_temp.save_preview('discrepancy_before',18);
insert into snapshots values ('count_discrepancy_before',pg_temp.report('discrepancy_before',18,8,63));
select status from public.advance_order_fulfillment_v1(
  (select (value #>> '{}')::uuid from snapshots where label='discrepancy_order'),'start_picking',pg_temp.id(64),null,null);
select case_id from public.report_pilot_stock_discrepancy_v1(
  (select (value #>> '{}')::uuid from snapshots where label='discrepancy_order'),pg_temp.id(18),1,pg_temp.id(65));
select pg_temp.save_preview('discrepancy_after',18);
insert into snapshots values ('count_discrepancy_after',pg_temp.report('discrepancy_after',18,8,66));
select is((select value->>'approval_block_reason' from snapshots where label='count_discrepancy_after'),
  'cycle_count_open_discrepancy','A count does not overlap the replacement debit for an open order discrepancy');
reset role;

update zooget_private.inventory_lots set sell_through_on = (now() at time zone 'Asia/Kolkata')::date - 1
where lot_id = pg_temp.id(26);
set local role authenticated;
set local request.jwt.claim.sub = '45300000-0000-4000-8000-000000000004';
select recall_id from public.start_pilot_product_recall_v1(pg_temp.id(25), 'Fixture physical recall');
select throws_ok($$select pg_temp.approve('count_expiry',67)$$, 'P0001', 'lot_not_eligible',
  'Cutoff across the approval interval blocks correcting a no-longer-saleable lot');
select throws_ok($$select pg_temp.approve('count_recall',68)$$, 'P0001', 'stale_cycle_count',
  'A recall after reporting advances stock revision and cannot be overridden');
select throws_ok($$select pg_temp.approve('count_before_pick',69)$$, 'P0001', 'stale_cycle_count',
  'Same-lot pick confirmation invalidates prior approval evidence without writing stock');
select throws_ok($$select pg_temp.approve('count_discrepancy_before',70)$$, 'P0001', 'cycle_count_open_discrepancy',
  'A new replacement case blocks the earlier proposed correction');
select throws_ok($$select pg_temp.approve('count_unverified',71)$$, 'P0001', 'cycle_count_unverified_allocations',
  'An unproven paid allocation never changes stock');
select throws_ok($$select pg_temp.approve('count_surplus',72)$$, 'P0001', 'cycle_count_not_adjustable',
  'A distinct authorized admin still cannot use a count to increase stock');
select throws_ok($$select pg_temp.approve('count_zero',52)$$, 'P0001', 'request_conflict',
  'An approval request identity cannot be retargeted to another count by a different admin');
select is(pg_temp.approve('count_zero',73)->>'approved_units','0',
  'A verified deficit can remove remaining sellable stock without altering the allocated units');
select is((select count(*) from public.hub_inventory_cycle_counts_v1(pg_temp.hub(),pg_temp.id(21))),2::bigint,
  'Report and review history includes each count once');
reset role;

select ok((select available_units = 0 and enabled from zooget_private.hub_catalog where product_id = pg_temp.id(14))
  and exists (select 1 from zooget_private.order_inventory_lots t join zooget_private.checkout_orders o on o.id=t.order_id
    where t.lot_id=pg_temp.id(24) and t.quantity=2 and o.status='confirmed'),
  'An allocation shortfall remains in audit while the accepted order stays active');

select * from finish();
rollback;
