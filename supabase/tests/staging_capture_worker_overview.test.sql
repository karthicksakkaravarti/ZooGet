begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
set local timezone = 'UTC';

select plan(13);

select ok(has_function_privilege('authenticated', 'public.hub_operations_overview_v2(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hub_operations_overview_v2(text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.hub_operations_overview_v2(text)', 'EXECUTE'),
  'Only authenticated sessions can request the worker overview');
select ok(not has_table_privilege('authenticated', 'zooget_private.staging_razorpay_webhook_inbox', 'SELECT')
  and not has_table_privilege('authenticated', 'pgmq.q_zooget_staging_razorpay_capture', 'SELECT')
  and not has_table_privilege('authenticated', 'pgmq.a_zooget_staging_razorpay_capture', 'SELECT')
  and not has_function_privilege('authenticated', 'zooget_private.process_staging_razorpay_webhook_queue_v1(integer)', 'EXECUTE'),
  'Overview access does not grant direct inbox access or permission to run the worker');

insert into auth.users (id)
select ('1c000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid from generate_series(1, 5) n;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('capture-overview-other-hub', 'ramanathapuram', 'Other hub', 'மற்றவை');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values
  ('ramanathapuram-city-center', '1c000000-0000-4000-8000-000000000001', 'admin', true),
  ('ramanathapuram-city-center', '1c000000-0000-4000-8000-000000000002', 'admin', false),
  ('ramanathapuram-city-center', '1c000000-0000-4000-8000-000000000003', 'dispatcher', true),
  ('capture-overview-other-hub', '1c000000-0000-4000-8000-000000000004', 'admin', true);

set local role anon;
select throws_ok($$select public.hub_operations_overview_v2('ramanathapuram-city-center')$$,
  '42501', 'permission denied for function hub_operations_overview_v2', 'Anonymous caller cannot see the overview');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '1c000000-0000-4000-8000-000000000005';
select throws_ok($$select public.hub_operations_overview_v2('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Customer cannot see worker details');
set local request.jwt.claim.sub = '1c000000-0000-4000-8000-000000000002';
select throws_ok($$select public.hub_operations_overview_v2('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Revoked admin cannot see worker details');
set local request.jwt.claim.sub = '1c000000-0000-4000-8000-000000000003';
select throws_ok($$select public.hub_operations_overview_v2('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Dispatcher cannot see worker details');
set local request.jwt.claim.sub = '1c000000-0000-4000-8000-000000000004';
select throws_ok($$select public.hub_operations_overview_v2('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Another hub admin cannot see the city-center worker');
set local request.jwt.claim.sub = '1c000000-0000-4000-8000-000000000001';
select throws_ok($$select public.hub_operations_overview_v2('capture-overview-other-hub')$$,
  'P0001', 'forbidden', 'Worker overview cannot be requested for another hub');
select is(public.hub_operations_overview_v2('ramanathapuram-city-center') - 'capture_worker',
  public.hub_operations_overview_v1('ramanathapuram-city-center'), 'Version 2 preserves the complete version 1 snapshot');
select is(public.hub_operations_overview_v2('ramanathapuram-city-center')->'capture_worker',
  '{"pending_count":0,"due_count":0,"needs_review_count":0,"oldest_pending_at":null,
    "scheduler_state":"unavailable","last_successful_run_at":null}'::jsonb,
  'Fresh database reports empty queues and unavailable Cron history');
reset role;

insert into zooget_private.checkout_reservations
  (id, user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at)
select ('2c000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, '1c000000-0000-4000-8000-000000000005',
  'ramanathapuram-city-center', gen_random_uuid(), 9.5, 78.5, 2500, '[]', now(), now() + interval '10 minutes'
from generate_series(1, 6) n;
insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, provider_order_id, razorpay_test)
select ('2c000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid,
  'ZG-WorkerOverview-' || n, 2500, 'order_WorkerOverview' || n, true
from generate_series(1, 6) n;

do $$
begin
  perform public.enqueue_staging_razorpay_capture_v1('order_WorkerOverview' || n, 'pay_WorkerOverview' || n, 2500, 'INR')
  from generate_series(1, 3) n;
end;
$$;

update zooget_private.staging_razorpay_webhook_inbox i
set received_at = case i.provider_payment_id
    when 'pay_WorkerOverview1' then timestamptz '2026-01-01 07:00Z'
    when 'pay_WorkerOverview2' then timestamptz '2026-01-01 08:00Z'
    else timestamptz '2026-01-01 06:00Z' end
where i.provider_payment_id in ('pay_WorkerOverview1', 'pay_WorkerOverview2', 'pay_WorkerOverview3');

update zooget_private.staging_razorpay_webhook_inbox i
set next_attempt_at = (select m.vt from pgmq.set_vt('zooget_staging_razorpay_capture', i.queue_message_id, 600) m)
where i.provider_payment_id = 'pay_WorkerOverview3';

insert into zooget_private.staging_razorpay_webhook_inbox
  (provider_payment_id, provider_order_id, reservation_id, hub_slug, amount_paise, currency, state,
    received_at, finalized_at, last_error)
select 'pay_WorkerOverview' || f.n, 'order_WorkerOverview' || f.n,
  ('2c000000-0000-4000-8000-' || lpad(f.n::text, 12, '0'))::uuid, 'ramanathapuram-city-center',
  2500, 'INR', f.state, timestamptz '2026-01-01 04:00Z', now(),
  case when f.state = 'needs_review' then 'payment_mismatch' end
from (values (4, 'needs_review'), (5, 'acknowledged'), (6, 'refund_required')) f(n, state);

set local role authenticated;
select is(public.hub_operations_overview_v2('ramanathapuram-city-center')->'capture_worker',
  '{"pending_count":3,"due_count":2,"needs_review_count":1,"oldest_pending_at":"2026-01-01T06:00:00+00:00",
    "scheduler_state":"unavailable","last_successful_run_at":null}'::jsonb,
  'Worker summary includes exact pending, due and terminal review counts and no row details');
select is((public.hub_operations_overview_v2('ramanathapuram-city-center')->>'observed_at')::timestamptz,
  statement_timestamp(), 'The appended worker data shares the existing observation time');
reset role;

select ok((select count(*) = 3 and bool_and(read_ct = 0) from pgmq.q_zooget_staging_razorpay_capture)
  and not exists (select 1 from pgmq.a_zooget_staging_razorpay_capture), 'Reading the overview has no effect on queue processing');

select * from finish();
rollback;
