begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok(has_function_privilege('service_role', 'public.pilot_item_refund_v1(uuid,uuid,uuid,text,uuid,integer,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.pilot_item_refund_v1(uuid,uuid,uuid,text,uuid,integer,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.record_pilot_item_refund_v1(uuid,uuid,uuid,uuid,text,text,text,text,bigint,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.record_pilot_item_refund_v1(uuid,uuid,uuid,uuid,text,text,text,text,bigint,text,text)', 'EXECUTE'),
  'Money mutations are service-only');
select ok(has_function_privilege('authenticated', 'public.hub_pilot_item_refund_orders_v1(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hub_pilot_item_refund_orders_v1(text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'zooget_private.pilot_item_refund_receipt_rows(uuid)', 'EXECUTE')
  and not has_table_privilege('service_role', 'zooget_private.pilot_item_refund_policies', 'INSERT')
  and not has_table_privilege('service_role', 'zooget_private.pilot_item_refunds', 'UPDATE')
  and not has_table_privilege('authenticated', 'zooget_private.pilot_item_refunds', 'SELECT'),
  'Staff use the scoped listing and the financial policy, ledger and receipt helper stay private');
select is((select count(*) from zooget_private.pilot_item_refund_policies), 0::bigint, 'No approved policy is seeded');
select throws_ok($$select * from public.pilot_item_refund_v1(gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),
  'status',null,null,null)$$, 'P0001', 'item_refund_disabled', 'Staging cannot enter the paid flow');

create function pg_temp.item_actor(n integer) returns uuid language sql immutable as $$
  select ('d3700000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;
create function pg_temp.item_product() returns uuid language sql immutable as $$
  select 'd3701000-0000-4000-8000-000000000001'::uuid;
$$;
create function pg_temp.item_request(n integer) returns uuid language sql immutable as $$
  select ('d3702000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.item_actor(n), '917' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from generate_series(1, 5) n;
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.item_actor(2), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.item_actor(3), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.item_actor(4), 'rider', true, 'Item fixture rider'),
  ('ramanathapuram-city-center', pg_temp.item_actor(5), 'admin', false, null);

do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('d3703000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 min', statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = 'd3703000-0000-4000-8000-000000000001';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
values (pg_temp.item_actor(1), statement_timestamp() - interval '1 hour', statement_timestamp() + interval '1 hour');
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.item_product(), 'paid-refund-fixture-rice', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', pg_temp.item_product(), 2800, 30, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('d3704000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  pg_temp.item_product(), 'Item-Refund-Lot', 'Fixture supplier', 30, pg_temp.item_actor(2));
insert into zooget_private.pilot_pricing_policies (revision, hub_slug, delivery_fee_paise,
  delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('d3705000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 500, 20, 25, 'Fixture pricing approval');
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('d3705000-0000-4000-8000-000000000001', pg_temp.item_product(), 2800, 100, 17);
update zooget_private.pilot_pricing_policies set active = true where revision = 'd3705000-0000-4000-8000-000000000001';

create temporary table paid_item_refund_orders (label text primary key, order_id uuid, quote_id uuid, amount_paise bigint);
grant select on paid_item_refund_orders to authenticated, service_role;
create function pg_temp.make_item_order(p_label text, p_delivered boolean)
returns text language plpgsql as $$
declare
  v_buyer uuid := pg_temp.item_actor(1);
  v_reservation uuid;
  v_quote uuid;
  v_order uuid;
  v_amount bigint;
  v_outcome text;
begin
  perform set_config('request.jwt.claim.sub', v_buyer::text, true);
  select r.reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.item_product(), 'quantity', 3)),
    gen_random_uuid(), 'Private fixture address', 'Private fixture landmark') r;
  v_quote := (public.customer_checkout_quote_v1(v_reservation)->>'quote_id')::uuid;
  v_amount := (public.accept_checkout_quote_v1(v_reservation, v_quote)->>'payable_paise')::bigint;
  perform 1 from public.pilot_checkout_payment_attempt_v1(v_buyer, v_reservation, v_quote, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(v_buyer, v_reservation, v_quote, 'order_ItemRefund' || p_label);
  v_outcome := public.pilot_receive_razorpay_capture_v1('order_ItemRefund' || p_label,
    'pay_ItemRefund' || p_label, v_amount, 'INR');
  select o.id into strict v_order from zooget_private.checkout_orders o where o.reservation_id = v_reservation;
  insert into paid_item_refund_orders values (p_label, v_order, v_quote, v_amount);

  -- Reuse the real paid capture and exact lot trace. Delivery itself is fixture state.
  if p_delivered then
    update zooget_private.order_inventory_lots set picked_at = clock_timestamp(), picked_by = pg_temp.item_actor(3)
      where order_id = v_order;
    update zooget_private.checkout_orders set status = 'delivered', rider_id = pg_temp.item_actor(4)
      where id = v_order;
  end if;
  return v_outcome;
end;
$$;

create function pg_temp.item_claim(p_label text, p_number integer, p_action text, p_quantity integer default null,
  p_reason text default null, p_actor integer default 2, p_product uuid default pg_temp.item_product())
returns jsonb language sql as $$
  select to_jsonb(r) from paid_item_refund_orders o
  cross join lateral public.pilot_item_refund_v1(pg_temp.item_actor(p_actor), o.order_id, pg_temp.item_request(p_number),
    p_action, case when p_action = 'prepare' then p_product end, p_quantity, p_reason) r
  where o.label = p_label;
$$;

create function pg_temp.item_result(p_label text, p_number integer, p_status text, p_refund_id text,
  p_amount bigint default null, p_receipt text default null, p_payment_id text default null,
  p_order_id text default null, p_currency text default 'INR')
returns jsonb language sql as $$
  select to_jsonb(e)
  from (select pg_temp.item_claim(p_label, p_number, 'status') as a) f
  cross join lateral public.record_pilot_item_refund_v1(pg_temp.item_actor(2), (a->>'order_id')::uuid,
    pg_temp.item_request(p_number), (a->>'attempt_id')::uuid, coalesce(p_payment_id, a->>'provider_payment_id'),
    coalesce(p_order_id, a->>'provider_order_id'), p_refund_id, coalesce(p_receipt, a->>'refund_receipt'),
    coalesce(p_amount, (a->>'amount_paise')::bigint), p_currency, p_status) e;
$$;

set constraints zooget_private.register_pilot_payment_receipt_case immediate;
select is(pg_temp.make_item_order('Unpinned', true), 'acknowledged', 'Capture predates remedy approval');
insert into zooget_private.pilot_item_refund_policies
  (revision, approval_reference, approved_by, approved_at, allow_missing, allow_recalled, active)
values ('d3706000-0000-4000-8000-000000000001', 'Fixture item approval', pg_temp.item_actor(2), statement_timestamp(),
  true, true, true);
select is(pg_temp.make_item_order('Paid', true), 'acknowledged', 'Approved quote has an exact capture and delivered order');
select is(pg_temp.make_item_order('Unfinished', false), 'acknowledged', 'An undelivered paid order uses the same quote checks');
select is(pg_temp.make_item_order('Conflict', true), 'acknowledged', 'A separate order exercises conflicting payment evidence');
select is((select item_refund_policy_revision from zooget_private.pilot_checkout_quotes q
  join paid_item_refund_orders o using (quote_id) where label = 'Paid'),
  'd3706000-0000-4000-8000-000000000001'::uuid, 'Issued quote pins the approved revision');
select throws_ok($$update zooget_private.pilot_item_refund_policies set allow_damaged = true$$,
  'P0001', 'item_refund_policy_immutable', 'An approved reason cannot change retrospectively');
select throws_ok($$update zooget_private.pilot_checkout_quotes set item_refund_policy_revision =
    'd3706000-0000-4000-8000-000000000001' where item_refund_policy_revision is null$$,
  'P0001', 'item_refund_policy_immutable', 'An unpinned quote cannot be changed to permit a refund');
update zooget_private.pilot_item_refund_policies set active = false;
update zooget_private.pilot_checkout_policy set intake_enabled = false;
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
update zooget_private.pilot_checkout_invites set revoked_at = statement_timestamp();

set local role authenticated;
select set_config('request.jwt.claim.sub', pg_temp.item_actor(3)::text, true);
select throws_ok($$select public.hub_pilot_item_refund_orders_v1('ramanathapuram-city-center')$$,
  '42501', 'forbidden', 'Pickers cannot see the finance ledger');
select set_config('request.jwt.claim.sub', pg_temp.item_actor(2)::text, true);
select ok((select row->>'paid_total_paise' = '8976' and row->'items'->0->>'refund_unit_price_paise' = '2817'
  and row->'items'->0->'refund_reasons' = '["missing"]'::jsonb and row->'item_refunds' = '[]'::jsonb
  from jsonb_array_elements(public.hub_pilot_item_refund_orders_v1('ramanathapuram-city-center')) row
  where row->>'order_id' = (select order_id::text from paid_item_refund_orders where label = 'Paid')),
  'Admin queue shows the charged amount and exact item-unit authority without adding unsupported reasons');
select is(jsonb_array_length(public.hub_pilot_item_refund_orders_v1('ramanathapuram-city-center')), 2,
  'Only eligible delivered orders are listed');
select ok(public.hub_pilot_item_refund_orders_v1('ramanathapuram-city-center')::text
  !~ 'provider_payment_id|provider_order_id|prior_refunds|refund_receipt|Private fixture',
  'The admin projection omits provider and delivery details');
reset role;

set local role service_role;
select throws_ok($$select pg_temp.item_claim('Paid', 1, 'prepare', 1, 'missing', 3)$$,
  '42501', 'forbidden', 'Picker cannot authorize a payment');
select throws_ok($$select pg_temp.item_claim('Paid', 1, 'prepare', 1, 'missing', 5)$$,
  '42501', 'forbidden', 'Revoked admin cannot authorize a payment');
select throws_ok($$select pg_temp.item_claim('Unpinned', 1, 'prepare', 1, 'missing')$$,
  'P0001', 'not_refundable', 'Historical unapproved quote has no refund authority');
select throws_ok($$select pg_temp.item_claim('Unfinished', 1, 'prepare', 1, 'missing')$$,
  'P0001', 'not_refundable', 'Refunds are available after delivery');
select throws_ok($$select pg_temp.item_claim('Paid', 1, 'status')$$,
  'P0001', 'refund_not_found', 'A status read never allocates a request');
select throws_ok($$select pg_temp.item_claim('Paid', 1, 'authorize')$$,
  'P0001', 'refund_not_found', 'A provider authorization cannot allocate a request');
select throws_ok($$select pg_temp.item_claim('Paid', 1, 'prepare', 1, 'recalled')$$,
  'P0001', 'not_refundable', 'Recall remedy requires the exact recalled lot');
select throws_ok($$select pg_temp.item_claim('Paid', 1, 'prepare', 1, 'damaged')$$,
  'P0001', 'not_refundable', 'The pinned policy controls eligible reasons');
select throws_ok($$select pg_temp.item_claim('Paid', 1, 'prepare', 4, 'missing')$$,
  'P0001', 'refund_quantity_exceeded', 'Refund quantity cannot exceed the confirmed line');
select ok((select a->>'amount_paise' = '2817' and a->>'captured_amount_paise' = '8976' and a->>'should_submit' = 'true'
  and a->'prior_refunds' = '[]'::jsonb and a->>'refund_receipt' = 'ZG-I-' || replace(a->>'attempt_id', '-', '')
  from (select pg_temp.item_claim('Paid', 1, 'prepare', 1, 'missing') a) first),
  'The application allocates the exact original item price and prorated item tax, with a stable provider identity');
select is(pg_temp.item_claim('Paid', 1, 'prepare', 1, 'missing')->>'attempt_id',
  pg_temp.item_claim('Paid', 1, 'status')->>'attempt_id', 'Status and exact retry keep the same attempt');
select is(pg_temp.item_claim('Paid', 1, 'status')->>'should_submit', 'false', 'Status is read-only');
select is(pg_temp.item_claim('Paid', 1, 'authorize')->>'should_submit', 'true', 'Fresh eligibility authorizes a pending submission');
select throws_ok($$select pg_temp.item_claim('Paid', 1, 'prepare', 2, 'missing')$$,
  'P0001', 'request_conflict', 'An existing request cannot change quantity');
select throws_ok($$select pg_temp.item_claim('Paid', 2, 'prepare', 1, 'missing')$$,
  'P0001', 'refund_in_progress', 'Another request cannot reserve while an attempt is pending');
select throws_ok($$select pg_temp.item_result('Paid', 1, 'processed', 'rfnd_ItemFirst', 2800)$$,
  'P0001', 'refund_conflict', 'Provider amount must equal the allocated exact charge');
select throws_ok($$select pg_temp.item_result('Paid', 1, 'processed', 'rfnd_ItemFirst', p_receipt => 'Other-Receipt')$$,
  'P0001', 'refund_conflict', 'Provider receipt identity must match');
select throws_ok($$select pg_temp.item_result('Paid', 1, 'processed', 'rfnd_ItemFirst', p_order_id => 'order_Other')$$,
  'P0001', 'refund_conflict', 'Provider order identity must match');
select throws_ok($$select pg_temp.item_result('Paid', 1, 'processed', 'rfnd_ItemFirst', p_currency => 'USD')$$,
  'P0001', 'refund_conflict', 'Other currencies cannot satisfy the evidence');
select is(pg_temp.item_result('Paid', 1, 'processed', 'rfnd_ItemFirst')->>'refund_status', 'processed',
  'Exact provider evidence records the first processed refund');
select is(pg_temp.item_result('Paid', 1, 'pending', 'rfnd_ItemFirst')->>'refund_status', 'processed',
  'A slow pending response cannot undo processed state');
select throws_ok($$select pg_temp.item_result('Paid', 1, 'failed', 'rfnd_ItemFirst')$$,
  'P0001', 'refund_conflict', 'Contradictory terminal evidence does not rewrite the record');
select throws_ok($$select pg_temp.item_claim('Paid', 2, 'prepare', 3, 'missing')$$,
  'P0001', 'refund_quantity_exceeded', 'The processed quantity consumes the refund allowance');
select ok((select jsonb_array_length(a->'prior_refunds') = 1 and
  a->'prior_refunds'->0 @> '{"provider_refund_id":"rfnd_ItemFirst","amount_paise":2817,"refund_status":"processed"}'::jsonb
  from (select pg_temp.item_claim('Paid', 2, 'prepare', 1, 'missing') a) second),
  'A later attempt carries the prior exact provider-bound result for capacity verification');
select throws_ok($$select pg_temp.item_result('Paid', 2, 'processed', 'rfnd_ItemFirst')$$,
  'P0001', 'refund_conflict', 'A provider refund ID cannot reconcile two attempts');
reset role;
insert into zooget_private.pilot_provider_refund_bindings (provider_refund_id, ledger, attempt_id)
values ('rfnd_ItemEarlierCapture', 'late_capture', gen_random_uuid()),
  ('rfnd_ItemEarlierCancellation', 'cancelled_order', gen_random_uuid());
set local role service_role;
select throws_ok($$select pg_temp.item_result('Paid', 2, 'processed', 'rfnd_ItemEarlierCapture')$$,
  'P0001', 'refund_conflict', 'A late-capture refund ID cannot reconcile an item refund');
select throws_ok($$select pg_temp.item_result('Paid', 2, 'processed', 'rfnd_ItemEarlierCancellation')$$,
  'P0001', 'refund_conflict', 'A full-cancellation refund ID cannot reconcile an item refund');
select is(pg_temp.item_result('Paid', 2, 'failed', 'rfnd_ItemFailed')->>'refund_status', 'failed',
  'A verified provider failure releases the reserved quantity');

reset role;
select set_config('request.jwt.claim.sub', pg_temp.item_actor(2)::text, true);
do $$ begin
  perform 1 from public.start_pilot_product_recall_v1('d3704000-0000-4000-8000-000000000001', 'Fixture item recall');
end $$;

set local role service_role;
select ok((select a->>'amount_paise' = '5634' and jsonb_array_length(a->'prior_refunds') = 2
  from (select pg_temp.item_claim('Paid', 3, 'prepare', 2, 'recalled') a) final),
  'Verified recalled lot authorizes remaining items and keeps failed evidence as prior history');
select is(pg_temp.item_result('Paid', 3, 'needs_review', null)->>'refund_status', 'needs_review',
  'Uncertain provider evidence becomes durable review');
select throws_ok($$select pg_temp.item_claim('Paid', 4, 'prepare', 1, 'recalled')$$,
  'P0001', 'refund_in_progress', 'Unresolved review preserves the refund quantity fence');
select is(pg_temp.item_claim('Paid', 3, 'authorize')->>'should_submit', 'false',
  'A case under review cannot submit new funds');
select is(pg_temp.item_result('Paid', 3, 'processed', 'rfnd_ItemRecall')->>'refund_status', 'processed',
  'Exact provider evidence can settle an item under review');
select throws_ok($$select pg_temp.item_claim('Paid', 4, 'prepare', 1, 'missing')$$,
  'P0001', 'refund_quantity_exceeded', 'The captured item quantity is fully consumed');
select ok((select count(*) = 3 and count(*) filter (where verified and amount_paise in (2817,5634)) = 2
  and bool_and(provider_payment_id = 'pay_ItemRefundPaid' and provider_order_id = 'order_ItemRefundPaid')
  from public.pilot_settlement_evidence_v1(pg_temp.item_actor(2), array[]::text[],
    array['rfnd_ItemFirst','rfnd_ItemRecall','rfnd_ItemFailed'])), 'Settlement verifies processed partial amounts, and excludes failures from verified outcomes');

select is(pg_temp.item_claim('Conflict', 10, 'prepare', 1, 'missing')->>'refund_status', 'pending',
  'Reserve an initially uncontested capture for the authorization recheck');
select is(public.pilot_receive_razorpay_capture_v1('order_ItemRefundConflict', 'pay_ItemRefundConflict', 8977, 'INR'),
  'needs_review', 'A conflicting signed receipt is registered');
select ok((select a->>'refund_status' = 'needs_review' and a->>'should_submit' = 'false'
  from (select pg_temp.item_claim('Conflict', 10, 'authorize') a) blocked), 'A fresh submit recheck holds contested evidence');
reset role;

select ok((select count(*) = 4 and sum(amount_paise) filter (where refund_status = 'processed') = 8451
  from zooget_private.pilot_item_refunds), 'Total processed item refunds cover merchandise and its tax only');
select is((select available_units from zooget_private.hub_catalog where product_id = pg_temp.item_product()),
  18, 'Item refunds make no stock changes');
select is((select count(*) from zooget_private.pilot_provider_refund_bindings where ledger = 'order_item'),
  3::bigint, 'All provider identifiers use the cross-ledger binding');
select ok((select jsonb_array_length(zooget_private.pilot_item_refund_receipt_rows(order_id)) = 3
  and zooget_private.pilot_item_refund_receipt_rows(order_id)::text !~ 'provider_|refund_receipt|policy_revision'
  from paid_item_refund_orders where label = 'Paid'), 'Buyer receipt helper returns only compact item evidence');

select * from finish();
rollback;
