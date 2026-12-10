begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(30);

select ok(
  (select bool_and(has_function_privilege('service_role', f.signature, 'EXECUTE')
    and not has_function_privilege('authenticated', f.signature, 'EXECUTE')
    and not has_function_privilege('anon', f.signature, 'EXECUTE'))
   from (values
      ('public.prepare_checkout_payment_v1(uuid,uuid)'),
      ('public.get_checkout_payment_v1(uuid,uuid)'),
      ('public.bind_checkout_payment_v1(uuid,uuid,text,bigint,text)'),
      ('public.record_checkout_capture_v1(text,text,bigint,text)')
   ) as f(signature))
  and has_function_privilege('authenticated', 'public.customer_orders_v1()', 'EXECUTE')
  and not has_function_privilege('anon', 'public.customer_orders_v1()', 'EXECUTE'),
  'Only the service role can write the payment ledger and only a signed-in client can query its orders'
);
select ok(
  not has_schema_privilege('authenticated', 'zooget_private', 'USAGE')
  and (select count(*) = 3 from pg_class where relnamespace = 'zooget_private'::regnamespace
    and relname in ('checkout_payments', 'checkout_captures', 'checkout_orders') and relrowsecurity),
  'The three ledger and order tables are private and have row-level security enabled'
);

update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values
  ('20000000-0000-4000-8000-000000000001', 'payment-test-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true),
  ('20000000-0000-4000-8000-000000000002', 'payment-test-dal', 'Dal', 'பருப்பு', '1 kg', 'pantry', true),
  ('20000000-0000-4000-8000-000000000003', 'payment-test-minimum', 'Small', 'சிறியது', '1 g', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values
  ('ramanathapuram-city-center', '20000000-0000-4000-8000-000000000001', 4500, 8, true),
  ('ramanathapuram-city-center', '20000000-0000-4000-8000-000000000002', 1350, 1, true),
  ('ramanathapuram-city-center', '20000000-0000-4000-8000-000000000003', 99, 1, true);

create temporary table payment_cases (
  label text primary key,
  user_id uuid not null,
  reservation_id uuid not null
);
create temporary table payment_results (label text primary key, result jsonb not null);

create function pg_temp.payment_test_reserve(p_user uuid, p_product uuid, p_quantity integer)
returns uuid
language plpgsql
as $$
declare
  v_reservation_id uuid;
begin
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  select r.reservation_id into strict v_reservation_id
  from public.reserve_checkout_v1(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', p_product, 'quantity', p_quantity)), gen_random_uuid()) as r;
  return v_reservation_id;
end;
$$;

insert into auth.users (id) values
  ('10000000-0000-4000-8000-000000000001'), ('10000000-0000-4000-8000-000000000002'),
  ('10000000-0000-4000-8000-000000000003'), ('10000000-0000-4000-8000-000000000004'),
  ('10000000-0000-4000-8000-000000000005'), ('10000000-0000-4000-8000-000000000006');

insert into payment_cases (label, user_id, reservation_id)
select f.label, f.user_id, pg_temp.payment_test_reserve(f.user_id, f.product_id, f.quantity)
from (values
  ('confirm', '10000000-0000-4000-8000-000000000001'::uuid, '20000000-0000-4000-8000-000000000001'::uuid, 2),
  ('short', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000002', 1),
  ('expired', '10000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000001', 1),
  ('released', '10000000-0000-4000-8000-000000000004', '20000000-0000-4000-8000-000000000001', 1),
  ('minimum', '10000000-0000-4000-8000-000000000005', '20000000-0000-4000-8000-000000000003', 1),
  ('deleted', '10000000-0000-4000-8000-000000000006', '20000000-0000-4000-8000-000000000001', 1)
) as f(label, user_id, product_id, quantity);

select is_empty(
  $$select p.* from payment_cases f cross join lateral
    public.prepare_checkout_payment_v1('10000000-0000-4000-8000-000000000002', f.reservation_id) p where f.label = 'confirm'$$,
  'Preparing another customer’s reservation returns no results'
);
select is_empty(
  $$select p.* from payment_cases f cross join lateral
    public.get_checkout_payment_v1(f.user_id, f.reservation_id) p where f.label = 'confirm'$$,
  'An unprepared reservation has no payment attempt'
);

grant select on payment_cases to service_role;
grant insert on payment_results to service_role, authenticated;
set local role service_role;
insert into payment_results (label, result)
select f.label, to_jsonb(p) from payment_cases f cross join lateral
  public.prepare_checkout_payment_v1(f.user_id, f.reservation_id) p where f.label <> 'minimum';
reset role;

select ok(
  (select result->>'status' = 'pending'
    and (result->>'amount_paise')::bigint = 9000
    and char_length(result->>'receipt') <= 40
    and result->>'provider_order_id' is null
    from payment_results where label = 'confirm'),
  'Prepare uses the reservation snapshot and a stable receipt within the gateway limit'
);
select is(
  (select to_jsonb(p) from payment_cases f cross join lateral
    public.prepare_checkout_payment_v1(f.user_id, f.reservation_id) p where f.label = 'confirm'),
  (select result from payment_results where label = 'confirm'),
  'Retrying preparation returns the original ledger entry'
);
select is_empty(
  $$select p.* from payment_cases f cross join lateral
    public.get_checkout_payment_v1('10000000-0000-4000-8000-000000000002', f.reservation_id) p where f.label = 'confirm'$$,
  'Reading another customer’s payment returns no results'
);
select throws_ok(
  $$select p.* from payment_cases f cross join lateral
    public.prepare_checkout_payment_v1(f.user_id, f.reservation_id) p where f.label = 'minimum'$$,
  'P0001', 'payment_amount_below_minimum', 'The gateway minimum is enforced before preparation'
);
select throws_ok(
  $$select p.* from payment_cases f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, 'order_confirm', 8999, 'INR') p where f.label = 'confirm'$$,
  'P0001', 'payment_mismatch', 'Binding a provider order with a mismatched amount fails'
);
select throws_ok(
  $$select p.* from payment_cases f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, 'order_confirm', 9000, 'USD') p where f.label = 'confirm'$$,
  'P0001', 'payment_mismatch', 'Binding a provider order with a mismatched currency fails'
);
select throws_ok(
  $$select p.* from payment_cases f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, '', 9000, 'INR') p where f.label = 'confirm'$$,
  'P0001', 'invalid_provider_id', 'Provider identifiers must have a valid shape'
);
select is(
  (select p.provider_order_id from payment_cases f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, 'order_confirm', 9000, 'INR') p where f.label = 'confirm'),
  'order_confirm', 'A matching provider order binds to the prepared payment'
);
select throws_ok(
  $$select p.* from payment_cases f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, 'order_replacement', 9000, 'INR') p where f.label = 'confirm'$$,
  'P0001', 'payment_conflict', 'A previously bound provider order cannot be replaced'
);
select throws_ok(
  $$select p.* from payment_cases f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, 'order_confirm', 1350, 'INR') p where f.label = 'short'$$,
  'P0001', 'payment_conflict', 'A provider order cannot bind to two payment attempts'
);
select is_empty(
  $$select * from public.record_checkout_capture_v1('order_unbound', 'pay_unbound', 9000, 'INR')$$,
  'A capture for an unbound provider order returns no results'
);
select throws_ok(
  $$select * from public.record_checkout_capture_v1('order_confirm', 'pay_mismatch', 8999, 'INR')$$,
  'P0001', 'payment_mismatch', 'A capture with mismatched payment details is rejected'
);

update zooget_private.hub_catalog set price_paise = 5000
where product_id = '20000000-0000-4000-8000-000000000001';
update zooget_private.products set name_en = 'Renamed rice'
where id = '20000000-0000-4000-8000-000000000001';

set local role service_role;
insert into payment_results (label, result)
select 'captured', to_jsonb(p) from public.record_checkout_capture_v1('order_confirm', 'pay_confirm', 9000, 'INR') p;
reset role;

select ok(
  (select result->>'status' = 'confirmed' and result->>'order_id' is not null from payment_results where label = 'captured')
  and (select count(*) = 1 from zooget_private.checkout_orders),
  'The first valid capture creates one confirmed order'
);
select ok(
  (select available_units = 6 from zooget_private.hub_catalog where product_id = '20000000-0000-4000-8000-000000000001')
  and (select r.released_at is not null from zooget_private.checkout_reservations r join payment_cases f
    on f.reservation_id = r.id where f.label = 'confirm'),
  'Confirmation consumes the reserved units and closes the hold atomically'
);
select is(
  (select to_jsonb(p) from public.record_checkout_capture_v1('order_confirm', 'pay_confirm', 9000, 'INR') p),
  (select result from payment_results where label = 'captured'),
  'Replaying a capture returns the original order'
);
select ok(
  (select p.status = 'refund_required' and p.order_id is null
   from public.record_checkout_capture_v1('order_confirm', 'pay_extra', 9000, 'INR') p),
  'Another capture on the same provider order has a separate refund disposition'
);
select ok(
  (select available_units = 6 from zooget_private.hub_catalog where product_id = '20000000-0000-4000-8000-000000000001')
  and (select count(*) = 1 from zooget_private.checkout_orders)
  and (select p.status = 'confirmed' from payment_cases f cross join lateral
    public.get_checkout_payment_v1(f.user_id, f.reservation_id) p where f.label = 'confirm'),
  'Replay and extra captures preserve the original order, payment status, and stock count'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000001';
set local role authenticated;
insert into payment_results (label, result)
select 'customer_order', to_jsonb(o) from public.customer_orders_v1() o;
reset role;

select ok(
  (select result->>'status' = 'confirmed'
    and result->>'subtotal_paise' = '9000'
    and result->'items'->0->>'name_en' = 'Rice'
    and result->'items'->0->>'unit_price_paise' = '4500'
   from payment_results where label = 'customer_order'),
  'Customer history reads the confirmed price and product snapshot after catalog edits'
);
set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000002';
select is_empty($$select * from public.customer_orders_v1()$$, 'Another customer cannot view the confirmed order');

update zooget_private.checkout_reservations as r
set created_at = clock_timestamp() - interval '20 minutes', expires_at = clock_timestamp() - interval '10 minutes'
from payment_cases f where r.id = f.reservation_id and f.label = 'expired';
select throws_ok(
  $$select p.* from payment_cases f cross join lateral
    public.prepare_checkout_payment_v1(f.user_id, f.reservation_id) p where f.label = 'expired'$$,
  'P0001', 'reservation_expired', 'An expired pending checkout cannot open a new payment session'
);

insert into payment_results (label, result)
select 'bound_' || f.label, to_jsonb(p)
from payment_cases f cross join lateral public.bind_checkout_payment_v1(
  f.user_id, f.reservation_id, 'order_' || f.label, (case when f.label = 'short' then 1350 else 4500 end)::bigint, 'INR'
) p where f.label in ('short', 'expired', 'released', 'deleted');

select throws_ok(
  $$select * from public.record_checkout_capture_v1('order_expired', 'pay_confirm', 4500, 'INR')$$,
  'P0001', 'payment_conflict', 'A captured provider payment identifier cannot be reused on another order'
);
select ok(
  (select p.status = 'refund_required' and p.order_id is null
   from public.record_checkout_capture_v1('order_expired', 'pay_expired', 4500, 'INR') p),
  'A verified late capture is recorded for refund after recovering the provider-order binding'
);

update zooget_private.hub_catalog set available_units = 0
where product_id = '20000000-0000-4000-8000-000000000002';
select ok(
  (select p.status = 'refund_required' and p.order_id is null
   from public.record_checkout_capture_v1('order_short', 'pay_short', 1350, 'INR') p),
  'A verified capture after an inventory shortage is recorded for refund without an order'
);

set local request.jwt.claim.sub = '10000000-0000-4000-8000-000000000004';
do $$
begin
  perform public.release_checkout_v1(f.reservation_id) from payment_cases f where f.label = 'released';
end;
$$;
select ok(
  (select p.status = 'refund_required' and p.order_id is null
   from public.record_checkout_capture_v1('order_released', 'pay_released', 4500, 'INR') p),
  'A capture after a customer releases the hold is recorded for refund'
);

delete from auth.users where id = '10000000-0000-4000-8000-000000000006';
select ok(
  (select p.status = 'refund_required' and p.order_id is null
   from public.record_checkout_capture_v1('order_deleted', 'pay_deleted', 4500, 'INR') p),
  'Removing a customer’s transient hold retains enough payment evidence to handle a late capture'
);
select ok(
  (select count(*) = 1 from zooget_private.checkout_orders)
  and (select count(*) = 5 from zooget_private.checkout_captures where disposition = 'refund_required')
  and (select available_units = 6 from zooget_private.hub_catalog where product_id = '20000000-0000-4000-8000-000000000001'),
  'Refund-required captures preserve inventory and record no extra orders'
);

select * from finish();
rollback;
