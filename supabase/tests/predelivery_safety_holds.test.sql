begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

create function pg_temp.held_id(n integer)
returns uuid language sql immutable as $$
  select ('f4510000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

select ok(has_function_privilege('service_role',
    'public.pilot_safety_order_cancellation_v2(uuid,uuid,text,uuid,text,text)', 'execute')
  and not has_function_privilege('authenticated',
    'public.pilot_safety_order_cancellation_v2(uuid,uuid,text,uuid,text,text)', 'execute')
  and not has_function_privilege('anon',
    'public.pilot_safety_order_cancellation_v2(uuid,uuid,text,uuid,text,text)', 'execute'),
  'Only the validated service path can mutate paid safety holds');
select ok(has_function_privilege('authenticated', 'public.hub_pilot_safety_held_orders_v2(text)', 'execute')
  and not has_function_privilege('anon', 'public.hub_pilot_safety_held_orders_v2(text)', 'execute'),
  'Redacted hold discovery requires an authenticated session');
select throws_ok($$select * from public.pilot_safety_order_cancellation_v2(
  pg_temp.held_id(2), pg_temp.held_id(99), 'status')$$, 'P0001', 'cancellation_disabled',
  'The extended writer stays off in an undesignated database');

with fixture_users as (
  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.held_id(n), '916' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
  from generate_series(1, 5) n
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
values (pg_temp.held_id(1), now() - interval '1 hour', now() + interval '1 hour');

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
select pg_temp.held_id(n), 'predelivery-fixture-' || n, 'Fixture product ' || n, 'சோதனை பொருள்', '1 kg', 'pantry', true
from generate_series(11, 14) n;
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled, requires_lot_dates)
select 'ramanathapuram-city-center', pg_temp.held_id(n), 2500, 10, true, n in (11,12) from generate_series(11, 14) n;
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by,
  expiry_kind, printed_expiry, sell_through_on, date_evidence_reference, date_verified_at, date_verified_by)
select pg_temp.held_id(n + 10), 'ramanathapuram-city-center', pg_temp.held_id(n), 'HOLD-' || n, 'Fixture supplier', 10,
  pg_temp.held_id(2), case when n in (11,12) then 'expiry' end,
  case when n in (11,12) then to_char((now() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD') end,
  case when n in (11,12) then (now() at time zone 'Asia/Kolkata')::date + 1 end,
  case when n in (11,12) then 'Fixture date evidence' end,
  case when n in (11,12) then now() end, case when n in (11,12) then pg_temp.held_id(2) end
from generate_series(11, 14) n;

insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values (pg_temp.held_id(30), 'ramanathapuram-city-center', 500, 0, 25, 'Fixture hold pricing');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
select pg_temp.held_id(30), pg_temp.held_id(n), 2500, 100, 0 from generate_series(11, 14) n;
update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.held_id(30);

create temporary table held_orders (label text primary key, order_id uuid not null, quote_id uuid not null);
grant select on held_orders to authenticated, service_role;

create function pg_temp.make_held_order(p_label text, p_items integer[])
returns void language plpgsql as $$
declare
  v_reservation uuid;
  v_quote uuid;
  v_amount bigint;
  v_rp_order text := 'order_PreDelivery' || p_label;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.held_id(1)::text, true);
  select reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
    (select jsonb_agg(jsonb_build_object('product_id', pg_temp.held_id(n), 'quantity', 1)) from unnest(p_items) n),
    gen_random_uuid(), 'Synthetic delivery address', 'Synthetic delivery landmark');
  v_quote := (public.customer_checkout_quote_v1(v_reservation)->>'quote_id')::uuid;
  v_amount := (public.accept_checkout_quote_v1(v_reservation, v_quote)->>'payable_paise')::bigint;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.held_id(1), v_reservation, v_quote, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(pg_temp.held_id(1), v_reservation, v_quote, v_rp_order);
  if public.pilot_receive_razorpay_capture_v1(v_rp_order, 'pay_PreDelivery' || p_label, v_amount, 'INR') <> 'acknowledged' then
    raise exception 'Synthetic paid capture was not acknowledged';
  end if;
  insert into held_orders select p_label, o.id, v_quote from zooget_private.checkout_orders o where o.reservation_id = v_reservation;
end;
$$;

create function pg_temp.held_order(p_label text)
returns uuid language sql stable as $$
  select order_id from held_orders where label = p_label;
$$;

create function pg_temp.held_transition(p_label text, p_action text, p_rider uuid default null, p_pin text default null)
returns text language sql as $$
  select status from public.advance_order_fulfillment_v1(pg_temp.held_order(p_label), p_action, gen_random_uuid(), p_rider, p_pin);
$$;

create function pg_temp.held_prepare(p_label text, p_kind text, p_request integer, p_action text default 'prepare')
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql as $$
  select * from public.pilot_safety_order_cancellation_v2(
    pg_temp.held_id(2), pg_temp.held_order(p_label), p_action, pg_temp.held_id(p_request), 'Fixture incident ' || p_request, p_kind);
$$;

set constraints zooget_private.register_pilot_payment_receipt_case immediate;
do $$
begin
  perform pg_temp.make_held_order(f.label, f.products)
  from (values ('Confirmed', array[11]), ('Picking', array[11]), ('Packed', array[11]),
    ('Mixed', array[12,14]), ('Delivered', array[12]), ('RecallOnly', array[13]), ('Unaffected', array[14])) f(label, products);
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.held_id(3)::text, true);
select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
  jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
select is(pg_temp.held_transition('Picking', 'start_picking'), 'picking', 'The stock-review fixture enters picking');
select * from public.report_pilot_stock_discrepancy_v1(pg_temp.held_order('Picking'), pg_temp.held_id(11), 1, pg_temp.held_id(31));
select is(pg_temp.held_transition('RecallOnly', 'start_picking'), 'picking', 'The undated recall fixture enters picking');
do $$
declare
  v_label text;
  v_pin text;
begin
  foreach v_label in array array['Packed', 'Delivered', 'Mixed'] loop
    perform pg_temp.held_transition(v_label, 'start_picking');
    perform public.confirm_pilot_picked_lot_v1(pg_temp.held_order(v_label),
      pg_temp.held_id(case when v_label = 'Packed' then 11 else 12 end), case when v_label = 'Packed' then 'HOLD-11' else 'HOLD-12' end);
    if v_label = 'Mixed' then
      perform public.confirm_pilot_picked_lot_v1(pg_temp.held_order(v_label), pg_temp.held_id(14), 'HOLD-14');
    end if;
    perform pg_temp.held_transition(v_label, 'pack');
    if v_label <> 'Packed' then
      perform pg_temp.held_transition(v_label, 'assign_rider', pg_temp.held_id(3));
      perform pg_temp.held_transition(v_label, 'dispatch');
      perform set_config('request.jwt.claim.sub', pg_temp.held_id(1)::text, true);
      v_pin := public.get_order_delivery_pin_v1(pg_temp.held_order(v_label));
      if (v_pin ~ '^[0-9]{6}$') is not true then raise exception 'Fixture PIN missing'; end if;
      perform set_config('request.jwt.claim.sub', pg_temp.held_id(3)::text, true);
  perform set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
    jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
      if v_label = 'Delivered' then
        perform pg_temp.held_transition(v_label, 'deliver', null, v_pin);
      end if;
    end if;
  end loop;
end;
$$;
reset role;

-- A deterministic fixture of aging after capture, with no overnight wait.
update zooget_private.inventory_lots set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date - 1
where lot_id in (pg_temp.held_id(21), pg_temp.held_id(22));
insert into zooget_private.pilot_safety_cancellation_policies (revision, approval_reference, approved_by, approved_at, active)
values (pg_temp.held_id(40), 'Fixture packed date authority', pg_temp.held_id(2), clock_timestamp(), true);

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.held_id(2)::text, true);
set local request.jwt.claims = '{"aal":"aal1","user_metadata":{"aal":"aal2"}}';
select throws_ok($$select * from public.hub_pilot_safety_held_orders_v2('ramanathapuram-city-center')$$,
  '42501', 'mfa_required', 'Metadata cannot elevate discovery to MFA');
set local request.jwt.claims = '{"aal":"aal2"}';
select set_config('request.jwt.claim.sub', pg_temp.held_id(4)::text, true);
select throws_ok($$select * from public.hub_pilot_safety_held_orders_v2('ramanathapuram-city-center')$$,
  '42501', 'forbidden', 'Another hub admin cannot discover city-center holds');
select set_config('request.jwt.claim.sub', pg_temp.held_id(2)::text, true);
select results_eq($$select o.label, h.status, h.hold_kind, h.amount_paise, h.policy_eligible
  from public.hub_pilot_safety_held_orders_v2('ramanathapuram-city-center') h join held_orders o using (order_id)
  order by o.label$$,
  $$values ('Confirmed','confirmed','lot_date',3025::bigint,false), ('Mixed','out_for_delivery','lot_date',5525::bigint,true),
    ('Packed','packed','lot_date',3025::bigint,true), ('Picking','picking','lot_date',3025::bigint,false)$$,
  'V2 discovers date holds before packing but the original approval only authorizes packed and dispatched orders');
select results_eq($$select o.label from public.hub_pilot_safety_held_orders_v1('ramanathapuram-city-center') h
  join held_orders o using (order_id) order by o.label$$, $$values ('Mixed'), ('Packed')$$,
  'The old discovery route still has only packed and dispatched date holds');
select ok(not exists (select 1 from public.hub_pilot_safety_held_orders_v2('ramanathapuram-city-center') h
  where (to_jsonb(h) - array['order_id', 'status', 'updated_at', 'amount_paise', 'currency', 'policy_eligible', 'hold_kind']) <> '{}'::jsonb),
  'The new operator list returns no provider, buyer, rider, or incident data');
reset role;

select throws_ok($$select * from pg_temp.held_prepare('Confirmed', 'lot_date', 51)$$,
  'P0001', 'cancellation_disabled', 'The packed policy cannot authorize a confirmed order');
select throws_ok($$select * from pg_temp.held_prepare('Picking', 'lot_date', 52)$$,
  'P0001', 'cancellation_disabled', 'The packed policy cannot authorize a picking order');
select throws_ok($$select * from pg_temp.held_prepare('Unaffected', 'lot_date', 59)$$,
  'P0001', 'not_cancellable', 'An unaffected paid order cannot use safety closure');
select throws_ok($$select * from pg_temp.held_prepare('Delivered', 'lot_date', 58)$$,
  'P0001', 'not_cancellable', 'A delivered order cannot enter the pre-delivery route');
select throws_ok($$select * from public.pilot_safety_order_cancellation_v1(
  pg_temp.held_id(2), pg_temp.held_order('Confirmed'), 'prepare', pg_temp.held_id(51), 'Fixture incident 51')$$,
  'P0001', 'not_cancellable', 'The legacy service route keeps its previously approved narrower workflow');

create temporary table held_recall_ids (lot_id uuid primary key, recall_id uuid not null);
grant select, insert on held_recall_ids to authenticated;
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.held_id(2)::text, true);
insert into held_recall_ids
select lot_id, recall_id from public.start_pilot_product_recall_v1(pg_temp.held_id(22), 'Synthetic mixed recall');
insert into held_recall_ids
select lot_id, recall_id from public.start_pilot_product_recall_v1(pg_temp.held_id(23), 'Synthetic undated recall');
select results_eq($$select o.label, h.hold_kind, h.policy_eligible
  from public.hub_pilot_safety_held_orders_v2('ramanathapuram-city-center') h join held_orders o using (order_id)
  where o.label in ('Delivered','Mixed','RecallOnly','Unaffected') order by o.label$$,
  $$values ('Mixed','lot_recall',false), ('RecallOnly','lot_recall',false)$$,
  'A recall takes precedence over an older date hold and does not include delivered or unrelated orders');
select is((select count(*) from public.hub_pilot_safety_held_orders_v1('ramanathapuram-city-center') h
  where h.order_id = pg_temp.held_order('RecallOnly')), 0::bigint,
  'The legacy date list does not gain recall-only orders');
select set_config('request.jwt.claim.sub', pg_temp.held_id(1)::text, true);
select is(public.customer_pilot_order_receipt_v1(pg_temp.held_order('Delivered'))->>'fulfillment_notice', 'recall_notice',
  'The delivered order retains its independent recall notice');
select is(public.get_order_delivery_pin_v1(pg_temp.held_order('Mixed')), null::text,
  'The mixed hold hides the previously available handoff PIN');
reset role;

select throws_ok($$select * from pg_temp.held_prepare('Mixed', 'lot_date', 53)$$,
  'P0001', 'not_cancellable', 'A date preview cannot be submitted once a real recall takes precedence');
select throws_ok($$select * from pg_temp.held_prepare('Mixed', 'lot_recall', 53)$$,
  'P0001', 'cancellation_disabled', 'Packed-date approval cannot authorize a recall refund');
select throws_ok($$select * from public.pilot_safety_order_cancellation_v1(
  pg_temp.held_id(2), pg_temp.held_order('Mixed'), 'prepare', pg_temp.held_id(53), 'Fixture incident 53')$$,
  'P0001', 'not_cancellable', 'An earlier client cannot close mixed orders using date authority');
select is((select count(*) from zooget_private.pilot_order_cancellations), 0::bigint,
  'Every denied attempt leaves the original payment, trace and fulfillment open on hold');

insert into zooget_private.pilot_safety_cancellation_policies
  (revision, approval_reference, approved_by, approved_at, active, authority_scope)
values (pg_temp.held_id(41), 'Fixture early date authority', pg_temp.held_id(2), clock_timestamp(), true, 'lot_date_before_pack');
select throws_ok($$update zooget_private.pilot_safety_cancellation_policies set authority_scope = 'lot_recall'
  where revision = pg_temp.held_id(41)$$, 'P0001', 'cancellation_policy_immutable',
  'The immutable approval cannot be widened from dated pre-pack to recall');
select throws_ok($$select * from public.pilot_safety_order_cancellation_v1(
  pg_temp.held_id(2), pg_temp.held_order('Confirmed'), 'prepare', pg_temp.held_id(51), 'Fixture incident 51')$$,
  'P0001', 'not_cancellable', 'Approving an early-date policy cannot expand the legacy writer');

create temporary table held_attempts as select * from pg_temp.held_prepare('Confirmed', 'lot_date', 51);
insert into held_attempts select * from pg_temp.held_prepare('Picking', 'lot_date', 52);
select results_eq($$select a.safety_previous_status, a.safety_hold_kind, a.safety_policy_revision, a.amount_paise
  from zooget_private.pilot_order_cancellations a order by a.safety_previous_status$$,
  $$values ('confirmed','lot_date',pg_temp.held_id(41),3025::bigint), ('picking','lot_date',pg_temp.held_id(41),3025::bigint)$$,
  'Confirmed and picking paid orders close with immutable early-date provenance and the original full capture');
select ok(exists (select 1 from zooget_private.stock_discrepancies
  where order_id = pg_temp.held_order('Picking') and resolved_at is null and stock_after_units is null),
  'Safety closure preserves the stock evidence without claiming a physical replacement was allocated');
select is((select available_units from zooget_private.hub_catalog where product_id = pg_temp.held_id(11)), 7,
  'Early-date closure does not restock expired units or allocate extra stock');

insert into zooget_private.pilot_safety_cancellation_policies
  (revision, approval_reference, approved_by, approved_at, active, authority_scope)
values (pg_temp.held_id(42), 'Fixture recall authority', pg_temp.held_id(2), clock_timestamp(), true, 'lot_recall');
select throws_ok($$select * from pg_temp.held_prepare('Packed', null, 55)$$,
  'P0001', 'invalid_request', 'The expanded service writer requires the reviewed hold code');

create temporary table held_stock_before as
select product_id, available_units from zooget_private.hub_catalog where product_id in (pg_temp.held_id(12),pg_temp.held_id(13),pg_temp.held_id(14));
insert into held_attempts select * from pg_temp.held_prepare('Mixed', 'lot_recall', 53);
insert into held_attempts select * from pg_temp.held_prepare('RecallOnly', 'lot_recall', 54);
select ok((select a.safety_hold_kind = 'lot_recall' and a.safety_policy_revision = pg_temp.held_id(42)
    and a.safety_previous_status = 'out_for_delivery' and a.amount_paise = 5525 and a.policy_revision is null
    and a.safety_lot_evidence @> jsonb_build_array(jsonb_build_object('lot_id', c.lot_id, 'recall_id', c.recall_id))
  from zooget_private.pilot_order_cancellations a, held_recall_ids c
  where a.order_id = pg_temp.held_order('Mixed') and c.lot_id = pg_temp.held_id(22)),
  'The mixed cancellation pins the actual recalled lot, incident, recall policy and complete original charge');
select ok((select a.safety_hold_kind = 'lot_recall' and a.safety_policy_revision = pg_temp.held_id(42)
    and a.safety_previous_status = 'picking'
    and a.safety_lot_evidence @> jsonb_build_array(jsonb_build_object('lot_id', c.lot_id, 'recall_id', c.recall_id))
  from zooget_private.pilot_order_cancellations a, held_recall_ids c
  where a.order_id = pg_temp.held_order('RecallOnly') and c.lot_id = pg_temp.held_id(23)),
  'An actual undated traced recall can close an undelivered paid order under its own policy');
select results_eq($$select product_id, outcome, quantity
  from zooget_private.pilot_order_cancellation_stock where order_id = pg_temp.held_order('Mixed') order by product_id$$,
  $$values (pg_temp.held_id(12),'safety_withheld',1),(pg_temp.held_id(14),'safety_withheld',1)$$,
  'Both the recalled line and the unaffected companion are accounted for as withheld');
select results_eq($$select product_id, available_units from zooget_private.hub_catalog
  where product_id in (pg_temp.held_id(12),pg_temp.held_id(13),pg_temp.held_id(14)) order by product_id$$,
  $$select product_id, available_units from held_stock_before order by product_id$$,
  'Mixed and recall-only closure never returns physical units to automatic sale');
select ok(not exists (select 1 from zooget_private.order_delivery_challenges where order_id = pg_temp.held_order('Mixed')),
  'Dispatched recall closure physically removes its outstanding delivery challenge');
select is((select attempt_id from pg_temp.held_prepare('Mixed', 'lot_recall', 53)),
  (select attempt_id from held_attempts where order_id = pg_temp.held_order('Mixed')),
  'Retrying exact mixed-hold closure retains the original shared refund identity');
select ok((select legacy.attempt_id = prepared.attempt_id and not legacy.should_submit
  from public.pilot_safety_order_cancellation_v1(pg_temp.held_id(5), pg_temp.held_order('Mixed'), 'status') legacy
  join held_attempts prepared using (attempt_id)),
  'The legacy status route can reconcile an existing mixed attempt without authorizing a submission');
select throws_ok($$select * from pg_temp.held_prepare('Mixed', 'lot_date', 53, 'authorize')$$,
  'P0001', 'request_conflict', 'The submitted hold code stays bound to the original prepared attempt');
select ok((select checked.should_submit and checked.refund_receipt = prepared.refund_receipt
  from pg_temp.held_prepare('Mixed', 'lot_recall', 53, 'authorize') checked join held_attempts prepared using (attempt_id)),
  'Fresh provider authorization uses the exact original refund amount and receipt');
select is((select r.refund_status from held_attempts a
  cross join lateral public.record_pilot_safety_order_refund_v1(pg_temp.held_id(5), a.order_id, a.attempt_id,
    a.provider_payment_id, a.provider_order_id, 'rfnd_PreDeliveryMixed', a.refund_receipt, a.amount_paise, a.currency, 'processed') r
  where a.order_id = pg_temp.held_order('Mixed')), 'processed', 'A second staff actor reconciles the exact simulated refund');
select ok((select verified and amount_paise = 5525 from public.pilot_settlement_evidence_v1(pg_temp.held_id(5),
  array['pay_PreDeliveryMixed'], array['rfnd_PreDeliveryMixed']) where kind = 'refund'),
  'Settlement verifies the same full refund and original capture exactly once');
select is((select refund_status from public.pilot_safety_order_cancellation_owner_status_v1(
  pg_temp.held_id(1), pg_temp.held_order('Mixed'))), 'processed', 'The original shopper receives the same terminal status');
select is((select count(*) from zooget_private.pilot_order_cancellations where order_id = pg_temp.held_order('Mixed')), 1::bigint,
  'Replays and reconciliation leave one refund attempt for the mixed order');
select is((select count(*) from zooget_private.pilot_provider_refund_bindings
  where ledger = 'cancelled_order' and provider_refund_id = 'rfnd_PreDeliveryMixed'), 1::bigint,
  'The mixed order uses the shared cancelled-order refund ledger exactly once');

select * from finish();
rollback;
