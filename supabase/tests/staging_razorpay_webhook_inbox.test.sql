begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(45);

select ok(has_function_privilege('service_role', 'public.enqueue_staging_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.enqueue_staging_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.enqueue_staging_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE'),
  'Only the service role can enqueue verified captures');
select ok(not has_function_privilege('service_role', 'zooget_private.process_staging_razorpay_webhook_queue_v1(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'zooget_private.process_staging_razorpay_webhook_queue_v1(integer)', 'EXECUTE'),
  'The SQL worker is owner-only');
select ok((select bool_and(relrowsecurity and relpersistence = 'p') from pg_class where oid in (
  'pgmq.q_zooget_staging_razorpay_capture'::regclass, 'pgmq.a_zooget_staging_razorpay_capture'::regclass,
  'zooget_private.staging_razorpay_webhook_inbox'::regclass))
  and not has_table_privilege('service_role', 'pgmq.q_zooget_staging_razorpay_capture', 'INSERT')
  and not has_table_privilege('authenticated', 'pgmq.a_zooget_staging_razorpay_capture', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.staging_razorpay_webhook_inbox', 'SELECT'),
  'Inbox and the active and archived queue are logged and protected');
select throws_ok($$select zooget_private.process_staging_razorpay_webhook_queue_v1(11)$$,
  'P0001', 'invalid_request', 'Worker rejects a batch beyond the staging bound');

create function pg_temp.inbox_reservation(n integer)
returns uuid language sql immutable as $$
  select ('2b000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.enqueue_fixture(n integer, p_payment text default null, p_amount bigint default 2500)
returns text language sql as $$
  select public.enqueue_staging_razorpay_capture_v1('order_Inbox' || n, coalesce(p_payment, 'pay_Inbox' || n), p_amount, 'INR')
$$;
create function pg_temp.inbox_stock(p_hub_slug text default 'ramanathapuram-city-center')
returns integer language sql stable as $$
  select c.available_units from zooget_private.hub_catalog c
  where c.hub_slug = p_hub_slug and c.product_id = '3b000000-0000-4000-8000-000000000001';
$$;

insert into auth.users (id)
select ('1b000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid from generate_series(1, 9) n;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('inbox-other-hub', 'ramanathapuram', 'Other', 'மற்றவை');
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('3b000000-0000-4000-8000-000000000001', 'inbox-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values
  ('ramanathapuram-city-center', '3b000000-0000-4000-8000-000000000001', 2500, 20, true),
  ('inbox-other-hub', '3b000000-0000-4000-8000-000000000001', 2500, 20, true);

insert into zooget_private.checkout_reservations
  (id, user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at, released_at)
select pg_temp.inbox_reservation(n), ('1b000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid,
  case when n = 3 then 'inbox-other-hub' else 'ramanathapuram-city-center' end, gen_random_uuid(), 9.5, 78.5, 2500,
  '[{"product_id":"3b000000-0000-4000-8000-000000000001","quantity":1}]',
  now() - interval '1 minute', now() + interval '9 minutes', case when n in (2, 8) then now() end
from generate_series(1, 9) n;
insert into zooget_private.checkout_reservation_items (reservation_id, product_id, quantity)
select pg_temp.inbox_reservation(n), '3b000000-0000-4000-8000-000000000001', 1 from generate_series(1, 9) n;
insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, provider_order_id, razorpay_test)
select pg_temp.inbox_reservation(n), 'ZG-Inbox-' || n, 2500, 'order_Inbox' || n, n <> 4
from generate_series(1, 9) n;

set local role authenticated;
select throws_ok($$select pg_temp.enqueue_fixture(1)$$, '42501',
  'permission denied for function enqueue_staging_razorpay_capture_v1', 'Authenticated buyer cannot enqueue financial evidence');
reset role;
set local role service_role;
select is(pg_temp.enqueue_fixture(99), 'unmatched', 'Unbound account-wide event is ignored');
select is(pg_temp.enqueue_fixture(3), 'unmatched', 'Another hub payment is ignored');
select is(pg_temp.enqueue_fixture(4), 'unmatched', 'Live payment is ignored');
select throws_ok($$select pg_temp.enqueue_fixture(1, null, 3000)$$,
  'P0001', 'payment_mismatch', 'Wrong amount for the known binding is rejected');
select throws_ok($$select public.enqueue_staging_razorpay_capture_v1('order_Inbox1', 'pay_Inbox1', 2500, 'USD')$$,
  'P0001', 'payment_mismatch', 'Wrong currency is rejected');
select throws_ok($$select pg_temp.enqueue_fixture(1, 'unrecognized')$$,
  'P0001', 'payment_mismatch', 'Invalid provider identifier is rejected');
select is(pg_temp.enqueue_fixture(1), 'queued', 'Authentic bound Test Mode evidence is queued');
select is(pg_temp.enqueue_fixture(1), 'queued', 'Exact repeat is acknowledged against the existing durable inbox');
select throws_ok($$select pg_temp.enqueue_fixture(2, 'pay_Inbox1')$$,
  'P0001', 'payment_mismatch', 'An already queued provider payment cannot be assigned to another binding');
reset role;

select is((select count(*) from zooget_private.staging_razorpay_webhook_inbox), 1::bigint,
  'Unmatched, invalid and duplicate inputs create no extra inbox rows');
select is((select jsonb_agg(q.message order by q.msg_id) from pgmq.q_zooget_staging_razorpay_capture q), (
  select jsonb_build_array(jsonb_build_object('inbox_id', i.inbox_id))
  from zooget_private.staging_razorpay_webhook_inbox i where i.provider_payment_id = 'pay_Inbox1'
), 'The queue contains exactly one opaque inbox pointer');
select ok(not exists (select 1 from pgmq.q_zooget_staging_razorpay_capture q where q.headers is not null),
  'The queue does not retain provider headers');
select is((select count(*) from zooget_private.checkout_captures), 0::bigint, 'Ingestion does not mutate the capture ledger');

select is(zooget_private.process_staging_razorpay_webhook_queue_v1(1),
  '{"claimed":1,"acknowledged":1,"refund_required":0,"retry_scheduled":0,"needs_review":0,"discarded":0}'::jsonb,
  'Worker applies and archives one queued capture');
select ok((select i.state = 'acknowledged' and i.attempt_count = 1 and i.last_attempt_at is not null
    and i.next_attempt_at is null and i.finalized_at is not null and i.last_error is null
    from zooget_private.staging_razorpay_webhook_inbox i where i.provider_payment_id = 'pay_Inbox1')
  and (select count(*) = 1 from pgmq.a_zooget_staging_razorpay_capture)
  and not exists (select 1 from pgmq.q_zooget_staging_razorpay_capture), 'The terminal inbox and queue archive agree');
select ok((select count(*) = 1 from zooget_private.checkout_orders o where o.reservation_id = pg_temp.inbox_reservation(1))
  and pg_temp.inbox_stock() = 19 and pg_temp.inbox_stock('inbox-other-hub') = 20,
  'Canonical capture creates one order and consumes one unit in its own hub');

set local role service_role;
select is(pg_temp.enqueue_fixture(1), 'acknowledged', 'Confirmed resend has no new queue work');
select is(pg_temp.enqueue_fixture(2), 'queued', 'A released hold can still receive a paid capture');
select is((select status from public.record_staging_razorpay_capture_v1('order_Inbox7','pay_Inbox7',2500,'INR')),
  'confirmed', 'Client capture may settle an order before the webhook');
select is(pg_temp.enqueue_fixture(7), 'acknowledged', 'Previously settled client capture is acknowledged without queueing');
select is((select status from public.record_staging_razorpay_capture_v1('order_Inbox8','pay_Inbox8',2500,'INR')),
  'refund_required', 'Existing capture for a released hold has a durable review disposition');
select is(pg_temp.enqueue_fixture(8), 'refund_required', 'Existing refund-review receipt is materialized without queueing');
select throws_ok($$select pg_temp.enqueue_fixture(9, 'pay_Inbox7')$$,
  'P0001', 'payment_mismatch', 'An already captured payment cannot be associated with a different record');
reset role;

select is((select count(*) from zooget_private.staging_razorpay_webhook_inbox i
  where i.provider_payment_id in ('pay_Inbox7','pay_Inbox8') and i.queue_message_id is null and i.attempt_count = 0),
  2::bigint, 'Directly settled captures retain terminal inbox evidence without fabricating an attempt');
select is(zooget_private.process_staging_razorpay_webhook_queue_v1(),
  '{"claimed":1,"acknowledged":0,"refund_required":1,"retry_scheduled":0,"needs_review":0,"discarded":0}'::jsonb,
  'The original checkout rules send a late capture to refund review');
select ok((select state = 'refund_required' from zooget_private.staging_razorpay_webhook_inbox where provider_payment_id = 'pay_Inbox2')
  and not exists (select 1 from zooget_private.checkout_orders where reservation_id = pg_temp.inbox_reservation(2))
  and pg_temp.inbox_stock() = 18, 'Late capture creates no order or stock deduction');

create temporary table inbox_test_faults (reservation_id uuid primary key);
insert into inbox_test_faults values (pg_temp.inbox_reservation(5)), (pg_temp.inbox_reservation(6));
create function pg_temp.interrupt_inbox_capture()
returns trigger language plpgsql as $$
begin
  if exists (select 1 from inbox_test_faults f where f.reservation_id = new.reservation_id) then
    raise serialization_failure using message = 'Synthetic temporary dependency detail';
  end if;
  return new;
end;
$$;
create trigger inbox_test_fault before insert on zooget_private.checkout_orders
for each row execute function pg_temp.interrupt_inbox_capture();

set local role service_role;
select is(pg_temp.enqueue_fixture(5), 'queued', 'Recoverable delivery has a durable receipt before apply');
select is(pg_temp.enqueue_fixture(6), 'queued', 'Exhausted delivery also starts with one durable receipt');
select is(pg_temp.enqueue_fixture(9), 'queued', 'Client can race a separate queued capture');
select is((select status from public.record_staging_razorpay_capture_v1('order_Inbox9','pay_Inbox9',2500,'INR')),
  'confirmed', 'Client records the capture after enqueuing and before worker apply');
select is(pg_temp.enqueue_fixture(9), 'acknowledged', 'Resend sees matching client evidence without duplicating queue work');
reset role;

select is(zooget_private.process_staging_razorpay_webhook_queue_v1(),
  '{"claimed":3,"acknowledged":1,"refund_required":0,"retry_scheduled":2,"needs_review":0,"discarded":0}'::jsonb,
  'Worker replays the settled receipt and retries two failing receipts without aborting the batch');
select ok((select count(*) = 2 from zooget_private.staging_razorpay_webhook_inbox i
    join pgmq.q_zooget_staging_razorpay_capture q on q.msg_id = i.queue_message_id
    where i.provider_payment_id in ('pay_Inbox5','pay_Inbox6') and i.state = 'queued'
      and i.last_error = 'temporary_failure' and i.attempt_count = 1 and i.next_attempt_at = q.vt and q.vt > clock_timestamp())
  and not exists (select 1 from zooget_private.checkout_captures where provider_payment_id in ('pay_Inbox5','pay_Inbox6'))
  and pg_temp.inbox_stock() = 17, 'Failed work keeps only bounded retry metadata and rolls back capture and stock');
select is((zooget_private.process_staging_razorpay_webhook_queue_v1()->>'claimed')::integer, 0,
  'Failed messages are invisible until due');

delete from inbox_test_faults where reservation_id = pg_temp.inbox_reservation(5);
do $$
begin
  perform m.msg_id from zooget_private.staging_razorpay_webhook_inbox i
  cross join lateral pgmq.set_vt('zooget_staging_razorpay_capture', i.queue_message_id, 0) m
  where i.provider_payment_id = 'pay_Inbox5';
end;
$$;
select is((zooget_private.process_staging_razorpay_webhook_queue_v1()->>'acknowledged')::integer, 1,
  'Due retry processes the original durable message after recovery');
select ok((select state = 'acknowledged' and attempt_count = 2 and last_error is null
    from zooget_private.staging_razorpay_webhook_inbox where provider_payment_id = 'pay_Inbox5')
  and pg_temp.inbox_stock() = 16, 'Successful retry settles and deducts stock exactly once');

do $$
declare v_attempt integer;
begin
  for v_attempt in 2..5 loop
    perform m.msg_id from zooget_private.staging_razorpay_webhook_inbox i
    cross join lateral pgmq.set_vt('zooget_staging_razorpay_capture', i.queue_message_id, 0) m
    where i.provider_payment_id = 'pay_Inbox6';
    perform zooget_private.process_staging_razorpay_webhook_queue_v1();
  end loop;
end;
$$;

select ok((select i.state = 'needs_review' and i.attempt_count = 5 and i.last_error = 'retry_exhausted'
    and i.next_attempt_at is null and i.finalized_at is not null and q.read_ct = 5
    from zooget_private.staging_razorpay_webhook_inbox i
    join pgmq.a_zooget_staging_razorpay_capture q on q.msg_id = i.queue_message_id
    where i.provider_payment_id = 'pay_Inbox6')
  and not exists (select 1 from zooget_private.checkout_captures where provider_payment_id = 'pay_Inbox6'),
  'Retry cap archives durable terminal review without any partial capture state');
set local role service_role;
select is(pg_temp.enqueue_fixture(6), 'needs_review', 'Provider resend preserves terminal review instead of resetting retries');
reset role;
select is((select count(*) from pgmq.q_zooget_staging_razorpay_capture), 0::bigint, 'No work remains after processing and review');
select is((select count(*) from pgmq.a_zooget_staging_razorpay_capture), 5::bigint,
  'Archive has exactly one pointer for every admitted queue message');

select * from finish();
rollback;
