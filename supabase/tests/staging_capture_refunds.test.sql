begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(33);

select ok((select bool_and(has_function_privilege('service_role', signature, 'EXECUTE')
  and not has_function_privilege('authenticated', signature, 'EXECUTE')
  and not has_function_privilege('anon', signature, 'EXECUTE'))
  from (values ('public.staging_capture_refund_v1(uuid,uuid,boolean)'),
    ('public.record_staging_capture_refund_v1(uuid,text,text,bigint,text)')) as f(signature)),
  'Only the service can claim and record a capture refund');
select ok(has_function_privilege('authenticated', 'public.hub_capture_refunds_v1(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hub_capture_refunds_v1(text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.hub_capture_refunds_v1(text)', 'EXECUTE'),
  'The case list requires a signed-in caller');
select ok((select relrowsecurity from pg_class where oid = 'zooget_private.checkout_capture_refunds'::regclass)
  and not has_table_privilege('authenticated', 'zooget_private.capture_refund_candidates', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.checkout_capture_refunds', 'UPDATE'),
  'The private projection and refund ledger are inaccessible directly');

insert into auth.users (id)
select ('18000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid from generate_series(1, 9) as s(i);

insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('different-hub', 'ramanathapuram', 'Other hub', 'மற்றொரு மையம்');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values
  ('ramanathapuram-city-center', '18000000-0000-4000-8000-000000000005', 'admin', true),
  ('ramanathapuram-city-center', '18000000-0000-4000-8000-000000000006', 'admin', false),
  ('different-hub', '18000000-0000-4000-8000-000000000007', 'admin', true),
  ('ramanathapuram-city-center', '18000000-0000-4000-8000-000000000008', 'dispatcher', true),
  ('ramanathapuram-city-center', '18000000-0000-4000-8000-000000000009', 'admin', true);
insert into zooget_private.staging_checkout_testers (user_id)
select id from auth.users where id between
  '18000000-0000-4000-8000-000000000001' and '18000000-0000-4000-8000-000000000003';

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('28000000-0000-4000-8000-000000000001', 'capture-refund-test-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '28000000-0000-4000-8000-000000000001', 2500, 20, true);

do $$
declare
  v_fixture record;
  v_user uuid;
  v_hold record;
begin
  for v_fixture in select * from (values ('Late', 1), ('Confirmed', 2), ('Deleted', 3), ('Live', 4)) as f(label, n) loop
    v_user := ('18000000-0000-4000-8000-' || lpad(v_fixture.n::text, 12, '0'))::uuid;
    perform set_config('request.jwt.claim.sub', v_user::text, true);
    select * into strict v_hold from public.reserve_checkout_v2(9.5, 78.5,
      '[{"product_id":"28000000-0000-4000-8000-000000000001","quantity":1}]'::jsonb,
      gen_random_uuid(), '20 Main Road', 'Clock tower');

    if v_fixture.label = 'Live' then
      perform * from public.prepare_checkout_payment_v1(v_user, v_hold.reservation_id);
    else
      perform * from public.staging_razorpay_checkout_attempt_v1(v_user, v_hold.reservation_id, true);
    end if;
    perform * from public.bind_checkout_payment_v1(v_user, v_hold.reservation_id,
      'order_Capture' || v_fixture.label, v_hold.subtotal_paise, 'INR');

    if v_fixture.label = 'Deleted' then
      delete from zooget_private.checkout_reservations where id = v_hold.reservation_id;
    elsif v_fixture.label <> 'Confirmed' then
      update zooget_private.checkout_reservations
      set created_at = clock_timestamp() - interval '1 hour', expires_at = clock_timestamp() - interval '1 minute'
      where id = v_hold.reservation_id;
    end if;

    if v_fixture.label = 'Live' then
      perform * from public.record_checkout_capture_v1('order_CaptureLive', 'pay_CaptureLive', 2500, 'INR');
    else
      perform * from public.record_staging_razorpay_capture_v1('order_Capture' || v_fixture.label,
        'pay_Capture' || v_fixture.label, 2500, 'INR');
    end if;
  end loop;
end;
$$;

select is((select c.status from public.record_staging_razorpay_capture_v1(
  'order_CaptureConfirmed', 'pay_CaptureDuplicate', 2500, 'INR') as c),
  'refund_required', 'A second capture for a paid order requires its own refund');

insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, provider_order_id, razorpay_test)
values ('38000000-0000-4000-8000-000000000001', 'ZG-unscoped-fixture', 2500, 'order_CaptureUnscoped', true);
insert into zooget_private.checkout_captures (provider_payment_id, reservation_id, amount_paise, currency, disposition)
values ('pay_CaptureUnscoped', '38000000-0000-4000-8000-000000000001', 2500, 'INR', 'refund_required');

create temporary table capture_refund_cases as
select substring(c.provider_payment_id from length('pay_Capture') + 1) as label, c.case_id, o.id as order_id
from zooget_private.checkout_captures as c
left join zooget_private.checkout_orders as o on o.reservation_id = c.reservation_id
where c.provider_payment_id in ('pay_CaptureLate', 'pay_CaptureConfirmed', 'pay_CaptureDeleted',
  'pay_CaptureLive', 'pay_CaptureDuplicate', 'pay_CaptureUnscoped');
grant select on capture_refund_cases to authenticated, service_role;
create temporary table capture_refund_results (result jsonb not null);
grant select, insert on capture_refund_results to service_role;

create function pg_temp.claim(p_label text, p_start boolean default true, p_actor integer default 5)
returns jsonb
language sql
as $$
  select to_jsonb(r) from capture_refund_cases as c
  cross join lateral public.staging_capture_refund_v1(
    ('18000000-0000-4000-8000-' || lpad(p_actor::text, 12, '0'))::uuid, c.case_id, p_start
  ) as r where c.label = p_label;
$$;

create function pg_temp.record_refund(p_label text, p_provider_id text, p_status text,
  p_amount bigint default 2500, p_payment_id text default null)
returns jsonb
language sql
as $$
  select to_jsonb(r) from capture_refund_cases as c
  cross join lateral public.record_staging_capture_refund_v1(c.case_id,
    coalesce(p_payment_id, 'pay_Capture' || p_label), p_provider_id, p_amount, p_status
  ) as r where c.label = p_label;
$$;

set local role authenticated;
set local request.jwt.claim.sub = '18000000-0000-4000-8000-000000000001';
select throws_ok($$select * from public.hub_capture_refunds_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'A customer cannot read the refund queue');
set local request.jwt.claim.sub = '18000000-0000-4000-8000-000000000008';
select throws_ok($$select * from public.hub_capture_refunds_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'A dispatcher cannot read the refund queue');
set local request.jwt.claim.sub = '18000000-0000-4000-8000-000000000005';
select throws_ok($$select * from public.hub_capture_refunds_v1('different-hub')$$,
  'P0001', 'forbidden', 'The refund queue is scoped to the pilot hub');
select set_eq($$select c.label from public.hub_capture_refunds_v1('ramanathapuram-city-center') as r
  join capture_refund_cases as c using (case_id)$$, $$values ('Late'), ('Deleted'), ('Duplicate')$$,
  'Only unconfirmed city-center Test Mode captures enter the queue, including captures after reservation deletion');
select ok((select count(*) = 3 and bool_and(r.status = 'needs_review' and r.amount_paise = 2500
  and r.order_id is not distinct from c.order_id and r.received_at is not null
  and not (to_jsonb(r) ?| array['provider_payment_id', 'provider_refund_id', 'refund_receipt', 'user_id', 'address']))
  from public.hub_capture_refunds_v1('ramanathapuram-city-center') as r join capture_refund_cases as c using (case_id)),
  'The queue shows minimal review data and links only the already accepted order');
reset role;

set local role service_role;
select throws_ok($$select pg_temp.claim('Late', true, 1)$$,
  'P0001', 'forbidden', 'A customer cannot claim a refund');
select throws_ok($$select pg_temp.claim('Late', true, 6)$$,
  'P0001', 'forbidden', 'An inactive admin cannot claim a refund');
select throws_ok($$select pg_temp.claim('Late', true, 7)$$,
  'P0001', 'forbidden', 'A different hub admin cannot claim a refund');
select throws_ok($$select pg_temp.claim('Late', null)$$,
  'P0001', 'invalid_request', 'The service must explicitly claim or reconcile the case');
select is_empty($$select * from public.staging_capture_refund_v1(
  '18000000-0000-4000-8000-000000000005', '38000000-0000-4000-8000-000000000002', true)$$,
  'An unknown case returns no result');
select is_empty($$select r.* from capture_refund_cases as c cross join lateral public.staging_capture_refund_v1(
  '18000000-0000-4000-8000-000000000005', c.case_id, true) as r
  where c.label in ('Confirmed', 'Live', 'Unscoped')$$, 'Confirmed, Live Mode and unscoped captures cannot be claimed');
select throws_ok($$select pg_temp.claim('Late', false)$$,
  'P0001', 'refund_not_started', 'Reconciliation does not create an unclaimed refund');
select throws_ok($$select pg_temp.record_refund('Late', 'rfnd_CaptureLate', 'processed')$$,
  'P0001', 'refund_mismatch', 'A provider result requires an existing claim');

insert into capture_refund_results values (pg_temp.claim('Late'));
select ok((select result->>'status' = 'pending' and result->>'amount_paise' = '2500'
  and result->>'provider_payment_id' = 'pay_CaptureLate' and result->'provider_refund_id' = 'null'::jsonb
  and result->>'refund_receipt' = 'ZG-L-' || replace(result->>'case_id', '-', '')
  from capture_refund_results), 'Claiming creates one pending refund with a stable receipt for the full late capture');
select is(pg_temp.claim('Late'), (select result from capture_refund_results), 'Retrying the claim preserves the same receipt');
select is(pg_temp.claim('Late', false, 9), (select result from capture_refund_results),
  'Another active admin can reconcile an existing claim');
select throws_ok($$select pg_temp.record_refund('Late', 'rfnd_CaptureLate', 'processed', 2499)$$,
  'P0001', 'refund_mismatch', 'Provider amount must match the captured amount');
select throws_ok($$select pg_temp.record_refund('Late', 'rfnd_CaptureLate', 'processed', 2500, 'pay_CaptureConfirmed')$$,
  'P0001', 'refund_mismatch', 'Provider result must reference the selected captured payment');
select is(pg_temp.record_refund('Late', 'rfnd_CaptureLate', 'pending')->>'provider_refund_id',
  'rfnd_CaptureLate', 'A pending provider refund binds its unique identifier');
select throws_ok($$select pg_temp.record_refund('Late', 'rfnd_CaptureOther', 'processed')$$,
  'P0001', 'refund_mismatch', 'A second provider refund cannot take over the claim');
select is(pg_temp.record_refund('Late', 'rfnd_CaptureLate', 'processed')->>'status',
  'processed', 'A matched provider result can settle the refund');
select is(pg_temp.record_refund('Late', 'rfnd_CaptureLate', 'pending')->>'status',
  'processed', 'A stale pending response cannot change a processed refund');
select is(pg_temp.claim('Duplicate')->>'provider_payment_id', 'pay_CaptureDuplicate',
  'An extra capture claim uses its own provider payment rather than the accepted one');
select is(pg_temp.record_refund('Duplicate', 'rfnd_CaptureDuplicate', 'failed')->>'status',
  'failed', 'A provider failure records a terminal state');
select is(pg_temp.claim('Duplicate')->>'status', 'failed', 'A duplicate claim cannot restart a failed provider refund');
reset role;

select ok((select available_units = 19 from zooget_private.hub_catalog
  where product_id = '28000000-0000-4000-8000-000000000001') and (select count(distinct o.id) = 1
  and bool_and(o.status = 'confirmed' and o.id = (select order_id from capture_refund_cases where label = 'Confirmed'))
  and bool_and(c.disposition = 'confirmed') filter (where f.label = 'Confirmed')
  from zooget_private.checkout_orders as o join zooget_private.checkout_captures as c using (reservation_id)
  join capture_refund_cases as f on f.case_id = c.case_id),
  'Late refunds leave inventory and the original order unchanged');

set local role authenticated;
select set_eq($$select c.label, r.status from public.hub_capture_refunds_v1('ramanathapuram-city-center') as r
  join capture_refund_cases as c using (case_id)$$,
  $$values ('Late', 'processed'), ('Deleted', 'needs_review'), ('Duplicate', 'failed')$$,
  'The admin queue reflects durable refund outcomes');
reset role;

with newer_captures as (
  insert into zooget_private.checkout_captures (
    provider_payment_id, reservation_id, amount_paise, currency, disposition, received_at
  )
  select 'pay_CaptureNew' || n, c.reservation_id, c.amount_paise, c.currency, 'refund_required',
    clock_timestamp() + n * interval '1 second'
  from zooget_private.checkout_captures as c cross join generate_series(1, 26) as s(n)
  where c.provider_payment_id = 'pay_CaptureConfirmed'
  returning case_id, provider_payment_id
)
insert into zooget_private.checkout_capture_refunds (case_id, status, provider_refund_id)
select case_id, 'processed', replace(provider_payment_id, 'pay_', 'rfnd_')
from newer_captures where provider_payment_id <> 'pay_CaptureNew26';
insert into zooget_private.checkout_capture_refunds (case_id)
select case_id from zooget_private.checkout_captures where provider_payment_id = 'pay_CaptureNew26';

set local role authenticated;
select is((select count(*) from public.hub_capture_refunds_v1('ramanathapuram-city-center')),
  25::bigint, 'The review queue is capped at 25 results');
select results_eq($$select status from public.hub_capture_refunds_v1('ramanathapuram-city-center') limit 2$$,
  $$values ('pending'), ('needs_review')$$, 'Open cases appear first in newest-first order ahead of later terminal results');
reset role;

select * from finish();
rollback;
