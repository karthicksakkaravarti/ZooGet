begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

create function pg_temp.held_id(n integer)
returns uuid language sql immutable as $$
  select ('f4520000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

with fixture_users as (
  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.held_id(n), '916' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
  from generate_series(1, 6) n
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('other-safety-hub', 'ramanathapuram', 'Other safety hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.held_id(2), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.held_id(3), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.held_id(3), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.held_id(3), 'rider', true, 'Fixture rider'),
  ('other-safety-hub', pg_temp.held_id(4), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.held_id(5), 'admin', true, null);

do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values (pg_temp.held_id(10), 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', now() - interval '30 minutes', now() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug where z.id = pg_temp.held_id(10);
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.held_id(n), now() - interval '1 hour', now() + interval '1 hour'
from unnest(array[1, 6]) n;

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
select pg_temp.held_id(n), 'shortage-fixture-' || n, 'Fixture product ' || n, 'சோதனை பொருள்', '1 kg', 'pantry', true
from generate_series(11, 16) n;
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled, requires_lot_dates)
select 'ramanathapuram-city-center', pg_temp.held_id(n), 2500, 10, true, n = 14 from generate_series(11, 16) n;
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by,
  expiry_kind, printed_expiry, sell_through_on, date_evidence_reference, date_verified_at, date_verified_by)
select pg_temp.held_id(n + 10), 'ramanathapuram-city-center', pg_temp.held_id(n), 'SHORT-' || n, 'Fixture supplier', 10,
  pg_temp.held_id(2), case when n = 14 then 'expiry' end,
  case when n = 14 then to_char((now() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD') end,
  case when n = 14 then (now() at time zone 'Asia/Kolkata')::date + 1 end,
  case when n = 14 then 'Fixture date evidence' end,
  case when n = 14 then now() end, case when n = 14 then pg_temp.held_id(2) end
from generate_series(11, 16) n;

insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values (pg_temp.held_id(30), 'ramanathapuram-city-center', 500, 0, 25, 'Fixture hold pricing');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
select pg_temp.held_id(30), pg_temp.held_id(n), 2500, 100, 0 from generate_series(11, 16) n;
update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.held_id(30);

create temporary table held_orders (label text primary key, order_id uuid not null, quote_id uuid not null);
grant select on held_orders to authenticated, service_role;

create function pg_temp.make_held_order(p_label text, p_items integer[])
returns void language plpgsql as $$
declare
  v_reservation uuid;
  v_quote uuid;
  v_amount bigint;
  v_rp_order text := 'order_Shortage' || p_label;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.held_id(1)::text, true);
  select reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
    (select jsonb_agg(jsonb_build_object('product_id', pg_temp.held_id(n), 'quantity', 1)) from unnest(p_items) n),
    gen_random_uuid(), 'Synthetic delivery address', 'Synthetic delivery landmark');
  v_quote := (public.customer_checkout_quote_v1(v_reservation)->>'quote_id')::uuid;
  v_amount := (public.accept_checkout_quote_v1(v_reservation, v_quote)->>'payable_paise')::bigint;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.held_id(1), v_reservation, v_quote, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(pg_temp.held_id(1), v_reservation, v_quote, v_rp_order);
  if public.pilot_receive_razorpay_capture_v1(v_rp_order, 'pay_Shortage' || p_label, v_amount, 'INR') <> 'acknowledged' then
    raise exception 'Synthetic paid capture was not acknowledged';
  end if;
  insert into held_orders select p_label, o.id, v_quote from zooget_private.checkout_orders o where o.reservation_id = v_reservation;
end;
$$;

create function pg_temp.held_order(p_label text)
returns uuid language sql stable as $$
  select order_id from held_orders where label = p_label;
$$;

create temporary table shortage_cases (label text primary key, case_id uuid not null);
grant insert, select on shortage_cases to authenticated;
create function pg_temp.report_fixture_shortage(p_case text, p_order text, p_product integer)
returns void language sql as $$
  insert into shortage_cases select p_case, r.case_id
  from public.report_pilot_stock_discrepancy_v1(pg_temp.held_order(p_order), pg_temp.held_id(p_product), 1, gen_random_uuid()) r;
$$;

create temporary table shortage_reviews (label text primary key, order_id uuid not null, case_id uuid not null, reviewed_at timestamptz not null);
grant insert, select, update on shortage_reviews to authenticated;
create function pg_temp.review_fixture_shortage(p_label text)
returns void language sql as $$
  insert into shortage_reviews
  select p_label, h.order_id, h.stock_case_id, h.updated_at
  from public.hub_pilot_safety_held_orders_v3('ramanathapuram-city-center') h
  where h.order_id = pg_temp.held_order(p_label) and h.hold_kind = 'stock_shortage'
  on conflict (label) do update set case_id = excluded.case_id, reviewed_at = excluded.reviewed_at;
$$;

create function pg_temp.submit_fixture_shortage(p_label text, p_action text default 'prepare',
  p_case uuid default null, p_revision_override timestamptz default null)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql as $$
  select a.* from shortage_reviews r cross join lateral public.pilot_safety_order_cancellation_v3(
    pg_temp.held_id(2), r.order_id, p_action, r.order_id, 'Synthetic terminal shortage review',
    'stock_shortage', coalesce(p_case, r.case_id), coalesce(p_revision_override, r.reviewed_at)
  ) a where r.label = p_label;
$$;

select ok(has_function_privilege('service_role',
    'public.pilot_safety_order_cancellation_v3(uuid,uuid,text,uuid,text,text,uuid,timestamptz)', 'execute')
  and not has_function_privilege('authenticated',
    'public.pilot_safety_order_cancellation_v3(uuid,uuid,text,uuid,text,text,uuid,timestamptz)', 'execute')
  and not has_function_privilege('anon',
    'public.hub_pilot_safety_held_orders_v3(text)', 'execute'),
  'The new writer is service-only and the operator preview excludes anonymous access');

set constraints zooget_private.register_pilot_payment_receipt_case immediate;
do $$
begin
  perform pg_temp.make_held_order(f.label, f.products)
  from (values ('Multi', array[11,12]), ('Replaceable', array[11]), ('Supply', array[13]),
    ('Dated', array[14]), ('Recalled', array[15]), ('Trace', array[16])) f(label, products);
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.held_id(3)::text, true);
select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
  jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
do $$
declare
  f held_orders;
begin
  for f in select * from held_orders loop
    if (select status from public.advance_order_fulfillment_v1(f.order_id, 'start_picking', gen_random_uuid(), null, null))
      is distinct from 'picking' then raise exception 'Fixture could not enter picking'; end if;
  end loop;
end;
$$;
select pg_temp.report_fixture_shortage('Multi older feasible', 'Multi', 11);
select pg_temp.report_fixture_shortage('Multi unavailable', 'Multi', 12);
select pg_temp.report_fixture_shortage('Replaceable', 'Replaceable', 11);
select pg_temp.report_fixture_shortage('Supply', 'Supply', 13);
select pg_temp.report_fixture_shortage('Dated', 'Dated', 14);
select pg_temp.report_fixture_shortage('Recalled', 'Recalled', 15);
select pg_temp.report_fixture_shortage('Trace', 'Trace', 16);
reset role;

update zooget_private.hub_catalog set available_units = case when product_id = pg_temp.held_id(13) then 1 else 0 end
where product_id in (pg_temp.held_id(12), pg_temp.held_id(13), pg_temp.held_id(14), pg_temp.held_id(15));
update zooget_private.inventory_lots set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date - 1
where lot_id = pg_temp.held_id(24);
-- Create a fresh lot beside a retired original by directly arranging synthetic
-- evidence. Existing stock in the fresh lot cannot satisfy the old exact trace.
update zooget_private.inventory_lots set retired_at = clock_timestamp() where lot_id = pg_temp.held_id(26);
insert into zooget_private.inventory_lots (hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('ramanathapuram-city-center', pg_temp.held_id(16), 'SHORT-16-NEW', 'Fixture fresh lot', 9, pg_temp.held_id(2));

create temporary table reserved_replacement (reservation_id uuid not null);
grant insert, select on reserved_replacement to authenticated;
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.held_id(6)::text, true);
insert into reserved_replacement
select reservation_id from public.reserve_checkout_v2(9.5,78.5,
  jsonb_build_array(jsonb_build_object('product_id',pg_temp.held_id(13),'quantity',1)),
  gen_random_uuid(), 'Synthetic held address', 'Synthetic held landmark');
select set_config('request.jwt.claim.sub', pg_temp.held_id(2)::text, true);
select * from public.start_pilot_product_recall_v1(pg_temp.held_id(25), 'Synthetic higher-priority recall');

set local request.jwt.claims = '{"aal":"aal1","user_metadata":{"aal":"aal2"}}';
select throws_ok($$select * from public.hub_pilot_safety_held_orders_v3('ramanathapuram-city-center')$$,
  '42501', 'mfa_required', 'An actual MFA claim is required for shortage discovery');
set local request.jwt.claims = '{"aal":"aal2"}';
select results_eq($$select o.label, h.hold_kind, h.stock_case_count, h.policy_eligible
  from public.hub_pilot_safety_held_orders_v3('ramanathapuram-city-center') h join held_orders o using (order_id)
  order by o.label$$,
  $$values ('Dated','lot_date',null::integer,false),('Multi','stock_shortage',2,false),
    ('Recalled','lot_recall',null::integer,false),('Supply','stock_shortage',1,false),('Trace','stock_shortage',1,false)$$,
  'V3 discovers genuine shortages, honors held units and exact lot availability, and preserves higher hold priority');
select ok((select h.stock_case_id is null and h.stock_case_count is null
  from public.hub_pilot_safety_held_orders_v3('ramanathapuram-city-center') h where h.order_id = pg_temp.held_order('Dated')),
  'A higher-priority date hold carries no shortage request evidence');
select ok((select h.stock_case_id = c.case_id and h.amount_paise = 5525 and h.currency = 'INR'
  from public.hub_pilot_safety_held_orders_v3('ramanathapuram-city-center') h, shortage_cases c
  where h.order_id = pg_temp.held_order('Multi') and c.label = 'Multi unavailable'),
  'The oldest unavailable case is selected even when a different, older case can be replaced');
select is((select count(*) from public.hub_pilot_safety_held_orders_v2('ramanathapuram-city-center')), 2::bigint,
  'The old date and recall client does not gain stock shortage authority');
select pg_temp.review_fixture_shortage('Multi');
select pg_temp.review_fixture_shortage('Supply');
select pg_temp.review_fixture_shortage('Trace');
reset role;
select is((select count(*) from zooget_private.pilot_safety_cancellation_policies where authority_scope = 'stock_shortage'),
  0::bigint, 'No live shortage policy is supplied by the migration');
select throws_ok($$select * from pg_temp.submit_fixture_shortage('Multi')$$, 'P0001', 'cancellation_disabled',
  'An actual missing item does not authorize the full refund by itself');

insert into zooget_private.pilot_safety_cancellation_policies
  (revision, approval_reference, approved_by, approved_at, active, authority_scope)
values (pg_temp.held_id(42), 'Synthetic paid shortage approval', pg_temp.held_id(2), clock_timestamp(), true, 'stock_shortage');
select throws_ok($$select * from public.pilot_safety_order_cancellation_v2(
  pg_temp.held_id(2), pg_temp.held_order('Multi'), 'prepare', pg_temp.held_id(43), 'Synthetic shortage', 'stock_shortage')$$,
  'P0001', 'invalid_request', 'Old writer cannot supply new required review evidence');
select throws_ok($$select * from public.pilot_safety_order_cancellation_v3(
  pg_temp.held_id(2), pg_temp.held_order('Multi'), 'prepare', pg_temp.held_id(43), 'Synthetic shortage', 'stock_shortage')$$,
  'P0001', 'invalid_request', 'A terminal finding requires both the exact shortage case and the reviewed order version');

select throws_ok($$select * from pg_temp.submit_fixture_shortage(
  'Multi', 'prepare', (select case_id from shortage_cases where label = 'Multi older feasible'))$$,
  'P0001', 'not_cancellable', 'The caller cannot pick a more convenient but replaceable case');
select throws_ok($$select * from pg_temp.submit_fixture_shortage(
  'Multi', 'prepare', (select case_id from shortage_cases where label = 'Replaceable'))$$,
  'P0001', 'not_cancellable', 'A case from another paid order cannot be substituted');
select throws_ok($$select a.* from held_orders f join zooget_private.checkout_orders o on o.id = f.order_id
  join shortage_cases c on c.label = f.label cross join lateral public.pilot_safety_order_cancellation_v3(
    pg_temp.held_id(2), o.id, 'prepare', pg_temp.held_id(43), 'Synthetic shortage', 'stock_shortage',
    c.case_id, o.fulfillment_updated_at) a where f.label = 'Replaceable'$$,
  'P0001', 'not_cancellable', 'An order with only replaceable discrepancies cannot be cancelled through this policy');
select throws_ok($$select a.* from held_orders f join zooget_private.checkout_orders o on o.id = f.order_id
  join shortage_cases c on c.label = f.label cross join lateral public.pilot_safety_order_cancellation_v3(
    pg_temp.held_id(2), o.id, 'prepare', f.order_id, 'Synthetic shortage', 'stock_shortage',
    c.case_id, o.fulfillment_updated_at) a where f.label = 'Dated'$$,
  'P0001', 'not_cancellable', 'A shortage approval cannot bypass an overlapping date hold');
select throws_ok($$select a.* from held_orders f join zooget_private.checkout_orders o on o.id = f.order_id
  join shortage_cases c on c.label = f.label cross join lateral public.pilot_safety_order_cancellation_v3(
    pg_temp.held_id(2), o.id, 'prepare', f.order_id, 'Synthetic shortage', 'stock_shortage',
    c.case_id, o.fulfillment_updated_at) a where f.label = 'Recalled'$$,
  'P0001', 'not_cancellable', 'A shortage approval cannot bypass an overlapping recall');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.held_id(6)::text, true);
select ok(public.release_checkout_v1((select reservation_id from reserved_replacement)),
  'An unrelated buyer releases the unit that had stopped stock replacement');
reset role;
select throws_ok($$select * from pg_temp.submit_fixture_shortage('Supply')$$,
  'P0001', 'not_cancellable', 'A previously eligible shortage rejects if a released hold makes replacement possible');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.held_id(2)::text, true);
select is((select d.status from shortage_cases c
  cross join lateral public.resolve_pilot_stock_discrepancy_v1(c.case_id) d where c.label = 'Multi older feasible'),
  'resolved', 'Staff can still allocate the other SKU using the actual paid replacement path');
reset role;
select throws_ok($$select * from pg_temp.submit_fixture_shortage('Multi')$$,
  'P0001', 'not_cancellable', 'Replacing a companion item invalidates the whole order review even when the selected case stayed open');
set local role authenticated;
select pg_temp.review_fixture_shortage('Multi');
reset role;

create temporary table physical_shortage_stock as
select product_id, available_units from zooget_private.hub_catalog
where product_id in (pg_temp.held_id(11),pg_temp.held_id(12),pg_temp.held_id(16));
create temporary table prepared_shortages as select * from pg_temp.submit_fixture_shortage('Multi');
insert into prepared_shortages select * from pg_temp.submit_fixture_shortage('Trace');
select ok((select a.safety_hold_kind = 'stock_shortage' and a.safety_authority_scope = 'stock_shortage'
    and a.safety_policy_revision = pg_temp.held_id(42) and a.safety_previous_status = 'picking'
    and a.safety_shortage_case_id = r.case_id and a.safety_shortage_reviewed_at = r.reviewed_at
    and a.safety_shortage_evidence @> jsonb_build_array(jsonb_build_object('case_id', r.case_id, 'replacement_available', false))
    and a.safety_lot_evidence is null and a.amount_paise = 5525 and a.provider_refund_id is null
  from zooget_private.pilot_order_cancellations a join shortage_reviews r using (order_id) where r.label = 'Multi'),
  'A full cancellation pins the independent policy, exact reviewed case, timestamp, original gross and physical evidence');
select ok((select d.resolved_at is null and d.resolved_by is null and d.stock_after_units is null
  from zooget_private.stock_discrepancies d join shortage_cases c using (case_id) where c.label = 'Multi unavailable'),
  'The terminal finding does not record a fictional stock replacement');
select results_eq($$select product_id, outcome from zooget_private.pilot_order_cancellation_stock
  where order_id = pg_temp.held_order('Multi') order by product_id$$,
  $$values (pg_temp.held_id(11),'safety_withheld'), (pg_temp.held_id(12),'safety_withheld')$$,
  'Both the existing physical companion and unavailable line remain withheld from automatic resale');
select results_eq($$select c.product_id, c.available_units from zooget_private.hub_catalog c
  join physical_shortage_stock p using (product_id) order by c.product_id$$,
  $$select product_id, available_units from physical_shortage_stock order by product_id$$,
  'Terminal shortage leaves all inventory counts unchanged, including stock from a different lot');
select is((select attempt_id from pg_temp.submit_fixture_shortage('Multi')),
  (select attempt_id from prepared_shortages where order_id = pg_temp.held_order('Multi')),
  'Exact retry stays on the original refund attempt after order closure');
select throws_ok($$select * from pg_temp.submit_fixture_shortage('Multi', 'authorize', null,
  (select reviewed_at + interval '1 microsecond' from shortage_reviews where label = 'Multi'))$$,
  'P0001', 'request_conflict', 'Authorization binds the complete timestamp precision, including microseconds');
select ok((select should_submit from pg_temp.submit_fixture_shortage('Multi', 'authorize')),
  'Explicit authorization permits submission of the exact originally reviewed attempt');
select ok((select not should_submit and refund_status = 'pending'
  from public.pilot_safety_order_cancellation_v3(pg_temp.held_id(5), pg_temp.held_order('Multi'), 'status')),
  'A second active admin can read the same pending attempt without submitting');
select is((select r.refund_status from prepared_shortages a
  cross join lateral public.record_pilot_safety_order_refund_v1(pg_temp.held_id(5), a.order_id, a.attempt_id,
    a.provider_payment_id, a.provider_order_id, 'rfnd_ShortageMulti', a.refund_receipt, a.amount_paise, a.currency, 'processed') r
  where a.order_id = pg_temp.held_order('Multi')), 'processed', 'Verified mock refund binds to the original paid order');
select ok((select verified and amount_paise = 5525 from public.pilot_settlement_evidence_v1(pg_temp.held_id(5),
  array['pay_ShortageMulti'], array['rfnd_ShortageMulti']) where kind = 'refund'),
  'Settlement reads the single original charge and this one full refund');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.held_id(2)::text, true);
select is((select count(*) from public.hub_pilot_stock_discrepancies_v1('ramanathapuram-city-center')
  where order_id = pg_temp.held_order('Multi')), 0::bigint, 'A terminal shortage no longer offers a replacement action');
select set_config('request.jwt.claim.sub', pg_temp.held_id(1)::text, true);
select ok((select receipt->>'status' = 'cancelled' and receipt->>'fulfillment_notice' is null
  and (receipt->>'processed_refund_paise')::bigint = 5525
  from (select public.customer_pilot_order_receipt_v1(pg_temp.held_order('Multi')) receipt) r),
  'Buyer sees cancellation and the processed refund without a stale picking stock notice');
reset role;

select * from finish();
rollback;
