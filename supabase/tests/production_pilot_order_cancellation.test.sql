begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok(has_function_privilege('service_role', 'public.pilot_order_cancellation_v1(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.pilot_order_cancellation_v1(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.record_pilot_order_refund_v1(uuid,uuid,uuid,text,text,text,text,bigint,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.record_pilot_order_refund_v1(uuid,uuid,uuid,text,text,text,text,bigint,text,text)', 'EXECUTE'),
  'Only the trusted service can run monetary mutations');
select ok(has_function_privilege('authenticated', 'public.customer_pilot_orders_v1()', 'EXECUTE')
  and not has_table_privilege('authenticated', 'zooget_private.pilot_order_cancellation_policies', 'INSERT'),
  'Customers can read scoped orders but cannot publish financial policy');
select is((select count(*) from zooget_private.pilot_order_cancellation_policies), 0::bigint, 'Staging contains no approved policy');
select throws_ok($$select * from public.pilot_order_cancellation_v1(gen_random_uuid(), gen_random_uuid(), 'prepare')$$,
  'P0001', 'cancellation_disabled', 'Staging refuses paid cancellation');

create function pg_temp.cancel_actor(n integer)
returns uuid language sql immutable as $$
  select ('f3400000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.cancel_actor(n), '918' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from generate_series(1, 5) n;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('other-aftercare-hub', 'ramanathapuram', 'Other aftercare hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active) values
  ('ramanathapuram-city-center', pg_temp.cancel_actor(2), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.cancel_actor(3), 'dispatcher', true),
  ('other-aftercare-hub', pg_temp.cancel_actor(4), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.cancel_actor(5), 'admin', false);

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
values (pg_temp.cancel_actor(1), statement_timestamp() - interval '1 hour', statement_timestamp() + interval '1 hour');
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('f3420000-0000-4000-8000-000000000001', 'pilot-cancel-rice', 'Cancellation rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', 'f3420000-0000-4000-8000-000000000001', 2800, 10, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('f3430000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  'f3420000-0000-4000-8000-000000000001', 'Cancellation-Fixture-Lot', 'Fixture supplier', 10, pg_temp.cancel_actor(2));
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('f3440000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 500, 0, 25, 'Fixture cancellation pricing');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('f3440000-0000-4000-8000-000000000001', 'f3420000-0000-4000-8000-000000000001', 2800, 100, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = 'f3440000-0000-4000-8000-000000000001';

create temporary table paid_cancel_orders (
  ref text primary key, id uuid, quote_id uuid, provider_order_id text, provider_payment_id text
);
grant select on paid_cancel_orders to authenticated, service_role;
create function pg_temp.make_cancel_order(p_ref text, p_product_id uuid)
returns void language plpgsql as $$
declare
  v_reservation uuid;
  v_quote uuid;
  v_order uuid;
  v_payment text := 'pay_Cancel' || p_ref;
  v_provider_order text := 'order_Cancel' || p_ref;
  v_payable bigint;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.cancel_actor(1)::text, true);
  select r.reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', p_product_id, 'quantity', 1)),
    gen_random_uuid(), 'Private cancellation address', 'Private cancellation landmark') r;
  v_quote := (public.customer_checkout_quote_v1(v_reservation)->>'quote_id')::uuid;
  v_payable := (public.accept_checkout_quote_v1(v_reservation, v_quote)->>'payable_paise')::bigint;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.cancel_actor(1), v_reservation, v_quote, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(pg_temp.cancel_actor(1), v_reservation, v_quote, v_provider_order);
  if public.pilot_receive_razorpay_capture_v1(v_provider_order, v_payment, v_payable, 'INR') <> 'acknowledged' then
    raise exception 'Payment fixture failed';
  end if;
  select o.id into strict v_order from zooget_private.checkout_orders o where o.reservation_id = v_reservation;
  insert into paid_cancel_orders values (p_ref, v_order, v_quote, v_provider_order, v_payment);
end;
$$;

-- Reconciliation sees provider case mappings during this transaction.
set constraints zooget_private.register_pilot_payment_receipt_case immediate;
do $$ begin perform pg_temp.make_cancel_order('Unpinned', 'f3420000-0000-4000-8000-000000000001'); end $$;
insert into zooget_private.pilot_order_cancellation_policies (revision, approval_reference, approved_by, approved_at, active)
values ('f3450000-0000-4000-8000-000000000001', 'Fixture approval only', pg_temp.cancel_actor(2), statement_timestamp(), true);
select throws_ok($$update zooget_private.pilot_order_cancellation_policies set approval_reference = 'Changed archived terms'$$,
  'P0001', 'cancellation_policy_immutable', 'An approved revision keeps its original terms');
select throws_ok($$update zooget_private.pilot_checkout_quotes set cancellation_policy_revision = 'f3450000-0000-4000-8000-000000000001'$$,
  'P0001', 'cancellation_policy_immutable', 'An old quote cannot be retroactively assigned a cancellation policy');

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('f3420000-0000-4000-8000-000000000002', 'pilot-cancel-dal', 'Cancellation dal', 'பருப்பு', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', 'f3420000-0000-4000-8000-000000000002', 1000, 5, true);
-- Untraced stock is valid to cancel but cannot be returned to sellable inventory.
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('f3440000-0000-4000-8000-000000000002', 'ramanathapuram-city-center', 500, 0, 25, 'Second fixture price schedule');
insert into zooget_private.pilot_product_prices (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values
  ('f3440000-0000-4000-8000-000000000002', 'f3420000-0000-4000-8000-000000000001', 2800, 100, 0),
  ('f3440000-0000-4000-8000-000000000002', 'f3420000-0000-4000-8000-000000000002', 1000, 25, 0);
update zooget_private.pilot_pricing_policies set active = false where revision = 'f3440000-0000-4000-8000-000000000001';
update zooget_private.pilot_pricing_policies set active = true where revision = 'f3440000-0000-4000-8000-000000000002';

do $$
begin
  perform pg_temp.make_cancel_order('Restore', 'f3420000-0000-4000-8000-000000000001');
  perform pg_temp.make_cancel_order('Picking', 'f3420000-0000-4000-8000-000000000001');
  perform pg_temp.make_cancel_order('Withheld', 'f3420000-0000-4000-8000-000000000002');
  perform pg_temp.make_cancel_order('Contested', 'f3420000-0000-4000-8000-000000000001');
  perform pg_temp.make_cancel_order('Recalled', 'f3420000-0000-4000-8000-000000000001');
  perform pg_temp.make_cancel_order('Cutoff', 'f3420000-0000-4000-8000-000000000001');
end;
$$;
select is((select cancellation_policy_revision from zooget_private.pilot_checkout_quotes q
  join paid_cancel_orders o using (quote_id) where o.ref = 'Restore'),
  'f3450000-0000-4000-8000-000000000001'::uuid, 'Approved policy is pinned before accepting its quote');
select is((select zooget_private.pilot_quote_payload(q)->>'full_cancellation_before_picking'
  from zooget_private.pilot_checkout_quotes q join paid_cancel_orders o using (quote_id) where o.ref = 'Restore'),
  'true', 'Quote discloses eligibility before accepting payment');
select is((select zooget_private.pilot_quote_payload(q)->>'full_cancellation_before_picking'
  from zooget_private.pilot_checkout_quotes q join paid_cancel_orders o using (quote_id) where o.ref = 'Unpinned'),
  null, 'An unpinned quote retains its original response shape');
update zooget_private.checkout_orders set status = 'picking'
where id = (select id from paid_cancel_orders where ref = 'Picking');

-- An intake pause or invite revocation still allows a promised cancellation.
update zooget_private.pilot_order_cancellation_policies set active = false;
update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
update zooget_private.pilot_checkout_invites set revoked_at = statement_timestamp() where user_id = pg_temp.cancel_actor(1);
create temporary table pre_cancel_stock as
select product_id, available_units from zooget_private.hub_catalog where product_id in (
  'f3420000-0000-4000-8000-000000000001', 'f3420000-0000-4000-8000-000000000002');
grant select on pre_cancel_stock to service_role;

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.cancel_actor(1)::text, true);
select is((select full_refund_amount_paise from public.customer_pilot_orders_v1()
  where order_id = (select id from paid_cancel_orders where ref = 'Restore')), 3325::bigint,
  'Eligible history shows full payable with delivery and tax even during an intake pause');
select is((select can_cancel from public.customer_pilot_orders_v1()
  where order_id = (select id from paid_cancel_orders where ref = 'Picking')), false, 'History closes eligibility after picking starts');
select is((select can_cancel from public.customer_pilot_orders_v1()
  where order_id = (select id from paid_cancel_orders where ref = 'Unpinned')), false, 'History excludes unapproved quotes');
select set_config('request.jwt.claim.sub', pg_temp.cancel_actor(3)::text, true);
select is((select count(*) from public.customer_pilot_orders_v1()), 0::bigint, 'Customer history remains owner-only');
select throws_ok($$select * from public.hub_pilot_cancellation_refunds_v1('ramanathapuram-city-center')$$,
  '42501', 'forbidden', 'A dispatcher cannot read refund or inventory reconciliation');
reset role;

set local role service_role;
select throws_ok($$select * from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(2),
    (select id from paid_cancel_orders where ref = 'Restore'), 'prepare')$$,
  'P0001', 'order_not_found', 'Another owner cannot create a paid refund');
select throws_ok($$select * from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Restore'), 'authorize')$$,
  'P0001', 'not_cancelled', 'Authorization cannot create an attempt');
select throws_ok($$select * from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Picking'), 'prepare')$$,
  'P0001', 'not_cancellable', 'Picking wins over cancellation');
select throws_ok($$select * from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Unpinned'), 'prepare')$$,
  'P0001', 'cancellation_disabled', 'Unpinned policy blocks paid cancellation');
create temporary table restore_cancel as
  select * from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Restore'), 'prepare');
grant select on restore_cancel to authenticated;
select is((select amount_paise from restore_cancel), 3325::bigint, 'Cancellation freezes the exact captured payable');
select ok((select refund_receipt = 'ZG-C-' || replace(attempt_id::text, '-', '') and should_submit
  from restore_cancel), 'Cancellation uses a durable idempotency receipt');
select is((select attempt_id from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Restore'), 'prepare')),
  (select attempt_id from restore_cancel), 'Retry retains the same refund attempt');
select is((select should_submit from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Restore'), 'status')),
  false, 'Status cannot authorize a provider POST');
select is((select should_submit from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Restore'), 'authorize')),
  true, 'Existing uncontested attempt can authorize its exact provider refund');

select is(public.pilot_receive_razorpay_capture_v1('order_CancelRestore', 'pay_CancelExtra', 3325, 'INR'),
  'refund_required', 'A duplicate capture remains a separate refund case after cancellation');
create temporary table extra_case as
  select case_id from public.pilot_settlement_evidence_v1(pg_temp.cancel_actor(2), array['pay_CancelExtra'], array[]::text[]);
select is((select status from public.pilot_capture_refund_v1(pg_temp.cancel_actor(2), (select case_id from extra_case),
  'prepare', 'Duplicate fixture capture', 'f3460000-0000-4000-8000-000000000001')), 'pending',
  'Duplicate refund uses its own ledger');
select is((select status from public.record_pilot_capture_refund_v1(pg_temp.cancel_actor(2), (select case_id from extra_case),
  'f3460000-0000-4000-8000-000000000001', 'pay_CancelExtra', 'order_CancelRestore', 'rfnd_CancelExtra',
  3325, 'INR', 'ZG-P-f3460000000040008000000000000001', 'processed')), 'processed', 'Duplicate refund binds its own provider ID');

select throws_ok($$select r.* from restore_cancel a cross join lateral public.record_pilot_order_refund_v1(
  pg_temp.cancel_actor(1), a.order_id, a.attempt_id, a.provider_payment_id, a.provider_order_id, 'rfnd_CancelExtra',
  a.refund_receipt, a.amount_paise, 'INR', 'processed') r$$,
  'P0001', 'refund_conflict', 'Provider refund ID cannot be shared across ledgers');
select throws_ok($$select r.* from restore_cancel a cross join lateral public.record_pilot_order_refund_v1(
  pg_temp.cancel_actor(1), a.order_id, a.attempt_id, a.provider_payment_id, a.provider_order_id, 'rfnd_CancelRestore',
  a.refund_receipt, 2800, 'INR', 'processed') r$$,
  'P0001', 'refund_conflict', 'Recorded refund amount must match the full accepted charge');
select is((select r.refund_status from restore_cancel a cross join lateral public.record_pilot_order_refund_v1(
  pg_temp.cancel_actor(1), a.order_id, a.attempt_id, a.provider_payment_id, a.provider_order_id, 'rfnd_CancelRestore',
  a.refund_receipt, a.amount_paise, 'INR', 'processed') r), 'processed', 'Verified exact provider refund becomes processed');
select is((select r.refund_status from restore_cancel a cross join lateral public.record_pilot_order_refund_v1(
  pg_temp.cancel_actor(1), a.order_id, a.attempt_id, a.provider_payment_id, a.provider_order_id, 'rfnd_CancelRestore',
  a.refund_receipt, a.amount_paise, 'INR', 'pending') r), 'processed', 'Stale pending verification keeps the processed terminal state');
select throws_ok($$select r.* from restore_cancel a cross join lateral public.record_pilot_order_refund_v1(
  pg_temp.cancel_actor(1), a.order_id, a.attempt_id, a.provider_payment_id, a.provider_order_id, 'rfnd_CancelRestore',
  a.refund_receipt, a.amount_paise, 'INR', 'failed') r$$,
  'P0001', 'refund_conflict', 'A different terminal result cannot rewrite processed evidence');
select results_eq(
  $$select provider_id, provider_payment_id, amount_paise, verified
    from public.pilot_settlement_evidence_v1(pg_temp.cancel_actor(2), array[]::text[],
      array['rfnd_CancelExtra','rfnd_CancelRestore']) order by provider_id$$,
  $$values ('rfnd_CancelExtra'::text, 'pay_CancelExtra'::text, 3325::bigint, true),
    ('rfnd_CancelRestore'::text, 'pay_CancelRestore'::text, 3325::bigint, true)$$,
  'Settlement links each refund to its own original payment');

select is((select refund_status from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
  (select id from paid_cancel_orders where ref = 'Withheld'), 'prepare')), 'pending', 'An untraced item does not block the refund');
select is((select refund_status from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
  (select id from paid_cancel_orders where ref = 'Contested'), 'prepare')), 'pending', 'An uncontested capture can enter cancellation');
select is(public.pilot_receive_razorpay_capture_v1('order_CancelContested', 'pay_CancelContested', 3326, 'INR'),
  'needs_review', 'Contradictory evidence can arrive after preparing an attempt');
select results_eq(
  $$select refund_status, should_submit from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Contested'), 'authorize')$$,
  $$values ('needs_review'::text, false)$$, 'A fresh conflict blocks submission and records manual review');
reset role;

select is((select c.available_units - p.available_units from zooget_private.hub_catalog c join pre_cancel_stock p using (product_id)
  where c.product_id = 'f3420000-0000-4000-8000-000000000001'), 2,
  'Exact unpicked lots restore two cancelled orders once each despite retries');
select is((select c.available_units - p.available_units from zooget_private.hub_catalog c join pre_cancel_stock p using (product_id)
  where c.product_id = 'f3420000-0000-4000-8000-000000000002'), 0, 'Missing trace does not increase saleable stock');
select is((select count(*) from zooget_private.pilot_order_refund_events e join restore_cancel a using (attempt_id)), 2::bigint,
  'Audit keeps only the preparation and verified change');

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.cancel_actor(1)::text, true);
select is((public.customer_pilot_order_receipt_v1((select order_id from restore_cancel))->>'processed_refund_paise')::bigint,
  3325::bigint, 'Receipt reports only the full original-charge refund');
select is((select refund_status from public.customer_pilot_orders_v1() where order_id = (select order_id from restore_cancel)),
  'processed', 'The owner sees processed status in history');
reset role;

-- Age the traced fixture after capture and before invoking the same approved owner path.
update zooget_private.inventory_lots set expiry_kind = 'expiry',
  printed_expiry = to_char((clock_timestamp() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD'),
  sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date - 1,
  date_evidence_reference = 'QA-CANCELLATION-CUTOFF', date_verified_at = clock_timestamp(),
  date_verified_by = pg_temp.cancel_actor(2)
where lot_id = 'f3430000-0000-4000-8000-000000000001';
set local role service_role;
select results_eq(
  $$select refund_status, amount_paise, should_submit from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
    (select id from paid_cancel_orders where ref = 'Cutoff'), 'prepare')$$,
  $$values ('pending'::text, 3325::bigint, true)$$,
  'Expiration preserves the original approved and verified owner refund basis');
reset role;
select is((select c.available_units - p.available_units from zooget_private.hub_catalog c join pre_cancel_stock p using (product_id)
  where c.product_id = 'f3420000-0000-4000-8000-000000000001'), 2,
  'Cancellation after the cutoff adds no sellable stock');
set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.cancel_actor(2)::text, true);
select is((select withheld_items->0->>'reason' from public.hub_pilot_cancellation_refunds_v1('ramanathapuram-city-center')
  where order_id = (select id from paid_cancel_orders where ref = 'Withheld')), 'missing_lot',
  'The matching active hub admin sees why stock is withheld');
select is((select withheld_items->0->>'reason' from public.hub_pilot_cancellation_refunds_v1('ramanathapuram-city-center')
  where order_id = (select id from paid_cancel_orders where ref = 'Cutoff')), 'lot_date_hold',
  'Staff reconciliation records the expired original lot as withheld');
select * from public.start_pilot_product_recall_v1('f3430000-0000-4000-8000-000000000001', 'Fixture recall');
reset role;
set local role service_role;
select is((select refund_status from public.pilot_order_cancellation_v1(pg_temp.cancel_actor(1),
  (select id from paid_cancel_orders where ref = 'Recalled'), 'prepare')), 'pending',
  'A recalled lot does not strand the customer cancellation');
reset role;
select is((select outcome from zooget_private.pilot_order_cancellation_stock
  where order_id = (select id from paid_cancel_orders where ref = 'Recalled')), 'lot_recalled',
  'The original recalled lot is not restored as sellable stock');
select * from finish();
rollback;
