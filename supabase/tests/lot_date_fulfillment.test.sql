begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(23);

create function pg_temp.fulfillment_date_id(n integer)
returns uuid language sql immutable as $$
  select ('44200000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

create temporary table date_orders (label text primary key, order_id uuid not null);
create temporary table date_facts (name text primary key, value jsonb);
grant select on date_orders to authenticated, service_role;
grant select, insert on date_facts to authenticated;

create function pg_temp.date_order(p_label text)
returns uuid language sql stable as $$
  select f.order_id from pg_temp.date_orders f where f.label = p_label;
$$;

create function pg_temp.date_action(
  p_label text, p_action text, p_rider uuid default null, p_pin text default null, p_request uuid default gen_random_uuid()
)
returns jsonb language sql as $$
  select to_jsonb(f) from public.advance_order_fulfillment_v1(pg_temp.date_order(p_label), p_action, p_request, p_rider, p_pin) f;
$$;

create function pg_temp.date_stage_order(p_label text)
returns void language plpgsql as $$
declare
  v_buyer uuid := pg_temp.fulfillment_date_id(1);
  v_reservation uuid;
begin
  perform set_config('request.jwt.claim.sub', v_buyer::text, true);
  select r.reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.fulfillment_date_id(11), 'quantity', 1)),
    gen_random_uuid(), 'Fixture address', 'Fixture landmark') r;
  insert into pg_temp.date_orders select p_label, o.order_id
  from public.place_staging_test_order_v1(v_buyer, v_reservation) o;
end;
$$;

with fixture_users as (
  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.fulfillment_date_id(n), '91910442' || lpad(n::text, 4, '0'), statement_timestamp()
  from generate_series(1, 5) n
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;
insert into zooget_private.staging_checkout_testers (user_id) values (pg_temp.fulfillment_date_id(1));
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.fulfillment_date_id(2), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.fulfillment_date_id(2), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.fulfillment_date_id(2), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.fulfillment_date_id(3), 'rider', true, 'Fixture rider'),
  ('ramanathapuram-city-center', pg_temp.fulfillment_date_id(4), 'rider', true, 'Fixture alternate rider');
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.fulfillment_date_id(11), 'dated-fulfillment-fixture', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled, requires_lot_dates)
values ('ramanathapuram-city-center', pg_temp.fulfillment_date_id(11), 2500, 20, true, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by,
  expiry_kind, printed_expiry, sell_through_on, date_evidence_reference, date_verified_at, date_verified_by)
values (pg_temp.fulfillment_date_id(21), 'ramanathapuram-city-center', pg_temp.fulfillment_date_id(11), 'QA-442',
  'Private fixture supplier', 20, pg_temp.fulfillment_date_id(2), 'expiry',
  to_char((statement_timestamp() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD'),
  (statement_timestamp() at time zone 'Asia/Kolkata')::date + 1, 'PRIVATE-QA-442', statement_timestamp(),
  pg_temp.fulfillment_date_id(2));

do $$
begin
  perform pg_temp.date_stage_order(label)
  from unnest(array['confirmed', 'picking', 'review', 'packed', 'out', 'delivered']) label;
end;
$$;

select ok(not has_function_privilege('authenticated', 'zooget_private.order_lot_date_held(uuid,text,timestamptz)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'zooget_private.hub_fulfillment_v1(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.hub_fulfillment_v1(text)', 'EXECUTE'),
  'Only the scoped queue exposes new date information to staff');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.fulfillment_date_id(2)::text, true);
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
do $$
declare
  v_label text;
begin
  foreach v_label in array array['picking', 'review', 'packed', 'out', 'delivered'] loop
    if pg_temp.date_action(v_label, 'start_picking')->>'status' <> 'picking' then raise exception 'fixture could not pick'; end if;
  end loop;
  foreach v_label in array array['packed', 'out', 'delivered'] loop
    if not public.confirm_picked_lot_v1(pg_temp.date_order(v_label), pg_temp.fulfillment_date_id(11), 'QA-442')
      or pg_temp.date_action(v_label, 'pack')->>'status' <> 'packed'
      or pg_temp.date_action(v_label, 'assign_rider', pg_temp.fulfillment_date_id(3))->>'error_code' is not null then
      raise exception 'fixture could not verify, pack or assign';
    end if;
  end loop;
  foreach v_label in array array['out', 'delivered'] loop
    if pg_temp.date_action(v_label, 'dispatch')->>'status' <> 'out_for_delivery' then raise exception 'fixture could not dispatch'; end if;
  end loop;
end;
$$;
insert into date_facts
select 'open_case', to_jsonb(s.case_id) from public.report_stock_discrepancy_v1(
  pg_temp.date_order('review'), pg_temp.fulfillment_date_id(11), 1, gen_random_uuid()) s;
select set_config('request.jwt.claim.sub', pg_temp.fulfillment_date_id(1)::text, true);
insert into date_facts values ('out_pin', to_jsonb(public.get_order_delivery_pin_v1(pg_temp.date_order('out')))),
  ('delivered_pin', to_jsonb(public.get_order_delivery_pin_v1(pg_temp.date_order('delivered'))));
select ok((select value #>> '{}' from date_facts where name = 'out_pin') ~ '^[0-9]{6}$',
  'An assigned customer can see the PIN before cutoff');
select set_config('request.jwt.claim.sub', pg_temp.fulfillment_date_id(3)::text, true);
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
insert into date_facts select 'delivery_result', pg_temp.date_action('delivered', 'deliver', null, value #>> '{}',
  pg_temp.fulfillment_date_id(41)) from date_facts where name = 'delivered_pin';
select is((select value->>'status' from date_facts where name = 'delivery_result'), 'delivered',
  'An in-date physical lot can complete the handoff');
reset role;

-- Move the verified fixture past cutoff without rewriting its paid order, reservation, or trace.
update zooget_private.inventory_lots set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date - 1
where lot_id = pg_temp.fulfillment_date_id(21);
insert into date_facts select 'stock_before', to_jsonb(available_units) from zooget_private.hub_catalog
where product_id = pg_temp.fulfillment_date_id(11);

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.fulfillment_date_id(2)::text, true);
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.date_action('confirmed', 'start_picking', p_request => pg_temp.fulfillment_date_id(42))->>'error_code',
  'lot_date_hold', 'Cutoff blocks a new picking transition');
select is(pg_temp.date_action('confirmed', 'start_picking', p_request => pg_temp.fulfillment_date_id(42))->>'error_code',
  'lot_date_hold', 'The blocked request replays the same hold');
select throws_ok($$select public.confirm_picked_lot_v1(pg_temp.date_order('picking'), pg_temp.fulfillment_date_id(11), 'QA-442')$$,
  'P0001', 'lot_date_hold', 'Cutoff blocks a new physical pick confirmation');
select is(pg_temp.date_action('picking', 'pack')->>'error_code', 'lot_date_hold', 'Cutoff blocks packing');
select throws_ok($$select pg_temp.date_action('review', 'pack')$$, 'P0001', 'stock_discrepancy_open',
  'The existing open-shortage error takes priority over the cutoff on a pack request');
select is(pg_temp.date_action('packed', 'assign_rider', pg_temp.fulfillment_date_id(4))->>'error_code',
  'lot_date_hold', 'Cutoff blocks assignment to a different rider');
select is(pg_temp.date_action('packed', 'assign_rider', pg_temp.fulfillment_date_id(3))->>'error_code',
  'lot_date_hold', 'Cutoff also blocks a same-rider assignment with a new request');
select is(pg_temp.date_action('packed', 'dispatch')->>'error_code', 'lot_date_hold', 'Cutoff blocks dispatch before a PIN is created');
select throws_ok($$select public.reassign_staging_delivery_v1(pg_temp.date_order('out'), pg_temp.fulfillment_date_id(3),
  pg_temp.fulfillment_date_id(4), gen_random_uuid(), 'Fixture replacement attempt')$$,
  'P0001', 'lot_date_hold', 'A cutoff blocks live reassignment without rotating the current PIN');
select throws_ok($$select * from public.resolve_stock_discrepancy_v1(
  (select (value #>> '{}')::uuid from date_facts where name = 'open_case'))$$,
  'P0001', 'lot_date_hold', 'Resolving an open shortage cannot consume replacement stock after cutoff');
select ok(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders' @> jsonb_build_array(jsonb_build_object(
  'order_id', pg_temp.date_order('out'), 'lot_date_hold', true, 'allowed_actions', '[]'::jsonb)),
  'The held delivery remains discoverable without any next actions');
select set_config('request.jwt.claim.sub', pg_temp.fulfillment_date_id(1)::text, true);
select is(public.get_order_delivery_pin_v1(pg_temp.date_order('out')), null::text, 'The customer cannot reveal the PIN after cutoff');
select ok(public.customer_order_receipt_v1(pg_temp.date_order('out')) @> '{"fulfillment_notice":"lot_date_hold",
  "processed_refund_paise":0,"pending_refund_paise":0}'::jsonb
  and public.customer_order_receipt_v1(pg_temp.date_order('out'))::text not like '%PRIVATE-QA-442%',
  'Staging receipt shows the typed hold without exposing internal lot evidence or claiming a refund');
select set_config('request.jwt.claim.sub', pg_temp.fulfillment_date_id(3)::text, true);
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.date_action('out', 'deliver', null, (select value #>> '{}' from date_facts where name = 'out_pin'))->>'error_code',
  'lot_date_hold', 'A cached correct PIN cannot complete an expired handoff');
select is(pg_temp.date_action('out', 'deliver', null, 'wrong')->>'error_code', 'lot_date_hold',
  'An expired handoff does not consume another PIN attempt');
select is(pg_temp.date_action('delivered', 'deliver', null, (select value #>> '{}' from date_facts where name = 'delivered_pin'),
  pg_temp.fulfillment_date_id(41)), (select value from date_facts where name = 'delivery_result'),
  'The exact successful delivery replay survives the cutoff');
reset role;

select ok((select c.failed_attempts = 0 and to_jsonb(c.pin) = (select value from date_facts where name = 'out_pin')
    from zooget_private.order_delivery_challenges c where c.order_id = pg_temp.date_order('out'))
  and not exists (select 1 from zooget_private.order_delivery_challenges c where c.order_id = pg_temp.date_order('packed'))
  and (select count(*) = 1 from zooget_private.order_fulfillment_requests f
    where f.request_id = pg_temp.fulfillment_date_id(42) and f.error_code = 'lot_date_hold')
  and (select to_jsonb(c.available_units) = (select value from date_facts where name = 'stock_before')
    from zooget_private.hub_catalog c where c.product_id = pg_temp.fulfillment_date_id(11)),
  'Blocked requests keep their audit record without changing PIN, attempts, or stock');
set local role service_role;
select is((select refund_status from public.staging_order_cancellation_v1(pg_temp.fulfillment_date_id(1),
  pg_temp.date_order('confirmed'), true)), 'not_required', 'An approved sandbox owner cancellation can still complete');
reset role;
select ok((select to_jsonb(c.available_units) = (select value from date_facts where name = 'stock_before')
  from zooget_private.hub_catalog c where c.product_id = pg_temp.fulfillment_date_id(11)),
  'Staging cancellation withholds the expired traced units from sellable stock');

-- Move the cutoff back into the future but preserve a physical quarantine.
update zooget_private.inventory_lots
set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date + 1,
  date_quarantined_at = clock_timestamp(), date_quarantined_by = pg_temp.fulfillment_date_id(2),
  date_quarantine_reference = 'QA-442-QUARANTINE', date_quarantined_units = 14, date_quarantine_recorded_units = 14
where lot_id = pg_temp.fulfillment_date_id(21);
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.fulfillment_date_id(2)::text, true);
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select is(pg_temp.date_action('packed', 'dispatch')->>'error_code', 'lot_date_hold',
  'A physically quarantined lot cannot dispatch even before its cutoff');
reset role;

select * from finish();
rollback;
