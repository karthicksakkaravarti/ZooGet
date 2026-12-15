begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(25);

select ok((
  select bool_and(has_function_privilege('service_role', f.signature, 'EXECUTE')
    and not has_function_privilege('authenticated', f.signature, 'EXECUTE')
    and not has_function_privilege('anon', f.signature, 'EXECUTE'))
  from (values ('public.staging_razorpay_checkout_attempt_v1(uuid,uuid,boolean)'),
    ('public.record_staging_razorpay_capture_v1(text,text,bigint,text)')) as f(signature)
), 'Only the server can prepare, read, or settle a staged Razorpay payment');

with fixture_users as (
  insert into auth.users (id)
  select ('14000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid
  from generate_series(1, 6) as s(i)
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;

insert into zooget_private.staging_checkout_testers (user_id)
values ('14000000-0000-4000-8000-000000000001'), ('14000000-0000-4000-8000-000000000003'),
       ('14000000-0000-4000-8000-000000000004'), ('14000000-0000-4000-8000-000000000005');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', '14000000-0000-4000-8000-000000000006', 'dispatcher', true);

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('24000000-0000-4000-8000-000000000001', 'razorpay-test-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '24000000-0000-4000-8000-000000000001', 4500, 20, true);

create temporary table gateway_holds (label text primary key, user_id uuid not null, reservation_id uuid not null);
create temporary table gateway_results (label text primary key, result jsonb not null);
grant select on gateway_holds to service_role;
grant insert on gateway_results to service_role;

create function pg_temp.razorpay_hold(p_user_id uuid, p_quantity integer)
returns uuid
language plpgsql
as $$
declare
  v_reservation_id uuid;
begin
  perform set_config('request.jwt.claim.sub', p_user_id::text, true);
  select r.reservation_id into strict v_reservation_id
  from public.reserve_checkout_v1(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', '24000000-0000-4000-8000-000000000001',
      'quantity', p_quantity)), gen_random_uuid()) as r;
  return v_reservation_id;
end;
$$;

insert into gateway_holds
select f.label, f.user_id, pg_temp.razorpay_hold(f.user_id, f.quantity)
from (values
  ('ready', '14000000-0000-4000-8000-000000000001'::uuid, 2),
  ('unlisted', '14000000-0000-4000-8000-000000000002'::uuid, 1),
  ('simulated', '14000000-0000-4000-8000-000000000003'::uuid, 1),
  ('untagged', '14000000-0000-4000-8000-000000000004'::uuid, 1),
  ('late', '14000000-0000-4000-8000-000000000005'::uuid, 1)
) as f(label, user_id, quantity);

select throws_ok($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, true) p where f.label = 'unlisted'$$,
  'P0001', 'forbidden', 'A customer outside the pilot cannot prepare a staged Razorpay payment');
select throws_ok($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, false) p where f.label = 'unlisted'$$,
  'P0001', 'forbidden', 'A customer outside the pilot cannot read a staged Razorpay attempt');
select is_empty($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1('14000000-0000-4000-8000-000000000001', f.reservation_id, true) p
  where f.label = 'unlisted'$$, 'A tester cannot prepare another customer’s reservation');

update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
select throws_ok($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, true) p where f.label = 'ready'$$,
  'P0001', 'checkout_closed', 'Preparation respects the city-center checkout switch');
update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';

update zooget_private.service_zones set enabled = false where hub_slug = 'ramanathapuram-city-center';
select throws_ok($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, true) p where f.label = 'ready'$$,
  'P0001', 'outside_zone', 'Preparation respects the current city-center delivery footprint');
update zooget_private.service_zones set enabled = true where hub_slug = 'ramanathapuram-city-center';

set local role service_role;
insert into gateway_results
select 'prepared', to_jsonb(p) from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, true) p where f.label = 'ready';
reset role;

select ok((select (result->>'amount_paise')::bigint = 9000
  and result->>'status' = 'pending' and result->>'provider_order_id' is null
  from gateway_results where label = 'prepared'), 'Preparation uses the held subtotal');
select ok((select p.razorpay_test from zooget_private.checkout_payments p
  join gateway_holds f using (reservation_id) where f.label = 'ready'), 'The server records Razorpay test provenance');
select is((select to_jsonb(p) from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, true) p where f.label = 'ready'),
  (select result from gateway_results where label = 'prepared'), 'Preparation retries reuse the same staged attempt');
select is_empty($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1('14000000-0000-4000-8000-000000000003', f.reservation_id, false) p
  where f.label = 'ready'$$, 'A different tester cannot read the prepared attempt');

select throws_ok($$select p.* from gateway_holds f cross join lateral
  public.place_staging_test_order_v1(f.user_id, f.reservation_id) p where f.label = 'ready'$$,
  'P0001', 'payment_conflict', 'An existing staged Razorpay attempt cannot become a simulated order');

do $$
begin
  perform p.* from gateway_holds f cross join lateral public.place_staging_test_order_v1(f.user_id, f.reservation_id) p
  where f.label = 'simulated';
  perform p.* from gateway_holds f cross join lateral public.prepare_checkout_payment_v1(f.user_id, f.reservation_id) p
  where f.label = 'untagged';
  perform p.* from gateway_holds f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, 'order_UntaggedFixture', 4500, 'INR') p
  where f.label = 'untagged';
  perform p.* from gateway_holds f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, 'order_ReadyFixture', 9000, 'INR') p
  where f.label = 'ready';
end;
$$;

select throws_ok($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, true) p where f.label = 'simulated'$$,
  'P0001', 'payment_conflict', 'A simulated payment cannot be adopted by the Razorpay gateway');
select throws_ok($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, true) p where f.label = 'untagged'$$,
  'P0001', 'payment_conflict', 'An untagged gateway payment cannot be reclassified as a test payment');
select is_empty($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, false) p
  where f.label in ('simulated', 'untagged')$$, 'Status is limited to tagged Razorpay attempts');
select is_empty(
  $$select * from public.record_staging_razorpay_capture_v1('order_UntaggedFixture', 'pay_UntaggedFixture', 4500, 'INR')$$,
  'A staged capture cannot settle an untagged order'
);
select is_empty($$select * from zooget_private.checkout_captures where provider_payment_id = 'pay_UntaggedFixture'$$,
  'The untagged capture does not write a ledger entry');

update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
select is((select p.provider_order_id from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, false) p where f.label = 'ready'),
  'order_ReadyFixture', 'Closing checkout keeps a bound attempt readable for reconciliation');

delete from zooget_private.staging_checkout_testers where user_id = '14000000-0000-4000-8000-000000000001';
select throws_ok($$select p.* from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, false) p where f.label = 'ready'$$,
  'P0001', 'forbidden', 'Revocation also closes access to the tester’s payment status');

set local role service_role;
insert into gateway_results
select 'capture', to_jsonb(p)
from public.record_staging_razorpay_capture_v1('order_ReadyFixture', 'pay_ReadyFixture', 9000, 'INR') p;
reset role;
select ok((select result->>'status' = 'confirmed' and result->>'order_id' is not null
  from gateway_results where label = 'capture'), 'A bound capture settles even after tester revocation and checkout closure');
select is((select to_jsonb(p)
  from public.record_staging_razorpay_capture_v1('order_ReadyFixture', 'pay_ReadyFixture', 9000, 'INR') p),
  (select result from gateway_results where label = 'capture'), 'Replaying a staged capture returns the same order');

update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';
do $$
begin
  perform p.* from gateway_holds f cross join lateral
    public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, true) p where f.label = 'late';
  perform p.* from gateway_holds f cross join lateral
    public.bind_checkout_payment_v1(f.user_id, f.reservation_id, 'order_LateFixture', 4500, 'INR') p where f.label = 'late';
end;
$$;
update zooget_private.checkout_reservations
set created_at = clock_timestamp() - interval '1 hour', expires_at = clock_timestamp() - interval '1 minute'
where id = (select reservation_id from gateway_holds where label = 'late');
select is((select p.status from gateway_holds f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.user_id, f.reservation_id, false) p where f.label = 'late'),
  'pending', 'The owner can reconcile a tagged attempt after its hold expires');
select is((select p.status
  from public.record_staging_razorpay_capture_v1('order_LateFixture', 'pay_LateFixture', 4500, 'INR') p),
  'refund_required', 'A captured payment after expiry enters the refund ledger');
select is((select available_units from zooget_private.hub_catalog where hub_slug = 'ramanathapuram-city-center'), 17,
  'The staged and simulated orders deduct stock once each, while the late capture deducts none');

set local request.jwt.claim.sub = '14000000-0000-4000-8000-000000000001';
select is((select order_id::text from public.customer_orders_v2()),
  (select result->>'order_id' from gateway_results where label = 'capture'), 'The staged order appears in customer tracking');

set local request.jwt.claim.sub = '14000000-0000-4000-8000-000000000006';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select ok((select count(*) = 2 and bool_and(o->>'is_test_order' = 'true')
  from jsonb_array_elements(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') o),
  'Dispatch labels both staged Razorpay and simulated orders as test orders');

select * from finish();
rollback;
