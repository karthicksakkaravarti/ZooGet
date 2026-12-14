begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
set local timezone = 'UTC';

select plan(32);

create function pg_temp.delivery_deadline_user(p_n integer)
returns uuid language sql immutable as $$
  select ('1e000000-0000-4000-8000-' || lpad(p_n::text, 12, '0'))::uuid;
$$;

create function pg_temp.delivery_deadline_order(p_n integer)
returns uuid language sql immutable as $$
  select (lpad(to_hex(p_n), 8, '0') || '-dead-4000-8000-0000000000ff')::uuid;
$$;

create function pg_temp.delivery_deadline_reservation(p_n integer)
returns uuid language sql immutable as $$
  select ('2e000000-0000-4000-8000-' || lpad(p_n::text, 12, '0'))::uuid;
$$;

insert into auth.users (id)
select pg_temp.delivery_deadline_user(n) from generate_series(1, 6) n;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('delivery-deadline-other-hub', 'ramanathapuram', 'Other hub', 'மற்றவை');

insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name)
values
  ('ramanathapuram-city-center', pg_temp.delivery_deadline_user(1), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.delivery_deadline_user(2), 'admin', false, null),
  ('ramanathapuram-city-center', pg_temp.delivery_deadline_user(3), 'dispatcher', true, null),
  ('delivery-deadline-other-hub', pg_temp.delivery_deadline_user(4), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.delivery_deadline_user(6), 'rider', true, 'Synthetic deadline rider');

create temporary table delivery_deadline_fixtures as
with day_boundary as (select '2022-03-12 18:30:00+00'::timestamptz as starts_at),
cases (n, rail, order_status, accepted_offset, payment_lead, capture_offset, audit_offset, capture_kind) as (
  values
    (1, 'test', 'delivered', interval '0 min', interval '10 min', interval '-2 min', interval '15 min', 'confirmed'),
    (2, 'test', 'delivered', interval '1 hour', interval '10 min', interval '-1 min', interval '19 min 0.000001 seconds', 'confirmed'),
    (3, 'test', 'delivered', interval '75 min', interval '10 min', interval '-1 min', interval '15 min', 'confirmed'),
    (4, 'sandbox', 'delivered', interval '100 min', interval '5 min', interval '0 min', interval '20 min', 'confirmed'),
    (5, 'test', 'picking', interval '110 min', interval '5 min', interval '0 min', null, 'confirmed'),
    (6, 'test', 'cancelled', interval '2 hours', interval '5 min', interval '0 min', null, 'confirmed'),
    (7, 'sandbox', 'delivered', interval '130 min', interval '5 min', interval '0 min', interval '5 min', 'confirmed'),
    (8, 'test', 'delivered', interval '140 min', interval '5 min', interval '0 min', interval '-1 second', 'confirmed'),
    (9, 'test', 'delivered', interval '150 min', interval '5 min', interval '0 min', interval '5 min', 'confirmed'),
    (10, 'legacy', 'confirmed', interval '160 min', interval '5 min', interval '0 min', null, 'confirmed'),
    (11, 'test', 'confirmed', interval '170 min', interval '5 min', interval '0 min', null, 'wrong_amount'),
    (12, 'test', 'confirmed', interval '180 min', interval '5 min', interval '1 second', null, 'confirmed'),
    (13, 'other_hub', 'confirmed', interval '190 min', interval '5 min', interval '0 min', null, 'confirmed'),
    (14, 'sandbox', 'delivered', interval '24 hours' - interval '1 microsecond', interval '5 min', interval '0 min', interval '19 min', 'confirmed'),
    (15, 'test', 'delivered', interval '24 hours', interval '5 min', interval '-5 min', interval '12 min', 'confirmed'),
    (16, 'test', 'delivered', interval '-1 microsecond', interval '5 min', interval '0 min', interval '5 min', 'confirmed'),
    (17, 'test', 'confirmed', interval '-2 days', interval '5 min', interval '0 min', null, 'confirmed'),
    (19, 'sandbox', 'delivered', interval '200 min', interval '5 min', interval '0 min', interval '21 min', 'confirmed'),
    (20, 'test', 'confirmed', interval '210 min', interval '5 min', interval '0 min', null, 'missing'),
    (21, 'test', 'confirmed', interval '220 min', interval '5 min', interval '0 min', null, 'refund_required'),
    (22, 'test', 'confirmed', interval '230 min', interval '5 min', interval '-6 min', null, 'confirmed')
  union all
  select n, 'test', 'confirmed', interval '-1 day' + n * interval '1 min', interval '5 min',
    interval '0 min', null::interval, 'confirmed'
  from generate_series(30, 41) n
), dated as (
  select cases.*, starts_at + accepted_offset as accepted_at from cases cross join day_boundary
  union all
  select 18, 'test', 'out_for_delivery', interval '0 min', interval '1 min', interval '0 min',
    null::interval, 'confirmed', now()
)
select dated.*,
  case when rail = 'other_hub' then 'delivery-deadline-other-hub' else 'ramanathapuram-city-center' end as hub,
  pg_temp.delivery_deadline_order(n) as order_id,
  pg_temp.delivery_deadline_reservation(n) as reservation_id,
  case when rail = 'sandbox' then 'sandbox_order_' || replace(pg_temp.delivery_deadline_reservation(n)::text, '-', '')
    else 'order_Deadline' || n end as provider_order,
  case when rail = 'sandbox' then 'sandbox_payment_' || replace(pg_temp.delivery_deadline_reservation(n)::text, '-', '')
    else 'pay_Deadline' || n end as provider_payment
from dated;

insert into zooget_private.checkout_reservations
  (id, user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at, released_at)
select reservation_id, pg_temp.delivery_deadline_user(5), hub, gen_random_uuid(), 9.5, 78.5, 2500, '[]',
  accepted_at - interval '30 minutes', accepted_at - interval '20 minutes', accepted_at - interval '25 minutes'
from delivery_deadline_fixtures;

insert into zooget_private.checkout_payments
  (reservation_id, receipt, amount_paise, currency, provider_order_id, razorpay_test, created_at)
select reservation_id, 'ZG-DeliveryDeadline-' || n, 2500, 'INR', provider_order,
  rail in ('test', 'other_hub'), accepted_at - payment_lead
from delivery_deadline_fixtures;

insert into zooget_private.checkout_orders
  (id, reservation_id, hub_slug, subtotal_paise, items, created_at, status, rider_id, fulfillment_updated_at)
select order_id, reservation_id, hub, 2500, '[]', accepted_at, order_status,
  case when order_status in ('out_for_delivery', 'delivered') then pg_temp.delivery_deadline_user(6) end,
  case when order_status = 'delivered' then accepted_at + coalesce(audit_offset, interval '2 min') else accepted_at end
from delivery_deadline_fixtures;

-- Inbox receipt 1 is before IST midnight but its order is accepted in the selected cohort. Receipt
-- 3 has a mismatched amount and would push a delivered order past deadline if used.
insert into zooget_private.staging_razorpay_webhook_inbox
  (provider_payment_id,provider_order_id,reservation_id,hub_slug,amount_paise,currency,state,received_at,finalized_at)
select provider_payment, provider_order, reservation_id, hub,
  case when n = 3 then 2400 else 2500 end, 'INR', 'acknowledged',
  accepted_at - case when n = 1 then interval '5 min' else interval '8 min' end, accepted_at
from delivery_deadline_fixtures where n in (1, 3);

insert into zooget_private.checkout_captures
  (provider_payment_id,reservation_id,amount_paise,currency,disposition,received_at)
select provider_payment,reservation_id,case when capture_kind='wrong_amount' then 2499 else 2500 end, 'INR',
  case when capture_kind='refund_required' then 'refund_required' else 'confirmed' end, accepted_at + capture_offset
from delivery_deadline_fixtures where capture_kind <> 'missing';

insert into zooget_private.order_fulfillment_requests
  (order_id,actor_id,request_id,action,result_status,result_updated_at,result_rider_id,error_code)
select order_id, pg_temp.delivery_deadline_user(6), gen_random_uuid(), 'deliver', 'delivered',
  accepted_at + audit_offset, pg_temp.delivery_deadline_user(6), case when n = 7 then 'pin_invalid' end
from delivery_deadline_fixtures where audit_offset is not null;

insert into zooget_private.order_fulfillment_requests
  (order_id,actor_id,request_id,action,result_status,result_updated_at,result_rider_id)
select order_id, pg_temp.delivery_deadline_user(6), gen_random_uuid(), 'deliver', 'delivered',
  accepted_at + interval '6 min', pg_temp.delivery_deadline_user(6)
from delivery_deadline_fixtures where n = 9;

select ok(has_function_privilege('authenticated', 'public.hub_delivery_deadlines_v1(text,date)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hub_delivery_deadlines_v1(text,date)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.hub_delivery_deadlines_v1(text,date)', 'EXECUTE')
  and not has_table_privilege('authenticated', 'zooget_private.staging_delivery_deadlines', 'SELECT'),
  'Only authenticated users call the guarded RPC and deadline rows remain private');

select is((select mode from zooget_private.staging_delivery_deadlines where order_id=pg_temp.delivery_deadline_order(1)),
  'razorpay_test', 'A matched Razorpay Test Mode payment receives a separate deadline');
select is((select receipt_source from zooget_private.staging_delivery_deadlines where order_id=pg_temp.delivery_deadline_order(1)),
  'webhook_inbox', 'The earlier valid signed inbox timestamp starts the deadline');
select is((select started_at from zooget_private.staging_delivery_deadlines where order_id=pg_temp.delivery_deadline_order(1)),
  '2022-03-12 18:25:00+00'::timestamptz, 'Signed receipt time is preserved even before the acceptance date');
select is((select deadline_at from zooget_private.staging_delivery_deadlines where order_id=pg_temp.delivery_deadline_order(1)),
  '2022-03-12 18:45:00+00'::timestamptz, 'The deadline is exactly twenty minutes after the receipt');
select is((select receipt_source from zooget_private.staging_delivery_deadlines where order_id=pg_temp.delivery_deadline_order(3)),
  'capture', 'A mismatched signed inbox amount cannot become the deadline anchor');
select is((select receipt_source from zooget_private.staging_delivery_deadlines where order_id=pg_temp.delivery_deadline_order(4)),
  'capture', 'The local no-charge rail uses its accepted capture timestamp');

select is((select count(*) from zooget_private.staging_delivery_deadlines
  where order_id in (select order_id from delivery_deadline_fixtures f where n in (10,11,12,13,20,21,22))),
  0::bigint, 'Legacy, absent, mismatched, nonconfirmed, mistimed and other-hub evidence gets no deadline');

select is(public.enqueue_staging_razorpay_capture_v1('order_Deadline1','pay_Deadline1',2500,'INR'),
  'acknowledged', 'Replayed provider evidence acknowledges the original accepted capture');
select is((select deadline_at from zooget_private.staging_delivery_deadlines where order_id=pg_temp.delivery_deadline_order(1)),
  '2022-03-12 18:45:00+00'::timestamptz, 'Provider replay cannot reset the original deadline');
select is((select count(*) from zooget_private.staging_delivery_deadlines where order_id=pg_temp.delivery_deadline_order(1)),
  1::bigint, 'Provider replay cannot add a second deadline row');

create function pg_temp.delivery_deadline_report(p_date date default '2022-03-13')
returns jsonb language sql as $$
  select public.hub_delivery_deadlines_v1('ramanathapuram-city-center', p_date);
$$;

set local role anon;
select throws_ok($$select pg_temp.delivery_deadline_report()$$,
  '42501', 'permission denied for function hub_delivery_deadlines_v1', 'Anonymous callers cannot inspect deadline metrics');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000005';
select throws_ok($$select pg_temp.delivery_deadline_report()$$, 'P0001', 'forbidden',
  'Customer cannot inspect administrator metrics');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000006';
select throws_ok($$select pg_temp.delivery_deadline_report()$$, 'P0001', 'forbidden',
  'Delivery partner cannot inspect administrator metrics');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000003';
select throws_ok($$select pg_temp.delivery_deadline_report()$$, 'P0001', 'forbidden',
  'Dispatcher cannot inspect administrator metrics');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000002';
select throws_ok($$select pg_temp.delivery_deadline_report()$$, 'P0001', 'forbidden',
  'Inactive admin cannot inspect administrator metrics');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000004';
select throws_ok($$select pg_temp.delivery_deadline_report('infinity')$$, 'P0001', 'forbidden',
  'Authorization precedes date validation for another-hub admin');

set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000001';
select throws_ok($$select public.hub_delivery_deadlines_v1('delivery-deadline-other-hub','2022-03-13')$$,
  'P0001', 'forbidden', 'City-center admin cannot request another hub');
select throws_ok($$select pg_temp.delivery_deadline_report('infinity')$$,
  'P0001', 'invalid_request', 'A date must be finite');
select throws_ok($$select pg_temp.delivery_deadline_report((now() at time zone 'Asia/Kolkata')::date + 1)$$,
  'P0001', 'invalid_request', 'A future IST date cannot be requested');
select is((pg_temp.delivery_deadline_report(null)->>'service_date')::date,
  (now() at time zone 'Asia/Kolkata')::date, 'Omitted service date defaults to today in IST');
select is(pg_temp.delivery_deadline_report()->>'deadline_minutes', '20', 'The report states the twenty-minute target');

select is(pg_temp.delivery_deadline_report()->'samples', '[
  {"mode":"razorpay_test","accepted":7,"on_time":2,"late":1,"cancelled":1,"open_overdue":1,"open_within_window":0,"unverified":2},
  {"mode":"sandbox","accepted":4,"on_time":2,"late":1,"cancelled":0,"open_overdue":0,"open_within_window":0,"unverified":1}
]'::jsonb, 'Separate acceptance-date cohorts distinguish on-time, late, cancelled and unverified deliveries');
select is(pg_temp.delivery_deadline_report()->>'unmeasured_accepted', '6',
  'Accepted orders lacking valid timing remain visible as unmeasured rather than successes');
select is(pg_temp.delivery_deadline_report('2022-03-14') #>> '{samples,0,on_time}', '1',
  'The first instant of the next IST acceptance date belongs only to the next cohort even with an earlier capture');
select is(pg_temp.delivery_deadline_report('2022-03-12') #>> '{samples,0,on_time}', '1',
  'A microsecond before IST midnight belongs to the previous acceptance date');
select is(pg_temp.delivery_deadline_report(null) #>> '{samples,0,open_within_window}', '1',
  'A pending delivery with a future deadline stays inside the window');

select is(pg_temp.delivery_deadline_report() #>> '{overdue,count}', '14',
  'Overdue totals include active orders across all acceptance dates');
select is(jsonb_array_length(pg_temp.delivery_deadline_report() #> '{overdue,orders}'), 10,
  'Overdue preview stays bounded to ten rows');
select is(pg_temp.delivery_deadline_report() #>> '{overdue,orders,0,order_reference}', '00000011',
  'The earliest outstanding deadline appears first using the display reference');
select is((pg_temp.delivery_deadline_report() #>> '{overdue,oldest_deadline_at}')::timestamptz,
  '2022-03-10 18:50:00+00'::timestamptz, 'Global backlog preserves the earliest deadline across cohorts');
select ok((select bool_and(
  (select array_agg(key order by key) from jsonb_object_keys(item) key)
     = array['deadline_at','mode','order_reference','status']
  and item->>'order_reference' ~ '^[0-9A-F]{8}$')
  from jsonb_array_elements(pg_temp.delivery_deadline_report() #> '{overdue,orders}') item),
  'Only aggregate metrics and minimal overdue work references leave the RPC');

reset role;
select * from finish();
rollback;
