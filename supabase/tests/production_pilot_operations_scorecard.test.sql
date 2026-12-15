begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
set local timezone = 'America/Los_Angeles';
select no_plan();

create function pg_temp.scorecard_actor(n integer) returns uuid language sql immutable as $$
  select ('f3800000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;
create function pg_temp.scorecard_today() returns date language sql stable as $$
  select (statement_timestamp() at time zone 'Asia/Kolkata')::date;
$$;
create function pg_temp.scorecard_report(p_start date default pg_temp.scorecard_today() - 3,
  p_end date default pg_temp.scorecard_today()) returns jsonb language sql stable as $$
  select public.get_pilot_operations_scorecard(p_start, p_end);
$$;

select ok(has_function_privilege('authenticated', 'public.get_pilot_operations_scorecard(date,date)', 'execute')
  and not has_function_privilege('anon', 'public.get_pilot_operations_scorecard(date,date)', 'execute')
  and not has_function_privilege('service_role', 'public.get_pilot_operations_scorecard(date,date)', 'execute')
  and not has_table_privilege('authenticated', 'zooget_private.pilot_operations_capture_evidence', 'select'),
  'Only an authenticated member can invoke the aggregate and cannot read its underlying payment evidence');

with fixture_users as (
  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.scorecard_actor(n), '91738' || lpad(n::text, 7, '0'), statement_timestamp()
  from generate_series(1, 8) n
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('other-scorecard-hub', 'ramanathapuram', 'Other scorecard hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.scorecard_actor(2), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.scorecard_actor(3), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.scorecard_actor(3), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.scorecard_actor(4), 'rider', true, 'Fixture rider'),
  ('ramanathapuram-city-center', pg_temp.scorecard_actor(5), 'admin', false, null),
  ('other-scorecard-hub', pg_temp.scorecard_actor(6), 'admin', true, null);

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(2)::text, true);
select throws_ok($$select pg_temp.scorecard_report()$$, 'P0001', 'pilot_scorecard_disabled',
  'The staging project does not offer the report to its authorized admin');
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(1)::text, true);
select throws_ok($$select pg_temp.scorecard_report()$$, '42501', 'forbidden',
  'An unprivileged customer learns nothing about the project designation');
reset role;
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
set constraints zooget_private.register_pilot_payment_receipt_case immediate;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(2)::text, true);
select ok(pg_temp.scorecard_report() @> '{"approval":{"ready":false,"intake_enabled":false,
  "approved_zone_revision":null,"approved_window_revision":null},"capacity":null,
  "delivery":{"accepted":0,"on_time_basis_points":null},"finance":{"bank_match_verified":false}}'::jsonb,
  'A clean paid project has a readable empty report and no implied deployment or bank approval');
select is(jsonb_array_length(pg_temp.scorecard_report(pg_temp.scorecard_today() - 30)->'days'), 31,
  'The inclusive window accepts up to 31 dates, including dates with no orders');
select is(pg_temp.scorecard_report(pg_temp.scorecard_today(), pg_temp.scorecard_today())->>'time_zone', 'Asia/Kolkata',
  'The date window is always India Standard Time even when the caller timezone is elsewhere');
select throws_ok($$select pg_temp.scorecard_report(null)$$, 'P0001', 'invalid_request', 'Missing start is rejected');
select throws_ok($$select pg_temp.scorecard_report(pg_temp.scorecard_today(), null)$$,
  'P0001', 'invalid_request', 'Missing end is rejected');
select throws_ok($$select pg_temp.scorecard_report(pg_temp.scorecard_today() - 31)$$,
  'P0001', 'invalid_request', 'A 32-day query cannot be requested');
select throws_ok($$select pg_temp.scorecard_report(pg_temp.scorecard_today(), pg_temp.scorecard_today() + 1)$$,
  'P0001', 'invalid_request', 'Future date ranges are rejected');
select throws_ok($$select pg_temp.scorecard_report(pg_temp.scorecard_today(), pg_temp.scorecard_today() - 1)$$,
  'P0001', 'invalid_request', 'An inverted range is rejected');
select throws_ok($$select pg_temp.scorecard_report('-infinity'::date)$$,
  'P0001', 'invalid_request', 'Infinite dates do not reach range arithmetic');
select throws_ok($$select pg_temp.scorecard_report('0001-01-01 BC'::date, '0001-01-02 BC'::date)$$,
  'P0001', 'invalid_request', 'Dates outside the four-digit year range are rejected');

select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(3)::text, true);
select throws_ok($$select pg_temp.scorecard_report()$$, '42501', 'forbidden', 'A picker and dispatcher cannot see finances');
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(4)::text, true);
select throws_ok($$select pg_temp.scorecard_report()$$, '42501', 'forbidden', 'A rider cannot see the report');
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(5)::text, true);
select throws_ok($$select pg_temp.scorecard_report()$$, '42501', 'forbidden', 'A deactivated admin cannot see the report');
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(6)::text, true);
select throws_ok($$select pg_temp.scorecard_report()$$, '42501', 'forbidden', 'An unrelated hub admin cannot see the report');
reset role;

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled) values
  ('f3810000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
    extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', clock_timestamp() - interval '40 min', clock_timestamp() + interval '1 hour', 20);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = 'f3810000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.scorecard_actor(n), clock_timestamp() - interval '1 hour', clock_timestamp() + interval '1 hour'
from unnest(array[1,7,8]) n;
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('f3820000-0000-4000-8000-000000000001', 'scorecard-fixture-rice', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', 'f3820000-0000-4000-8000-000000000001', 2800, 100, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('f3830000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  'f3820000-0000-4000-8000-000000000001', 'SCORECARD-LOT', 'Fixture supplier', 100, pg_temp.scorecard_actor(2));
insert into zooget_private.pilot_pricing_policies (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise,
  delivery_additional_tax_paise, approval_reference)
values ('f3840000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 500, 20, 25, 'Fixture pricing approval');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise,
  included_tax_paise, additional_tax_paise)
values ('f3840000-0000-4000-8000-000000000001', 'f3820000-0000-4000-8000-000000000001', 2800, 100, 17);
update zooget_private.pilot_pricing_policies set active = true where revision = 'f3840000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_order_cancellation_policies (approval_reference, approved_by, approved_at, active)
values ('Fixture cancellation approval', pg_temp.scorecard_actor(2), statement_timestamp(), true);
insert into zooget_private.pilot_item_refund_policies (approval_reference, approved_by, approved_at, allow_missing, active)
values ('Fixture item refund approval', pg_temp.scorecard_actor(2), statement_timestamp(), true, true);

create temporary table scorecard_orders (label text primary key, order_id uuid, reservation_id uuid, quote_id uuid, amount bigint);
create function pg_temp.scorecard_book(p_label text, p_mode text default 'webhook')
returns text language plpgsql as $$
declare
  v_buyer constant uuid := pg_temp.scorecard_actor(1);
  v_products constant jsonb := '[{"product_id":"f3820000-0000-4000-8000-000000000001","quantity":2}]';
  v_reservation uuid;
  v_quote uuid;
  v_amount bigint;
  v_state text;
  v_order uuid;
begin
  perform set_config('request.jwt.claim.sub', v_buyer::text, true);
  select r.reservation_id into strict v_reservation from public.reserve_checkout_v2(
    9.5, 78.5, v_products, gen_random_uuid(), 'Fixture buyer private street', 'Fixture private landmark') r;
  v_quote := (public.customer_checkout_quote_v1(v_reservation)->>'quote_id')::uuid;
  v_amount := (public.accept_checkout_quote_v1(v_reservation, v_quote)->>'payable_paise')::bigint;
  perform 1 from public.pilot_checkout_payment_attempt_v1(v_buyer, v_reservation, v_quote, true);
  if p_mode = 'unmatched_then_direct' then
    if public.pilot_receive_razorpay_capture_v1('order_Score' || p_label, 'pay_Score' || p_label, v_amount, 'INR')
        <> 'unmatched' then
      raise exception 'expected_unmatched';
    end if;
  end if;
  perform 1 from public.pilot_bind_checkout_payment_v1(v_buyer, v_reservation, v_quote, 'order_Score' || p_label);
  if p_mode in ('direct', 'unmatched_then_direct') then
    select c.status into strict v_state from public.pilot_record_checkout_capture_v1(
      'order_Score' || p_label, 'pay_Score' || p_label, v_amount, 'INR') c;
  elsif p_mode = 'expired' then
    update zooget_private.checkout_reservations set created_at = now() - interval '3 minutes',
      expires_at = now() - interval '1 minute' where id = v_reservation;
    v_state := public.pilot_receive_razorpay_capture_v1('order_Score' || p_label, 'pay_Score' || p_label, v_amount, 'INR');
  elsif p_mode = 'no_capture' then
    -- A corrupt order snapshot must surface in the diagnostics without looking paid.
    insert into zooget_private.checkout_orders (reservation_id, hub_slug, subtotal_paise, items, created_at)
    select r.id, r.hub_slug, r.subtotal_paise, r.items, clock_timestamp()
    from zooget_private.checkout_reservations r where r.id = v_reservation;
    v_state := 'missing';
  else
    v_state := public.pilot_receive_razorpay_capture_v1('order_Score' || p_label, 'pay_Score' || p_label, v_amount, 'INR');
  end if;
  select o.id into v_order from zooget_private.checkout_orders o where o.reservation_id = v_reservation;
  insert into scorecard_orders values (p_label, v_order, v_reservation, v_quote, v_amount);
  return v_state;
end;
$$;

select is(pg_temp.scorecard_book('Fast', 'unmatched_then_direct'), 'confirmed',
  'A valid direct confirmation can coexist with an initially unbound earlier signed receipt');
select is(pg_temp.scorecard_book('Slow'), 'acknowledged', 'A signed capture creates another accepted order');
select is(pg_temp.scorecard_book('Cancelled', 'direct'), 'confirmed', 'A capture without a webhook is canonical evidence');
select is(pg_temp.scorecard_book('Duplicate'), 'acknowledged', 'Duplicate PIN evidence fixture is paid');
select is(pg_temp.scorecard_book('Disputed'), 'acknowledged', 'A later conflict cannot erase a canonically accepted order');
select is(pg_temp.scorecard_book('NoHandoff'), 'acknowledged', 'A paid order may lack handoff evidence');
select is(pg_temp.scorecard_book('Overdue'), 'acknowledged', 'An open overdue fixture is paid');
select is(pg_temp.scorecard_book('Underway'), 'acknowledged', 'A current, not-yet-due fixture is paid');
select is(pg_temp.scorecard_book('Expired', 'expired'), 'refund_required', 'A lone late capture has no accepted order');
select is(pg_temp.scorecard_book('NoCapture', 'no_capture'), 'missing', 'An irreversible ledger discrepancy remains visible');

create function pg_temp.scorecard_step(p_label text, p_action text, p_rider uuid default null, p_pin text default null)
returns text language sql as $$
  select coalesce(f.error_code, f.status) from scorecard_orders o
  cross join lateral public.advance_order_fulfillment_v1(o.order_id, p_action, gen_random_uuid(), p_rider, p_pin) f
  where o.label = p_label;
$$;

select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(3)::text, true);
select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
  jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
select is(pg_temp.scorecard_step('Fast', 'start_picking'), 'picking', 'The picker enters the paid fulfillment path');
select lives_ok($$select public.confirm_pilot_picked_lot_v1(order_id, 'f3820000-0000-4000-8000-000000000001',
  'SCORECARD-LOT') from scorecard_orders where label = 'Fast'$$, 'A staff pick produces lot evidence for the exact two units');
select is(pg_temp.scorecard_step('Fast', 'pack'), 'packed', 'The exact confirmed items pack');
select is(pg_temp.scorecard_step('Fast', 'assign_rider', pg_temp.scorecard_actor(4)), 'packed', 'A dispatcher assigns the rider');
select is(pg_temp.scorecard_step('Fast', 'dispatch'), 'out_for_delivery', 'Dispatch creates a customer handoff PIN');
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(1)::text, true);
create temporary table scorecard_pin as
select public.get_order_delivery_pin_v1(order_id) as pin from scorecard_orders where label = 'Fast';
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(4)::text, true);
select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
  jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
select is(pg_temp.scorecard_step('Fast', 'deliver', null, (select case when pin = '000000' then '111111' else '000000' end
  from scorecard_pin)), 'pin_invalid', 'A rejected PIN must not count as a successful handoff');
select is(pg_temp.scorecard_step('Fast', 'deliver', null, (select pin from scorecard_pin)), 'delivered',
  'A real successful PIN transition supplies the handoff log');
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(3)::text, true);
select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
  jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
select is(pg_temp.scorecard_step('Overdue', 'start_picking'), 'picking', 'A picking order can be in stock review');

-- Preserve the production shapes and shift their clock values to exercise IST
-- midnight, a precise 20-minute boundary, and overdue cohorts deterministically.
create temporary table scorecard_history as
select o.*, (pg_temp.scorecard_today() - 2)::timestamp at time zone 'Asia/Kolkata' as midnight
from scorecard_orders o where o.label not in ('Underway', 'Expired', 'NoCapture');
alter table zooget_private.pilot_checkout_quotes disable trigger guard_pilot_quote_acceptance;
update zooget_private.pilot_checkout_quotes q set accepted_at = h.midnight - interval '24 min'
from scorecard_history h where h.quote_id = q.quote_id;
alter table zooget_private.pilot_checkout_quotes enable trigger guard_pilot_quote_acceptance;
update zooget_private.checkout_payments p set created_at = h.midnight - interval '23 min'
from scorecard_history h where h.reservation_id = p.reservation_id;
update zooget_private.checkout_captures c set received_at = h.midnight + interval '3 min'
from scorecard_history h where h.reservation_id = c.reservation_id;
update zooget_private.pilot_razorpay_capture_receipts r set received_at = h.midnight + case h.label
  when 'Fast' then -interval '5 min' when 'Slow' then interval '0 min' else interval '2 min' end
from scorecard_history h where r.provider_payment_id = 'pay_Score' || h.label;
update zooget_private.checkout_orders o set created_at = h.midnight + interval '5 min',
  fulfillment_updated_at = h.midnight + interval '15 min'
from scorecard_history h where h.order_id = o.id;
update zooget_private.order_inventory_lots t set picked_at = h.midnight + interval '6 min'
from scorecard_history h where h.order_id = t.order_id and t.picked_at is not null;
update zooget_private.order_fulfillment_requests f set result_updated_at = h.midnight + interval '15 min',
  recorded_at = h.midnight + interval '15 min' + interval '1 second'
from scorecard_history h where h.label = 'Fast' and f.order_id = h.order_id and f.action = 'deliver' and f.error_code is null;
update zooget_private.order_inventory_lots t set picked_at = h.midnight + interval '9 min', picked_by = pg_temp.scorecard_actor(3)
from scorecard_history h where h.label in ('Slow','Duplicate','Disputed','NoHandoff') and h.order_id = t.order_id;
update zooget_private.checkout_orders o set status = 'delivered', rider_id = pg_temp.scorecard_actor(4),
  fulfillment_updated_at = h.midnight + interval '21 min'
from scorecard_history h where h.label in ('Slow','Duplicate','Disputed','NoHandoff') and h.order_id = o.id;
insert into zooget_private.order_fulfillment_requests (order_id, actor_id, request_id, action, result_status,
  result_updated_at, result_rider_id, recorded_at)
select o.id, o.rider_id, gen_random_uuid(), 'deliver', 'delivered', o.fulfillment_updated_at, o.rider_id,
  o.fulfillment_updated_at + interval '1 second'
from scorecard_history h join zooget_private.checkout_orders o on o.id = h.order_id
cross join generate_series(1, case h.label when 'Duplicate' then 2 else 1 end)
where h.label in ('Slow','Duplicate','Disputed');
create temporary table scorecard_cancellation as
select c.* from scorecard_orders o
cross join lateral public.pilot_order_cancellation_v1(pg_temp.scorecard_actor(1), o.order_id, 'prepare') c
where o.label = 'Cancelled';
select is((select refund_status from scorecard_cancellation), 'pending',
  'A real approved cancellation contributes an accepted miss and a distinct refund ledger');
select is((select r.refund_status from scorecard_cancellation c cross join lateral public.record_pilot_order_refund_v1(
  pg_temp.scorecard_actor(1), c.order_id, c.attempt_id, c.provider_payment_id, c.provider_order_id, 'rfnd_ScoreOrder',
  c.refund_receipt, c.amount_paise, 'INR', 'processed') r), 'processed', 'Full cancellation refund records exact provider evidence');

create temporary table scorecard_item_refund as
select f.* from scorecard_orders o cross join lateral public.pilot_item_refund_v1(pg_temp.scorecard_actor(2), o.order_id,
  'f3850000-0000-4000-8000-000000000002', 'prepare', 'f3820000-0000-4000-8000-000000000001', 1, 'missing') f
where o.label = 'Fast';
select is((select r.refund_status from scorecard_item_refund f cross join lateral public.record_pilot_item_refund_v1(
  pg_temp.scorecard_actor(2), f.order_id, f.request_id, f.attempt_id, f.provider_payment_id, f.provider_order_id,
  'rfnd_ScoreItem', f.refund_receipt, f.amount_paise, f.currency, 'processed') r), 'processed',
  'The delivered order has an item refund for exactly one unit plus its accepted additional tax');

select is(public.pilot_receive_razorpay_capture_v1('order_ScoreDisputed', 'pay_ScoreDisputed', 1000, 'INR'), 'needs_review',
  'A divergent signed tuple creates a real payment review exception');
select is(public.pilot_receive_razorpay_capture_v1('order_ScoreUnmatched', 'pay_ScoreUnmatched', 6159, 'INR'), 'unmatched',
  'An unrelated signed receipt without a binding is counted only in the review queue');
select is(public.pilot_receive_razorpay_capture_v1('order_ScoreFast', 'pay_ScoreExtra', 6159, 'INR'), 'refund_required',
  'A second charge against the same binding is captured as a refund case');

insert into zooget_private.stock_discrepancies (order_id, product_id, name_en, name_ta, missing_units, reported_by, request_id)
select o.order_id, 'f3820000-0000-4000-8000-000000000001', 'Fixture rice', 'அரிசி', 1,
  pg_temp.scorecard_actor(3), gen_random_uuid() from scorecard_orders o where o.label = 'Overdue';

create temporary table scorecard_holds (buyer integer, reservation_id uuid);
do $$
declare
  v_buyer integer;
begin
  foreach v_buyer in array array[7,8] loop
    perform set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(v_buyer)::text, true);
    insert into scorecard_holds
    select v_buyer, r.reservation_id from public.reserve_checkout_v2(9.5, 78.5,
      '[{"product_id":"f3820000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid(),
      'Fixture hold private street', 'Fixture hold private landmark') r;
  end loop;
end;
$$;
update zooget_private.checkout_reservations set created_at = now() - interval '10 minutes', expires_at = now() - interval '1 minute'
where id = (select reservation_id from scorecard_holds where buyer = 8);
insert into zooget_private.product_recalls (lot_id, reason, opened_by, quarantined_units)
values ('f3830000-0000-4000-8000-000000000001', 'Fixture recall action', pg_temp.scorecard_actor(2), 0);

select is((select status from public.pilot_capture_refund_v1(pg_temp.scorecard_actor(2),
  (select case_id from zooget_private.pilot_payment_review_cases where provider_payment_id = 'pay_ScoreExtra'),
  'prepare', 'Duplicate fixture capture', 'f3850000-0000-4000-8000-000000000001')), 'pending',
  'An exact extra capture creates a refund claim');
select is((select status from public.record_pilot_capture_refund_v1(pg_temp.scorecard_actor(2),
  (select case_id from zooget_private.pilot_payment_review_cases where provider_payment_id = 'pay_ScoreExtra'),
  'f3850000-0000-4000-8000-000000000001', 'pay_ScoreExtra', 'order_ScoreFast', 'rfnd_ScoreDuplicate',
  6159, 'INR', 'ZG-P-f3850000000040008000000000000001', 'processed')), 'processed',
  'The provider refund is verified in the ledger without implying bank settlement');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.scorecard_actor(2)::text, true);
create temporary table scorecard_result as select pg_temp.scorecard_report() as payload;
select is((select payload->'delivery' from scorecard_result),
  '{"accepted":8,"on_time":1,"late":1,"cancelled":1,"open_overdue":1,"open_within_window":1,
    "unverified":3,"on_time_basis_points":1250}'::jsonb,
  'The denominator retains all eight accepted paid orders, including cancellation, unfinished work, and disputed proof');
select ok((select payload->'days'->0 @> '{"accepted":0,"on_time_basis_points":null}'::jsonb
  and payload->'days'->1 @> '{"accepted":7,"on_time":1,"late":1,"on_time_basis_points":1428}'::jsonb
  and payload->'days'->3 @> '{"accepted":1,"open_within_window":1}'::jsonb from scorecard_result),
  'Orders are grouped by accepted date in IST, while the 20-minute clock includes exact earlier receipt time');
select is((select payload->'evidence' from scorecard_result),
  '{"order_activity_days":2,"ordered_units":16,"picked_units_with_lot_evidence":10}'::jsonb,
  'Activity and exact lot counts are transparent and do not equate to audited quality');
select ok((select payload->'approval' @> '{"hub_enabled":true,"checkout_enabled":true,"intake_enabled":true,
  "zone_enabled":true,"schedule_enforced":true,"ready":true}'::jsonb
  and payload #>> '{approval,approved_zone_revision}' = payload #>> '{approval,current_zone_revision}'
  and payload #>> '{approval,approved_window_revision}' = payload #>> '{approval,current_window_revision}'
  and payload->'capacity' @> '{"order_limit":20,"accepted":9,"held":1,"remaining":10}'::jsonb from scorecard_result),
  'Approval revisions match and advisory capacity counts all allocated orders and only unexpired unmatched holds');
select is((select payload->'exceptions' from scorecard_result),
  '{"unmatched_captures":1,"conflicting_captures":1,"late_capture_refunds":1,"stock_holds":1,
    "recall_holds":2,"unverified_handoffs":2,"open_overdue":1,"missing_payment_evidence":2}'::jsonb,
  'Current live queues distinguish capture, stock, recall, deadline, and deficient handoff evidence');
select is((select payload->'finance' from scorecard_result),
  '{"confirmed_captures":7,"confirmed_capture_paise":43113,"refund_required_captures":2,
    "refund_required_capture_paise":12318,"additional_captures":1,"processed_refunds":3,
    "processed_refund_paise":15135,"bank_match_verified":false}'::jsonb,
  'Finance excludes contested captures, counts additional receipts separately, and verifies all three refund ledgers');
select ok((select jsonb_array_length(payload->'overdue_orders') = 1
    and payload->'overdue_orders'->0 @> '{"status":"picking"}'::jsonb
    and payload #>> '{overdue_orders,0,order_reference}' ~ '^[A-F0-9]{8}$'
    and (payload #>> '{overdue_orders,0,deadline_at}')::timestamptz =
      ((pg_temp.scorecard_today() - 2)::timestamp at time zone 'Asia/Kolkata') + interval '22 minutes'
  from scorecard_result), 'An overdue order shows only its short operational reference, status and original deadline');
select ok(pg_temp.scorecard_report(pg_temp.scorecard_today()-3, pg_temp.scorecard_today()-3) @>
  '{"delivery":{"accepted":0},"finance":{"confirmed_captures":1,"processed_refunds":0},
  "exceptions":{"stock_holds":1,"conflicting_captures":1}}'::jsonb,
  'Financial activity has its own IST day and current exceptions remain visible while browsing that day');
select ok((select payload::text !~ '(pay_Score|order_Score|rfnd_Score|Fixture buyer|Fixture private|Fixture rider|provider_payment_id)'
  from scorecard_result), 'The report has no buyer contacts, PIN, rider identity, or provider identifiers');
reset role;

update zooget_private.service_zones set enabled = false where id = 'f3810000-0000-4000-8000-000000000001';
update zooget_private.staging_checkout_window_policies set revision = gen_random_uuid()
where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
select ok(pg_temp.scorecard_report()->'approval' @> '{"intake_enabled":true,"zone_enabled":false,"ready":false}'::jsonb
  and pg_temp.scorecard_report() #>> '{approval,approved_zone_revision}'
    <> pg_temp.scorecard_report() #>> '{approval,current_zone_revision}'
  and pg_temp.scorecard_report() #>> '{approval,approved_window_revision}'
    <> pg_temp.scorecard_report() #>> '{approval,current_window_revision}',
  'Unapproved revisions disable readiness without hiding operations evidence');
reset role;
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
update zooget_private.staging_checkout_windows set cancelled_at = now() where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
select ok(pg_temp.scorecard_report() @> '{"approval":{"checkout_enabled":false,"ready":false},"capacity":null,
  "delivery":{"accepted":8},"finance":{"processed_refunds":3}}'::jsonb,
  'A paused intake or closed window never prevents staff from reviewing paid order and refund history');

select * from finish();
rollback;
