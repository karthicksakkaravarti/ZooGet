begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

create function pg_temp.safety_actor(n integer)
returns uuid language sql immutable as $$
  select ('f3400000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

with fixture_users as (
  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.safety_actor(n), '918' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
  from generate_series(1, 5) n
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('other-aftercare-hub', 'ramanathapuram', 'Other aftercare hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active) values
  ('ramanathapuram-city-center', pg_temp.safety_actor(2), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.safety_actor(3), 'dispatcher', true),
  ('other-aftercare-hub', pg_temp.safety_actor(4), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.safety_actor(5), 'admin', false),
  ('ramanathapuram-city-center', pg_temp.safety_actor(3), 'picker', true);
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name)
values ('ramanathapuram-city-center', pg_temp.safety_actor(3), 'rider', true, 'Fixture rider');

select throws_ok($$select * from public.pilot_safety_order_cancellation_v1(
  pg_temp.safety_actor(2), gen_random_uuid(), 'status')$$, 'P0001', 'cancellation_disabled',
  'The new writer is closed in an undesignated database');
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('f3410000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 min', statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = 'f3410000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
values (pg_temp.safety_actor(1), statement_timestamp() - interval '1 hour', statement_timestamp() + interval '1 hour');
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('f3420000-0000-4000-8000-000000000001', 'pilot-cancel-rice', 'Cancellation rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', 'f3420000-0000-4000-8000-000000000001', 2800, 10, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('f3430000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  'f3420000-0000-4000-8000-000000000001', 'Cancellation-Fixture-Lot', 'Fixture supplier', 10, pg_temp.safety_actor(2));
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('f3440000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 500, 0, 25, 'Fixture cancellation pricing');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('f3440000-0000-4000-8000-000000000001', 'f3420000-0000-4000-8000-000000000001', 2800, 100, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = 'f3440000-0000-4000-8000-000000000001';

create temporary table safety_orders (
  ref text primary key, id uuid, quote_id uuid, provider_order_id text, provider_payment_id text
);
grant select on safety_orders to authenticated, service_role;
create function pg_temp.make_safety_order(p_ref text, p_product_id uuid)
returns void language plpgsql as $$
declare
  v_reservation uuid;
  v_quote uuid;
  v_order uuid;
  v_payment text := 'pay_Safety' || p_ref;
  v_provider_order text := 'order_Safety' || p_ref;
  v_payable bigint;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.safety_actor(1)::text, true);
  select r.reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', p_product_id, 'quantity', 1)),
    gen_random_uuid(), 'Private cancellation address', 'Private cancellation landmark') r;
  v_quote := (public.customer_checkout_quote_v1(v_reservation)->>'quote_id')::uuid;
  v_payable := (public.accept_checkout_quote_v1(v_reservation, v_quote)->>'payable_paise')::bigint;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.safety_actor(1), v_reservation, v_quote, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(pg_temp.safety_actor(1), v_reservation, v_quote, v_provider_order);
  if public.pilot_receive_razorpay_capture_v1(v_provider_order, v_payment, v_payable, 'INR') <> 'acknowledged' then
    raise exception 'Payment fixture failed';
  end if;
  select o.id into strict v_order from zooget_private.checkout_orders o where o.reservation_id = v_reservation;
  insert into safety_orders values (p_ref, v_order, v_quote, v_provider_order, v_payment);
end;
$$;

-- Reconciliation sees provider case mappings during this transaction.
set constraints zooget_private.register_pilot_payment_receipt_case immediate;

create function pg_temp.safety_order(p_ref text)
returns uuid language sql stable as $$
  select id from safety_orders where ref = p_ref;
$$;

create function pg_temp.safety_cutoff(p_at date)
returns void language sql as $$
  update zooget_private.inventory_lots set expiry_kind = 'expiry',
    printed_expiry = to_char((clock_timestamp() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD'),
    sell_through_on = p_at, date_evidence_reference = 'Safety fixture', date_verified_at = clock_timestamp(),
    date_verified_by = pg_temp.safety_actor(2)
  where lot_id = 'f3430000-0000-4000-8000-000000000001';
$$;

create function pg_temp.advance_safety(p_ref text, p_action text, p_rider uuid default null)
returns text language sql as $$
  select status from public.advance_order_fulfillment_v1(
    pg_temp.safety_order(p_ref), p_action, gen_random_uuid(), p_rider, null);
$$;

create function pg_temp.safety_action(p_ref text, p_action text, p_actor integer default 2,
  p_request uuid default null, p_incident text default null)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql as $$
  select * from public.pilot_safety_order_cancellation_v1(
    pg_temp.safety_actor(p_actor), pg_temp.safety_order(p_ref), p_action, p_request, p_incident);
$$;

create temporary table safety_refunds (
  order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean
);

create function pg_temp.record_safety(p_status text, p_refund text, p_amount_delta bigint default 0)
returns text language sql as $$
  select r.refund_status from safety_refunds a
  cross join lateral public.record_pilot_safety_order_refund_v1(
    pg_temp.safety_actor(5), a.order_id, a.attempt_id, a.provider_payment_id, a.provider_order_id,
    p_refund, a.refund_receipt, a.amount_paise + p_amount_delta, a.currency, p_status) r
  where a.order_id = pg_temp.safety_order('Packed');
$$;

select pg_temp.safety_cutoff((clock_timestamp() at time zone 'Asia/Kolkata')::date + 1);
do $$
begin
  perform pg_temp.make_safety_order(p.ref, 'f3420000-0000-4000-8000-000000000001')
  from unnest(array['Packed', 'Dispatched', 'Unpicked']) as p(ref);
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.safety_actor(3)::text, true);
select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
  jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid()))::text, true);
select is(pg_temp.advance_safety('Packed', 'start_picking'), 'picking', 'First synthetic paid order enters picking');
select is(pg_temp.advance_safety('Dispatched', 'start_picking'), 'picking', 'Second synthetic paid order enters picking');
select ok(public.confirm_pilot_picked_lot_v1(pg_temp.safety_order('Packed'),
  'f3420000-0000-4000-8000-000000000001', 'Cancellation-Fixture-Lot'), 'First paid order confirms its lot');
select ok(public.confirm_pilot_picked_lot_v1(pg_temp.safety_order('Dispatched'),
  'f3420000-0000-4000-8000-000000000001', 'Cancellation-Fixture-Lot'), 'Second paid order confirms its lot');
select is(pg_temp.advance_safety('Packed', 'pack'), 'packed', 'First order stays packed');
select is(pg_temp.advance_safety('Dispatched', 'pack'), 'packed', 'Second order is packed');
select is(pg_temp.advance_safety('Dispatched', 'assign_rider', pg_temp.safety_actor(3)), 'packed', 'Second order is assigned');
select is(pg_temp.advance_safety('Dispatched', 'dispatch'), 'out_for_delivery', 'Second order is out for delivery');
select set_config('request.jwt.claim.sub', pg_temp.safety_actor(1)::text, true);
select ok(public.get_order_delivery_pin_v1(pg_temp.safety_order('Dispatched')) ~ '^[0-9]{6}$',
  'The shopper originally had a handoff PIN');
select throws_ok($$select * from public.pilot_safety_order_cancellation_v1(
  pg_temp.safety_actor(2), pg_temp.safety_order('Packed'), 'status')$$,
  '42501', 'permission denied for function pilot_safety_order_cancellation_v1', 'Buyer JWT cannot call the service writer');
reset role;

select is((select count(*) from zooget_private.pilot_safety_cancellation_policies), 0::bigint,
  'Migration leaves the independent policy empty');
select throws_ok($$select * from pg_temp.safety_action('Packed', 'prepare', 2, gen_random_uuid(), 'A')$$,
  'P0001', 'not_cancellable', 'Packing alone does not create eligibility');
select pg_temp.safety_cutoff((clock_timestamp() at time zone 'Asia/Kolkata')::date - 1);
select throws_ok($$select * from pg_temp.safety_action('Packed', 'prepare', 2, gen_random_uuid(), 'A')$$,
  'P0001', 'cancellation_disabled', 'A dated hold stays blocked before approval');
select throws_ok($$select * from pg_temp.safety_action('Packed', 'prepare', 4, gen_random_uuid(), 'A')$$,
  '42501', 'forbidden', 'A different hub admin has no actor authority');
select throws_ok($$select * from pg_temp.safety_action('Packed', 'prepare', 5, gen_random_uuid(), 'A')$$,
  '42501', 'forbidden', 'An inactive city-center admin has no actor authority');

set local role authenticated;
set local request.jwt.claims = '{"aal":"aal1","user_metadata":{"aal":"aal2"}}';
select set_config('request.jwt.claim.sub', pg_temp.safety_actor(2)::text, true);
select throws_ok($$select * from public.hub_pilot_safety_held_orders_v1('ramanathapuram-city-center')$$,
  '42501', 'mfa_required', 'Metadata cannot elevate the held-order read');
set local request.jwt.claims = '{"aal":"aal2"}';
select set_config('request.jwt.claim.sub', pg_temp.safety_actor(3)::text, true);
select throws_ok($$select * from public.hub_pilot_safety_held_orders_v1('ramanathapuram-city-center')$$,
  '42501', 'forbidden', 'Rider, picker and dispatcher memberships do not confer admin eligibility');
select set_config('request.jwt.claim.sub', pg_temp.safety_actor(2)::text, true);
select is((select count(*) from public.hub_pilot_safety_held_orders_v1('ramanathapuram-city-center')
  where not policy_eligible and amount_paise = 3325 and currency = 'INR'), 2::bigint,
  'MFA admin can see the two held orders and original totals before policy approval');
reset role;

insert into zooget_private.pilot_safety_cancellation_policies (approval_reference, approved_by, approved_at, active)
values ('Separate synthetic staff approval', pg_temp.safety_actor(2), clock_timestamp(), true);
select throws_ok($$update zooget_private.pilot_safety_cancellation_policies set approval_reference = 'Edited approval'$$,
  'P0001', 'cancellation_policy_immutable', 'Accepted approval provenance is immutable');
select throws_ok($$select * from pg_temp.safety_action('Unpicked', 'prepare', 2, gen_random_uuid(), 'A')$$,
  'P0001', 'not_cancellable', 'An unpicked order never becomes a staff post-packing cancellation');
select throws_ok($$select * from pg_temp.safety_action('Packed', 'prepare', 2, gen_random_uuid(), 'invalid@reference')$$,
  'P0001', 'invalid_request', 'Incident evidence uses the approved identifier syntax');
set local role authenticated;
select is((select count(*) from public.hub_pilot_safety_held_orders_v1('ramanathapuram-city-center') where policy_eligible),
  2::bigint, 'Independent approval allows both date-held candidates');
reset role;

select is((select available_units from zooget_private.hub_catalog
  where product_id = 'f3420000-0000-4000-8000-000000000001'), 7, 'Initial paid holds consumed three physical units');
insert into safety_refunds
select * from pg_temp.safety_action('Packed', 'prepare', 2, 'f3460000-0000-4000-8000-000000000001', ' A ');
select ok((select should_submit and refund_status = 'pending' and amount_paise = 3325
  and refund_receipt ~ '^ZG-C-[a-f0-9]{32}$' from safety_refunds), 'The staff attempt uses the shared refund identity and captured gross');
select ok((select a.policy_revision is null and a.safety_policy_revision is not null
    and q.cancellation_policy_revision is null and a.safety_previous_status = 'packed'
    and a.safety_incident_reference = 'A' and jsonb_array_length(a.safety_lot_evidence) = 1
  from zooget_private.pilot_order_cancellations a join safety_orders s on s.id = a.order_id
  join zooget_private.pilot_checkout_quotes q on q.quote_id = s.quote_id), 'Cancellation pins separate provenance and keeps original quote untouched');
select is((select available_units from zooget_private.hub_catalog
  where product_id = 'f3420000-0000-4000-8000-000000000001'), 7, 'Packed stock never returns to automatic sale');
select is((select outcome from zooget_private.pilot_order_cancellation_stock where order_id = pg_temp.safety_order('Packed')),
  'safety_withheld', 'Each captured physical line keeps a withheld disposition');
select is((select attempt_id from pg_temp.safety_action('Packed', 'prepare', 2, 'f3460000-0000-4000-8000-000000000001', 'A')),
  (select attempt_id from safety_refunds), 'The exact request replays one attempt');
select throws_ok($$select * from pg_temp.safety_action('Packed', 'authorize', 2, 'f3460000-0000-4000-8000-000000000001', 'B')$$,
  'P0001', 'request_conflict', 'The initial incident cannot be changed before authorization');
select ok((select should_submit from pg_temp.safety_action('Packed', 'authorize', 2, 'f3460000-0000-4000-8000-000000000001', 'A')),
  'Immediate authorization permits a verified submit');
select ok((select not should_submit from pg_temp.safety_action('Packed', 'status')), 'Status never authorizes a provider mutation');
select throws_ok($$select * from public.pilot_order_cancellation_v1(pg_temp.safety_actor(1), pg_temp.safety_order('Packed'), 'status')$$,
  'P0001', 'safety_cancellation', 'The ordinary customer route cannot acquire the staff refund identity');
select throws_ok($$select r.* from safety_refunds a cross join lateral public.record_pilot_order_refund_v1(
  pg_temp.safety_actor(1), a.order_id, a.attempt_id, a.provider_payment_id, a.provider_order_id,
  'rfnd_SafetyPacked', a.refund_receipt, a.amount_paise, a.currency, 'processed') r$$,
  'P0001', 'safety_cancellation', 'The ordinary writeback route cannot finalize a staff refund');
select is((select refund_status from public.pilot_safety_order_cancellation_owner_status_v1(
  pg_temp.safety_actor(1), pg_temp.safety_order('Packed'))), 'pending', 'The original buyer gets sanitized status');
select is((select count(*) from public.pilot_safety_order_cancellation_owner_status_v1(
  pg_temp.safety_actor(4), pg_temp.safety_order('Packed'))), 0::bigint, 'A different buyer sees no order or refund');

insert into safety_refunds
select * from pg_temp.safety_action('Dispatched', 'prepare', 2, 'f3460000-0000-4000-8000-000000000002', 'Handoff 2');
select is((select status from zooget_private.checkout_orders where id = pg_temp.safety_order('Dispatched')), 'cancelled',
  'An approved date hold safely stops an order already out for delivery');
select ok(not exists (select 1 from zooget_private.order_delivery_challenges where order_id = pg_temp.safety_order('Dispatched')),
  'Safety cancellation retires the earlier handoff PIN');
select ok((select rider_id = pg_temp.safety_actor(3) from zooget_private.checkout_orders where id = pg_temp.safety_order('Dispatched')),
  'Safety cancellation preserves the recorded delivery assignment');
select is(public.pilot_receive_razorpay_capture_v1('order_SafetyDispatched', 'pay_SafetyDispatched', 3326, 'INR'),
  'needs_review', 'Conflicting signed evidence arrives before the staff refund is authorized');
select ok((select refund_status = 'needs_review' and not should_submit from pg_temp.safety_action(
  'Dispatched', 'authorize', 2, 'f3460000-0000-4000-8000-000000000002', 'Handoff 2')),
  'New capture conflict is held for review with no provider authorization');

update zooget_private.hub_staff_memberships set active = true where user_id = pg_temp.safety_actor(5) and role = 'admin';
update zooget_private.hub_staff_memberships set active = false where user_id = pg_temp.safety_actor(2) and role = 'admin';
update zooget_private.pilot_safety_cancellation_policies set active = false;
select throws_ok($$select * from pg_temp.safety_action('Packed', 'resume')$$,
  '42501', 'forbidden', 'A former city-center admin cannot resume');
select ok((select r.attempt_id = a.attempt_id and r.should_submit from pg_temp.safety_action('Packed', 'resume', 5) r
  join safety_refunds a using (attempt_id)), 'A different active admin can resume the historical attempt without incident entry');
select ok((select should_submit from pg_temp.safety_action('Packed', 'authorize_resume', 5)),
  'The recovering admin needs a fresh authorization against the same capture');
select ok(exists (select 1 from zooget_private.pilot_order_refund_events e join safety_refunds a using (attempt_id)
  where a.order_id = pg_temp.safety_order('Packed') and e.actor_id = pg_temp.safety_actor(5)
    and e.event_kind = 'safety_resume_authorized'), 'The actual replacement actor is recorded');
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.safety_actor(5)::text, true);
select results_eq($$select refund_status, safety_cancellation, retryable
  from public.hub_pilot_safety_refund_recovery_v1('ramanathapuram-city-center')
  order by retryable desc$$, $$values ('pending'::text,true,true), ('needs_review'::text,true,false)$$,
  'Admin recovery separates an actionable pending attempt and a conflict case');
reset role;
select throws_ok($$select pg_temp.record_safety('processed', 'rfnd_SafetyPacked', -1)$$,
  'P0001', 'refund_conflict', 'Refund record rejects an amount differing from original checkout total');
select is(pg_temp.record_safety('processed', 'rfnd_SafetyPacked'), 'processed', 'Exact simulated provider refund becomes processed');
select is(pg_temp.record_safety('pending', 'rfnd_SafetyPacked'), 'processed', 'A stale provider view cannot regress a terminal refund');
select throws_ok($$select pg_temp.record_safety('processed', 'rfnd_OtherPayment')$$,
  'P0001', 'refund_conflict', 'Processed attempt cannot change provider refund identity');
select is((select ledger from zooget_private.pilot_provider_refund_bindings where provider_refund_id = 'rfnd_SafetyPacked'),
  'cancelled_order', 'Safety shares the single cross-ledger refund identity binding');
select ok((select verified from public.pilot_settlement_evidence_v1(pg_temp.safety_actor(5),
  array['pay_SafetyPacked'], array['rfnd_SafetyPacked']) where kind = 'refund'),
  'Settlement verifies the processed safety refund without a customer-policy revision');
select is((select refund_status from public.pilot_safety_order_cancellation_owner_status_v1(
  pg_temp.safety_actor(1), pg_temp.safety_order('Packed'))), 'processed', 'The owner observes terminal status from the shared ledger');

select * from finish();
rollback;
