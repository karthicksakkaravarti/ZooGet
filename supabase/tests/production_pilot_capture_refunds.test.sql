begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok((select bool_and(has_function_privilege('service_role', f.signature, 'EXECUTE')
    and not has_function_privilege('anon', f.signature, 'EXECUTE')
    and not has_function_privilege('authenticated', f.signature, 'EXECUTE'))
  from (values ('public.pilot_capture_refund_v1(uuid,uuid,text,text,uuid)'),
    ('public.record_pilot_capture_refund_v1(uuid,uuid,uuid,text,text,text,bigint,text,text,text)')) f(signature)),
  'Only the verified Edge service can call the production refund RPCs');
select ok((select count(*) = 2 and bool_and(c.relrowsecurity) from pg_class c
  where c.relnamespace = 'zooget_private'::regnamespace
    and c.relname in ('pilot_capture_refunds', 'pilot_capture_refund_events'))
  and not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name)
    cross join unnest(array['pilot_capture_refunds', 'pilot_capture_refund_events']) t(table_name)
    where has_table_privilege(r.role_name, 'zooget_private.' || t.table_name,
      'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
  ), 'Even the service role cannot bypass the attempt and audit RPCs');

create function pg_temp.refund_actor(p_number integer)
returns uuid language sql immutable as $$
  select ('1d100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;
create function pg_temp.refund_attempt(p_number integer)
returns uuid language sql immutable as $$
  select ('5d100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;
set local role service_role;
select throws_ok($$select * from public.pilot_capture_refund_v1(pg_temp.refund_actor(11),
    '6d100000-0000-4000-8000-000000000001', 'preview', null)$$,
  'P0001', 'checkout_closed', 'Production refunds are unavailable before designation');
reset role;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.refund_actor(n), '916' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from unnest(array[1, 2, 3, 4, 11, 12, 13, 14, 15]) n;
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('pilot-refund-foreign-hub', 'ramanathapuram', 'Other refund hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', pg_temp.refund_actor(11), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.refund_actor(12), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.refund_actor(13), 'admin', false),
  ('ramanathapuram-city-center', pg_temp.refund_actor(14), 'dispatcher', true),
  ('pilot-refund-foreign-hub', pg_temp.refund_actor(15), 'admin', true);
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('2d100000-0000-4000-8000-000000000011', 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 minutes',
  statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = '2d100000-0000-4000-8000-000000000011';
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.refund_actor(n), statement_timestamp() - interval '1 day', statement_timestamp() + interval '1 day'
from generate_series(1, 4) n;
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('2d100000-0000-4000-8000-000000000001', 'pilot-refund-fixture', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '2d100000-0000-4000-8000-000000000001', 2500, 20, true);
insert into zooget_private.inventory_lots
  (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('2d100000-0000-4000-8000-000000000015', 'ramanathapuram-city-center',
  '2d100000-0000-4000-8000-000000000001', 'Refund-Lot-A', 'QA lot fixture', 20, pg_temp.refund_actor(11));
insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('3d100000-0000-4000-8000-000000000001', 'ramanathapuram-city-center', 750, 40, 35, 'Pilot refund approval fixture');
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('3d100000-0000-4000-8000-000000000001', '2d100000-0000-4000-8000-000000000001', 2500, 100, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = '3d100000-0000-4000-8000-000000000001';

create temporary table pilot_refund_fixtures (booking integer primary key, reservation_id uuid not null, quote_id uuid not null);
grant select, insert on pilot_refund_fixtures to authenticated;
grant select on pilot_refund_fixtures to service_role;
create function pg_temp.accept_refund_quote(p_number integer)
returns void language plpgsql as $$
declare
  v_reservation_id uuid;
  v_quote_id uuid;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.refund_actor(p_number)::text, true);
  select r.reservation_id into strict v_reservation_id
  from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"2d100000-0000-4000-8000-000000000001","quantity":1}]',
    gen_random_uuid(), 'Refund fixture address', 'Refund fixture landmark') r;
  v_quote_id := (public.customer_checkout_quote_v1(v_reservation_id)->>'quote_id')::uuid;
  perform public.accept_checkout_quote_v1(v_reservation_id, v_quote_id);
  insert into pg_temp.pilot_refund_fixtures values (p_number, v_reservation_id, v_quote_id);
end;
$$;
create function pg_temp.bind_refund_quote(p_number integer)
returns void language plpgsql as $$
declare
  v_fixture pg_temp.pilot_refund_fixtures%rowtype;
begin
  select * into strict v_fixture from pg_temp.pilot_refund_fixtures where booking = p_number;
  perform 1 from public.pilot_checkout_payment_attempt_v1(pg_temp.refund_actor(p_number),
    v_fixture.reservation_id, v_fixture.quote_id, true);
  perform 1 from public.pilot_bind_checkout_payment_v1(pg_temp.refund_actor(p_number),
    v_fixture.reservation_id, v_fixture.quote_id, 'order_PilotRefund' || p_number);
end;
$$;

set local role authenticated;
do $$ begin for i in 1..4 loop perform pg_temp.accept_refund_quote(i); end loop; end $$;
set local role service_role;
do $$ begin for i in 1..4 loop perform pg_temp.bind_refund_quote(i); end loop; end $$;
reset role;
update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
do $$
begin
  for i in 1..4 loop
    if i <> 2 then
      perform set_config('request.jwt.claim.sub', pg_temp.refund_actor(i)::text, true);
      if not public.release_checkout_v1((select reservation_id from pilot_refund_fixtures where booking = i)) then
        raise exception 'fixture_release_failed';
      end if;
    end if;
  end loop;
end;
$$;
set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_PilotRefund1', 'pay_PilotRefundA', 3285, 'INR'),
  'refund_required', 'A real accepted pilot quote yields an exact late capture candidate');
select is(public.pilot_receive_razorpay_capture_v1('order_PilotRefund2', 'pay_PilotRefundGood', 3285, 'INR'),
  'acknowledged', 'The original paid order remains fulfilled by its own capture');
select is(public.pilot_receive_razorpay_capture_v1('order_PilotRefund2', 'pay_PilotRefundB', 3285, 'INR'),
  'refund_required', 'A second capture can refund without changing the original order');
select is(public.pilot_receive_razorpay_capture_v1('order_PilotRefund3', 'pay_PilotRefundC', 3285, 'INR'),
  'refund_required', 'A canonical candidate can acquire conflicting signed evidence');
select is(public.pilot_receive_razorpay_capture_v1('order_PilotRefund3', 'pay_PilotRefundC', 3286, 'INR'),
  'needs_review', 'The conflicting variant is recorded for the same provider payment');
select is(public.pilot_receive_razorpay_capture_v1('order_PilotRefund4', 'pay_PilotRefundD', 3285, 'INR'),
  'refund_required', 'An exact fourth capture is eligible before a late conflict');
select is(public.pilot_receive_razorpay_capture_v1('order_PilotRefundUnmatched', 'pay_PilotRefundUnknown', 3285, 'INR'),
  'unmatched', 'An unbound webhook creates evidence only');
reset role;
set constraints zooget_private.register_pilot_payment_receipt_case immediate;
create temporary table pilot_refund_test_cases as
select k.case_id, k.provider_payment_id from zooget_private.pilot_payment_review_cases k
where k.provider_payment_id like 'pay_PilotRefund%';
grant select on pilot_refund_test_cases to service_role;
create function pg_temp.refund_case(p_payment text)
returns uuid language sql as $$ select case_id from pg_temp.pilot_refund_test_cases where provider_payment_id = 'pay_PilotRefund' || p_payment $$;
create function pg_temp.refund_call(p_payment text, p_action text, p_reason text default null,
  p_attempt integer default null, p_actor integer default 11)
returns jsonb language sql as $$
  select to_jsonb(r) from public.pilot_capture_refund_v1(pg_temp.refund_actor(p_actor), pg_temp.refund_case(p_payment),
    p_action, p_reason, pg_temp.refund_attempt(p_attempt)) r;
$$;
create function pg_temp.refund_record(p_payment text, p_attempt integer, p_order integer, p_provider_refund text,
  p_status text, p_amount bigint default 3285, p_currency text default 'INR', p_receipt text default null,
  p_actor integer default 12, p_provider_payment text default null)
returns jsonb language sql as $$
  select to_jsonb(r) from public.record_pilot_capture_refund_v1(pg_temp.refund_actor(p_actor),
    pg_temp.refund_case(p_payment), pg_temp.refund_attempt(p_attempt),
    coalesce(p_provider_payment, 'pay_PilotRefund' || p_payment), 'order_PilotRefund' || p_order, p_provider_refund,
    p_amount, p_currency, coalesce(p_receipt, 'ZG-P-' || replace(pg_temp.refund_attempt(p_attempt)::text, '-', '')), p_status) r;
$$;

set local role service_role;
select throws_ok($$select pg_temp.refund_call('A', 'preview', null, null, 1)$$, 'P0001', 'forbidden', 'A buyer cannot preview live refunds');
select throws_ok($$select pg_temp.refund_call('A', 'prepare', 'Reason by inactive admin', 1, 13)$$,
  'P0001', 'forbidden', 'An inactive admin cannot prepare a refund');
select throws_ok($$select pg_temp.refund_record('A', 1, 1, 'rfnd_FixtureAdmin', 'processed', 3285, 'INR', null, 14)$$,
  'P0001', 'forbidden', 'A dispatcher cannot record a refund');
select throws_ok($$select pg_temp.refund_call('A', 'status', null, null, 15)$$,
  'P0001', 'forbidden', 'An admin of another hub cannot read a pilot refund attempt');
select is(pg_temp.refund_call('Good', 'preview'), null::jsonb, 'A confirmed canonical capture is not a candidate for this full refund');
select is(pg_temp.refund_call('Unknown', 'preview'), null::jsonb, 'Unmatched receipt without canonical capture cannot initiate any refund');
select ok((select r->>'status' = 'not_started' and r->>'amount_paise' = '3285' and r->>'currency' = 'INR'
    and r->>'attempt_id' is null and r->>'refund_receipt' is null and r->>'idempotency_key' is null
    and r->>'reason' is null and r->>'updated_at' is null and r->>'should_submit' = 'false'
  from (select pg_temp.refund_call('A', 'preview') r) result), 'Preview exposes the exact approved total without writing an attempt');
select is(pg_temp.refund_call('A', 'status'), pg_temp.refund_call('A', 'preview'),
  'Status of an eligible unstarted case is read-only');
select throws_ok($$select pg_temp.refund_record('A', 1, 1, 'rfnd_FixtureOrphan', 'processed')$$,
  'P0001', 'refund_mismatch', 'Provider evidence cannot skip durable prepare');
select throws_ok($$select pg_temp.refund_call('A', 'prepare', null, 1)$$,
  'P0001', 'invalid_request', 'A refund needs explicit reason evidence');
select throws_ok($$select pg_temp.refund_call('A', 'prepare', 'Late capture', null)$$,
  'P0001', 'invalid_request', 'A refund needs the exact request UUID');
select throws_ok($$select pg_temp.refund_call('A', 'prepare', U&'Late\2028capture', 1)$$,
  'P0001', 'invalid_request', 'Line separator is rejected in reason evidence');
select throws_ok($$select pg_temp.refund_call('A', 'prepare', repeat('a', 241), 1)$$,
  'P0001', 'invalid_request', 'Reason length is bounded by the finance audit limit');
select throws_ok($$select pg_temp.refund_call('C', 'prepare', 'Released hold', 3)$$,
  'P0001', 'refund_conflict', 'Conflicting capture evidence blocks initial provider authorization');
reset role;
select is_empty('select 1 from zooget_private.pilot_capture_refunds',
  'Preview, denied preparation and conflicting evidence leave no partial attempt');
select is_empty('select 1 from zooget_private.pilot_capture_refund_events',
  'Preview and denied preparation leave no partial authorization audit');

set local role service_role;
create temporary table refund_authorization as
select pg_temp.refund_call('A', 'prepare', '  Released    hold  ', 1) as data;
select ok((select data->>'case_id' = pg_temp.refund_case('A')::text and data->>'attempt_id' = pg_temp.refund_attempt(1)::text
    and data->>'reason' = 'Released hold' and data->>'status' = 'pending' and data->>'should_submit' = 'true'
    and data->>'provider_payment_id' = 'pay_PilotRefundA' and data->>'provider_order_id' = 'order_PilotRefund1'
    and data->>'amount_paise' = '3285' and data->>'currency' = 'INR' and data->>'updated_at' is not null
    and data->>'refund_receipt' = 'ZG-P-5d100000000040008000000000000001'
    and data->>'idempotency_key' = data->>'refund_receipt' from refund_authorization),
  'Prepare pins the exact quote-backed capture and durable idempotency evidence');
select is(pg_temp.refund_call('A', 'prepare', 'Released hold', 1, 12),
  (select data from refund_authorization), 'An active admin can explicitly retry the same normalized attempt with the same key');
select is(pg_temp.refund_call('A', 'status')->>'should_submit', 'false', 'Status polling alone never authorizes a provider POST');
select throws_ok($$select pg_temp.refund_call('A', 'prepare', 'A different reason', 1)$$,
  'P0001', 'refund_conflict', 'Reusing the input UUID cannot change the reason');
select throws_ok($$select pg_temp.refund_call('A', 'prepare', 'Released hold', 9)$$,
  'P0001', 'refund_conflict', 'A different attempt cannot refund the same capture');
select throws_ok($$select pg_temp.refund_call('B', 'prepare', 'Extra capture', 1)$$,
  'P0001', 'refund_conflict', 'An attempt UUID cannot be used for a different capture');
select is(pg_temp.refund_call('B', 'prepare', 'Extra capture', 2)->>'should_submit', 'true',
  'The separate extra capture can prepare its own full refund');
select is(pg_temp.refund_call('D', 'prepare', 'Released hold', 4)->>'should_submit', 'true',
  'Preparation can precede an independent capture conflict');
select is(public.pilot_receive_razorpay_capture_v1('order_PilotRefund4', 'pay_PilotRefundD', 3285, 'USD'),
  'needs_review', 'A later conflicting webhook variant is retained for review');
select throws_ok($$select pg_temp.refund_call('D', 'prepare', 'Released hold', 4)$$,
  'P0001', 'refund_conflict', 'A later conflict blocks repeat submission authorization');
select is(pg_temp.refund_record('D', 4, 4, 'rfnd_PilotRefundD', 'processed')->>'status',
  'processed', 'An already submitted refund can reconcile exact provider evidence despite capture conflict');
select throws_ok($$select pg_temp.refund_record('A', 9, 1, 'rfnd_PilotRefundA', 'processed')$$,
  'P0001', 'refund_mismatch', 'A different attempt cannot reconcile a capture');
select throws_ok($$select pg_temp.refund_record('A', 1, 1, 'rfnd_PilotRefundA', 'processed', 2500)$$,
  'P0001', 'refund_mismatch', 'Provider evidence must refund the entire payable amount');
select throws_ok($$select pg_temp.refund_record('A', 1, 1, 'rfnd_PilotRefundA', 'processed', 3285, 'USD')$$,
  'P0001', 'refund_mismatch', 'Provider evidence must retain INR');
select throws_ok($$select pg_temp.refund_record('A', 1, 2, 'rfnd_PilotRefundA', 'processed')$$,
  'P0001', 'refund_mismatch', 'Provider evidence must retain the payment provider order');
select throws_ok($$select pg_temp.refund_record('A', 1, 1, 'rfnd_PilotRefundA', 'processed', 3285, 'INR', null, 12, 'pay_PilotRefundB')$$,
  'P0001', 'refund_mismatch', 'Provider evidence must retain the exact captured payment');
select throws_ok($$select pg_temp.refund_record('A', 1, 1, 'rfnd_PilotRefundA', 'processed', 3285, 'INR', 'ZG-other-receipt')$$,
  'P0001', 'refund_mismatch', 'Provider evidence must retain the durable attempt receipt');
select throws_ok($$select pg_temp.refund_record('A', 1, 1, null, 'processed')$$,
  'P0001', 'refund_mismatch', 'A successful outcome must have a matching provider refund identifier');
select is(pg_temp.refund_record('A', 1, 1, 'rfnd_PilotRefundA', 'pending')->>'provider_refund_id',
  'rfnd_PilotRefundA', 'Verified pending provider evidence pins its refund identifier');
select is(pg_temp.refund_call('A', 'prepare', 'Released hold', 1)->>'should_submit', 'false',
  'A verified pending refund cannot be submitted a second time');
select throws_ok($$select pg_temp.refund_record('A', 1, 1, 'rfnd_PilotRefundWrong', 'processed')$$,
  'P0001', 'refund_mismatch', 'A replacement provider refund identifier cannot settle the attempt');
select is(pg_temp.refund_record('A', 1, 1, null, 'needs_review')->>'status',
  'needs_review', 'Definitive conflicting provider evidence can hold the attempt for review');
select ok((select r->>'provider_refund_id' = 'rfnd_PilotRefundA' and r->>'should_submit' = 'false'
  from (select pg_temp.refund_call('A', 'prepare', 'Released hold', 1) r) result),
  'Needs review preserves the pinned provider ID and cannot authorize another POST');
create temporary table refund_processed as
select pg_temp.refund_record('A', 1, 1, 'rfnd_PilotRefundA', 'processed') as data;
select is((select data->>'status' from refund_processed), 'processed',
  'Exact verified evidence can reconcile the review case to processed');
select is(pg_temp.refund_record('A', 1, 1, 'rfnd_PilotRefundA', 'pending'),
  (select data from refund_processed), 'A stale pending observation cannot change a processed refund');
select is(pg_temp.refund_record('A', 1, 1, null, 'needs_review'),
  (select data from refund_processed), 'Late review evidence cannot overwrite a processed refund');
select throws_ok($$select pg_temp.refund_record('B', 2, 2, 'rfnd_PilotRefundA', 'processed')$$,
  'P0001', 'refund_mismatch', 'A provider refund identifier cannot be reused by another capture');
select is(pg_temp.refund_record('B', 2, 2, 'rfnd_PilotRefundFailed', 'failed')->>'status',
  'failed', 'Exact verified failure remains a durable terminal outcome');
select is(pg_temp.refund_call('B', 'prepare', 'Extra capture', 2)->>'should_submit', 'false',
  'A failed refund cannot silently create another provider attempt');
reset role;

select ok((select c.refund_resolved_at = r.updated_at and r.prepared_by = pg_temp.refund_actor(11)
  from zooget_private.pilot_payment_review_cases c
  join zooget_private.pilot_capture_refunds r using (case_id)
  where c.case_id = pg_temp.refund_case('A')), 'Only verified processed evidence resolves the stable finance case');
select is((select refund_resolved_at from zooget_private.pilot_payment_review_cases where case_id = pg_temp.refund_case('B')),
  null::timestamptz, 'A failed provider refund does not mark the finance case resolved');
select is((select status from zooget_private.pilot_payment_review_summary where case_id = pg_temp.refund_case('D')),
  'needs_review', 'Independent capture conflict stays visible after the exact refund settled');
select ok((select count(*) = 4
  and count(*) filter (where event = 'prepared' and actor_id = pg_temp.refund_actor(11)) = 1
  and count(*) filter (where event = 'reconciled' and actor_id = pg_temp.refund_actor(12)) = 3
  from zooget_private.pilot_capture_refund_events where attempt_id = pg_temp.refund_attempt(1)),
  'The audit keeps the first authorization and each actual provider status transition');
select is((select count(*) from zooget_private.checkout_orders), 1::bigint,
  'Refund operations never create, cancel, or change the original order');
select is((select available_units from zooget_private.hub_catalog
  where product_id = '2d100000-0000-4000-8000-000000000001'), 19,
  'Only the original accepted order changed stock');
select is((select count(*) from zooget_private.checkout_captures where disposition = 'refund_required'), 4::bigint,
  'Refund operations keep all original canonical capture evidence');

select * from finish();
rollback;
