begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
set local timezone = 'America/Los_Angeles';
select no_plan();

select ok(has_function_privilege('authenticated', 'public.customer_delivery_target_v1(uuid)', 'execute')
    and not has_function_privilege('anon', 'public.customer_delivery_target_v1(uuid)', 'execute')
    and not has_function_privilege('service_role', 'public.customer_delivery_target_v1(uuid)', 'execute')
    and not has_table_privilege('authenticated', 'zooget_private.staging_delivery_deadlines', 'select')
    and not has_table_privilege('authenticated', 'zooget_private.pilot_operations_capture_evidence', 'select'),
  'The guarded read is authenticated only and grants no ledger access');

create function pg_temp.target_id(n integer) returns uuid language sql immutable as $$
  select ('45600000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;
insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.target_id(n), '918' || lpad(n::text, 9, '0'), statement_timestamp()
from generate_series(1, 3) n;
insert into auth.sessions (id, user_id, created_at, updated_at)
select pg_temp.target_id(n + 10), pg_temp.target_id(n), now(), now() from generate_series(1, 3) n;
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name)
values ('ramanathapuram-city-center', pg_temp.target_id(2), 'admin', true, null),
       ('ramanathapuram-city-center', pg_temp.target_id(3), 'rider', true, 'Target test rider');
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values (pg_temp.target_id(20),'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.target_id(21), 'target-fixture-rice', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', pg_temp.target_id(21), 2800, 100, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values (pg_temp.target_id(22), 'ramanathapuram-city-center', pg_temp.target_id(21), 'TARGET01',
  'Fixture supplier', 100, pg_temp.target_id(2));

create temporary table targets (label text primary key, order_id uuid not null, reservation_id uuid not null);
grant select on targets to authenticated;
create function pg_temp.target_session(buyer integer, session_number integer)
returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', pg_temp.target_id(buyer)::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object(
    'sub', pg_temp.target_id(buyer), 'session_id', pg_temp.target_id(10 + session_number), 'aal', 'aal1'
  )::text, true);
end;
$$;
create function pg_temp.target_hold() returns uuid language sql as $$
  select reservation_id from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.target_id(21), 'quantity', 1)), gen_random_uuid(),
    'Private fixture address', 'Private fixture landmark');
$$;
create function pg_temp.target(p_label text)
returns jsonb language sql stable as $$
  select public.customer_delivery_target_v1(t.order_id) from targets t where t.label = p_label;
$$;
select pg_temp.target_session(1,1);

savepoint staging;
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_testers (user_id) values (pg_temp.target_id(1));
insert into targets select 'Sandbox', order_id, reservation_id
from public.place_staging_test_order_v1(pg_temp.target_id(1), pg_temp.target_hold());
do $$
declare
  v_reservation uuid := pg_temp.target_hold();
begin
  perform 1 from public.staging_razorpay_checkout_attempt_v1(pg_temp.target_id(1), v_reservation, true);
  perform 1 from public.bind_checkout_payment_v1(pg_temp.target_id(1), v_reservation, 'order_TargetTest', 2800, 'INR');
  perform public.enqueue_staging_razorpay_capture_v1('order_TargetTest','pay_TargetTest',2800,'INR');
  insert into targets select 'Test', order_id, reservation_id
  from public.record_staging_razorpay_capture_v1('order_TargetTest','pay_TargetTest',2800,'INR');
end;
$$;

set local role authenticated;
select is(pg_temp.target('Test'), null, 'A pending signed webhook does not produce a target');
select ok(pg_temp.target('Sandbox') @> jsonb_build_object(
  'order_id', (select order_id from targets where label = 'Sandbox'), 'mode', 'sandbox', 'status', 'confirmed'),
  'The owner sees their active no-charge order in sandbox mode');
select is((select array_agg(k order by k) from jsonb_object_keys(pg_temp.target('Sandbox')) k),
  array['mode', 'observed_at', 'order_id', 'status', 'target_at'], 'No item, rider, location, PIN or payment identifiers leave the RPC');
select is((pg_temp.target('Sandbox')->>'observed_at')::timestamptz, statement_timestamp(),
  'The response supplies server time independent of the device clock and caller timezone');
select is(public.customer_delivery_target_v1(gen_random_uuid()), null, 'An unknown order has no target');
select is(public.customer_delivery_target_v1(null), null, 'An empty lookup has no target');
select pg_temp.target_session(2,2);
select is(pg_temp.target('Sandbox'), null, 'An admin cannot use this RPC to inspect another account');
select pg_temp.target_session(3,3);
select is(pg_temp.target('Sandbox'), null, 'A rider cannot see another account’s delivery target');
select pg_temp.target_session(1,2);
select is(pg_temp.target('Sandbox'), null, 'A different owner’s session cannot authenticate this customer');
set local request.jwt.claims = '{}';
select is(pg_temp.target('Sandbox'), null, 'A subject without a session is insufficient');
set local request.jwt.claims = '{"session_id":"invalid"}';
select is(pg_temp.target('Sandbox'), null, 'Malformed session evidence fails closed');
select pg_temp.target_session(1,1);
reset role;

update auth.sessions set not_after = now() where id = pg_temp.target_id(11);
select is(pg_temp.target('Sandbox'), null, 'An expired session cannot read the target');
update auth.sessions set not_after = null where id = pg_temp.target_id(11);
update auth.users set banned_until = now() + interval '1 day' where id = pg_temp.target_id(1);
select is(pg_temp.target('Sandbox'), null, 'A banned owner cannot request timing');
update auth.users set banned_until = null, deleted_at = now() where id = pg_temp.target_id(1);
select is(pg_temp.target('Sandbox'), null, 'A deleted owner cannot request timing');
update auth.users set deleted_at = null where id = pg_temp.target_id(1);
savepoint missing_session;
delete from auth.sessions where id = pg_temp.target_id(11);
select is(pg_temp.target('Sandbox'), null, 'A JWT that outlives its deleted session cannot read the target');
rollback to missing_session;
savepoint stale_payment;
update zooget_private.checkout_captures set disposition = 'refund_required'
  where reservation_id = (select reservation_id from targets where label = 'Sandbox');
select is(pg_temp.target('Sandbox'), null, 'A saved deadline cannot stand in for a confirmed capture');
rollback to stale_payment;
savepoint conflicting_refund;
insert into zooget_private.checkout_capture_refunds (case_id)
select c.case_id from zooget_private.checkout_captures c join targets t using (reservation_id) where t.label = 'Sandbox';
select is(pg_temp.target('Sandbox'), null, 'A refund record on the same confirmed capture blocks the target');
rollback to conflicting_refund;

update zooget_private.staging_razorpay_webhook_inbox
  set state = 'acknowledged', next_attempt_at = null, finalized_at = clock_timestamp() where provider_payment_id = 'pay_TargetTest';
select is(pg_temp.target('Test')->>'mode', 'razorpay_test', 'Test Mode is distinct from sandbox and paid mode');
select is((pg_temp.target('Test')->>'target_at')::timestamptz, (select received_at + interval '20 minutes'
  from zooget_private.staging_razorpay_webhook_inbox where provider_payment_id = 'pay_TargetTest'),
  'An earlier matching durable receipt starts the clock, even when capture completes later');
update zooget_private.staging_razorpay_webhook_inbox set state = 'needs_review' where provider_payment_id = 'pay_TargetTest';
select is(pg_temp.target('Test'), null, 'A disputed webhook suppresses the earlier target');
update zooget_private.staging_razorpay_webhook_inbox set state = 'acknowledged', amount_paise = 2900
  where provider_payment_id = 'pay_TargetTest';
select is(pg_temp.target('Test'), null, 'An inconsistent binding cannot fall back to capture time');

-- Age the entire accepted sandbox order without changing the original interval.
update zooget_private.checkout_reservations set created_at = created_at - interval '30 minutes',
  expires_at = expires_at - interval '30 minutes', released_at = released_at - interval '30 minutes'
  where id = (select reservation_id from targets where label = 'Sandbox');
update zooget_private.checkout_payments set created_at = created_at - interval '30 minutes'
  where reservation_id = (select reservation_id from targets where label = 'Sandbox');
update zooget_private.checkout_captures set received_at = received_at - interval '30 minutes'
  where reservation_id = (select reservation_id from targets where label = 'Sandbox');
select is(pg_temp.target('Sandbox'), null, 'An order with inconsistent recovery evidence is suppressed');
update zooget_private.checkout_orders set created_at = created_at - interval '30 minutes'
  where id = (select order_id from targets where label = 'Sandbox');
select is(pg_temp.target('Sandbox'), null, 'A stale deadline snapshot does not get reused');
update zooget_private.staging_delivery_deadlines set started_at = started_at - interval '30 minutes',
  deadline_at = deadline_at - interval '30 minutes' where order_id = (select order_id from targets where label = 'Sandbox');
select ok((pg_temp.target('Sandbox')->>'target_at')::timestamptz < (pg_temp.target('Sandbox')->>'observed_at')::timestamptz,
  'An overdue order keeps its original target rather than restarting a countdown');
update zooget_private.checkout_orders set status = 'picking', fulfillment_updated_at = clock_timestamp()
  where id = (select order_id from targets where label = 'Sandbox');
select is(pg_temp.target('Sandbox')->>'status', 'picking', 'Picking still reports the original clock');
insert into zooget_private.stock_discrepancies (order_id, product_id, name_en, name_ta, missing_units, reported_by, request_id)
select order_id, pg_temp.target_id(21), 'Fixture rice', 'அரிசி', 1, pg_temp.target_id(2), gen_random_uuid()
  from targets where label = 'Sandbox';
select is(pg_temp.target('Sandbox'), null, 'Unresolved stock shortages suppress the target');
update zooget_private.stock_discrepancies
  set resolved_at = clock_timestamp(), resolved_by = pg_temp.target_id(2), stock_before_units = 10, stock_after_units = 9
  where order_id = (select order_id from targets where label = 'Sandbox');
update zooget_private.order_inventory_lots set picked_at = clock_timestamp(), picked_by = pg_temp.target_id(2)
  where order_id = (select order_id from targets where label = 'Sandbox');
update zooget_private.checkout_orders set status = 'packed', fulfillment_updated_at = clock_timestamp()
  where id = (select order_id from targets where label = 'Sandbox');
select is(pg_temp.target('Sandbox')->>'status', 'packed', 'A resolved shortage restores the same order timing');
update zooget_private.checkout_orders set status = 'out_for_delivery', rider_id = pg_temp.target_id(3),
  fulfillment_updated_at = clock_timestamp() where id = (select order_id from targets where label = 'Sandbox');
select is(pg_temp.target('Sandbox')->>'status', 'out_for_delivery', 'Dispatch retains the original timing');
savepoint stale_handoff;
insert into zooget_private.order_fulfillment_requests
  (order_id, actor_id, request_id, action, result_status, result_updated_at, result_rider_id)
select order_id, pg_temp.target_id(3), gen_random_uuid(), 'deliver', 'delivered', clock_timestamp(), pg_temp.target_id(3)
from targets where label = 'Sandbox';
select is(pg_temp.target('Sandbox'), null, 'A handoff already recorded as successful overrides a stale dispatch status');
rollback to stale_handoff;
savepoint lot_hold;
update zooget_private.inventory_lots set printed_best_before = '2021-01', sell_through_on = date '2021-01-01',
  date_verified_at = now(), date_verified_by = pg_temp.target_id(2), date_evidence_reference = 'Target fixture'
  where lot_id = pg_temp.target_id(22);
select is(pg_temp.target('Sandbox'), null, 'The date of the exact traced lot suppresses timing before handoff');
rollback to lot_hold;
update zooget_private.checkout_orders set status = 'delivered', fulfillment_updated_at = clock_timestamp()
  where id = (select order_id from targets where label = 'Sandbox');
select is(pg_temp.target('Sandbox'), null, 'Delivered orders no longer have active targets');
rollback to staging;

-- Use a new, empty pilot environment inside the same rollback-only test.
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set constraints zooget_private.register_pilot_payment_receipt_case immediate;
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
  where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', now() - interval '1 hour', now() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug where z.id = pg_temp.target_id(20);
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
values (pg_temp.target_id(1), now() - interval '1 hour', now() + interval '1 hour');
insert into zooget_private.pilot_pricing_policies (revision, hub_slug, delivery_fee_paise,
  delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values (pg_temp.target_id(23), 'ramanathapuram-city-center', 500, 0, 25, 'Target fixture');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise,
  included_tax_paise, additional_tax_paise)
values (pg_temp.target_id(23), pg_temp.target_id(21), 2800, 0, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.target_id(23);

do $$
declare
  v_reservation uuid;
  v_quote uuid;
  v_label text;
begin
  foreach v_label in array array['Direct','Webhook'] loop
    v_reservation := pg_temp.target_hold();
    v_quote := (public.customer_checkout_quote_v1(v_reservation)->>'quote_id')::uuid;
    perform public.accept_checkout_quote_v1(v_reservation, v_quote);
    perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.target_id(1), v_reservation, v_quote, true);
    perform 1 from public.pilot_bind_checkout_payment_v1(pg_temp.target_id(1), v_reservation, v_quote, 'order_Target' || v_label);
    if v_label = 'Direct' then
      perform 1 from public.pilot_record_checkout_capture_v1('order_TargetDirect','pay_TargetDirect',3325,'INR');
    else
      perform public.pilot_receive_razorpay_capture_v1('order_TargetWebhook','pay_TargetWebhook',3325,'INR');
    end if;
    insert into targets select v_label, id, reservation_id from zooget_private.checkout_orders
      where reservation_id = v_reservation;
  end loop;
end;
$$;
set local role authenticated;
select is(pg_temp.target('Direct')->>'mode', 'razorpay_live', 'An exact authorized paid checkout can use direct capture evidence');
select is(pg_temp.target('Webhook')->>'mode', 'razorpay_live', 'A signed paid receipt can establish timing');
select pg_temp.target_session(2,2);
select is(pg_temp.target('Webhook'), null, 'The paid target is restricted to the purchaser');
select pg_temp.target_session(1,1);
reset role;
select is((pg_temp.target('Webhook')->>'target_at')::timestamptz, (select verified_at + interval '20 minutes'
  from zooget_private.pilot_operations_capture_evidence where provider_payment_id = 'pay_TargetWebhook'),
  'The target uses the exact same verified receipt as the scorecard');
update zooget_private.pilot_checkout_policy set intake_enabled = false;
update zooget_private.pilot_checkout_invites set revoked_at = statement_timestamp() where user_id = pg_temp.target_id(1);
select is(pg_temp.target('Webhook')->>'status', 'confirmed', 'Closing intake does not hide an accepted order');
savepoint future_receipt;
update zooget_private.pilot_razorpay_capture_receipts set finalized_at = clock_timestamp() + interval '1 hour'
  where provider_payment_id = 'pay_TargetWebhook';
select is(pg_temp.target('Webhook'), null, 'Future-dated receipt finalization cannot substantiate a current target');
rollback to future_receipt;
select is(public.pilot_receive_razorpay_capture_v1('order_TargetWebhook','pay_TargetWebhook',3326,'INR'),
  'needs_review', 'The conflicting signed tuple is recorded');
select ok(pg_temp.target('Webhook') is null and public.customer_pilot_order_receipt_v1(
  (select order_id from targets where label = 'Webhook')) is not null,
  'A later contradiction removes the target without denying order history');
savepoint cancelled;
update zooget_private.checkout_orders set status = 'cancelled', fulfillment_updated_at = clock_timestamp()
  where id = (select order_id from targets where label = 'Direct');
select is(pg_temp.target('Direct'), null, 'Cancelled orders never show a target');
rollback to cancelled;
insert into zooget_private.product_recalls (lot_id, reason, opened_by, quarantined_units)
values (pg_temp.target_id(22), 'Synthetic recall', pg_temp.target_id(2), 2);
select is(pg_temp.target('Direct'), null, 'A recall on the original paid order lot suppresses the target');

select * from finish();
rollback;
