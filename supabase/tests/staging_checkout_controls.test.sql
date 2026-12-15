begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(53);

with fixture_users as (
  insert into auth.users (id)
  select ('16000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid from generate_series(1, 11) s(i)
  returning id
)
insert into auth.sessions (id, user_id, created_at, updated_at)
select id, id, now(), now() from fixture_users;

insert into zooget_private.hubs (slug, city_slug, name_en, name_ta, enabled, checkout_enabled)
values ('checkout-controls-other-hub', 'ramanathapuram', 'Other', 'மற்றவை', true, true);

insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values
  ('ramanathapuram-city-center', '16000000-0000-4000-8000-000000000007', 'admin', true),
  ('ramanathapuram-city-center', '16000000-0000-4000-8000-000000000008', 'dispatcher', true),
  ('ramanathapuram-city-center', '16000000-0000-4000-8000-000000000009', 'admin', false),
  ('checkout-controls-other-hub', '16000000-0000-4000-8000-000000000010', 'admin', true);

insert into zooget_private.staging_checkout_testers (user_id)
select ('16000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid
from unnest(array[1,2,3,4,5,6,11]) s(i);

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
select hub, extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true
from (values ('ramanathapuram-city-center'), ('checkout-controls-other-hub')) h(hub);

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('26000000-0000-4000-8000-000000000001', 'checkout-controls-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true),
  ('26000000-0000-4000-8000-000000000002', 'checkout-controls-recall-rice', 'Tracked rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '26000000-0000-4000-8000-000000000001', 4500, 20, true),
  ('ramanathapuram-city-center', '26000000-0000-4000-8000-000000000002', 4500, 20, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values ('46000000-0000-4000-8000-000000000001', 'ramanathapuram-city-center',
  '26000000-0000-4000-8000-000000000002', 'pause-control-lot', 'Rehearsal', 20, '16000000-0000-4000-8000-000000000007');

create temporary table checkout_control_fixtures (
  label text primary key, buyer_id uuid not null, hold_request_id uuid not null default gen_random_uuid(), hold_id uuid
);
create temporary table checkout_control_results (label text primary key, snapshot jsonb not null);
grant select on checkout_control_fixtures to authenticated, service_role;
grant select, insert on checkout_control_results to authenticated;

insert into checkout_control_fixtures (label, buyer_id)
values ('unbound', '16000000-0000-4000-8000-000000000001'), ('bound', '16000000-0000-4000-8000-000000000002'),
  ('released', '16000000-0000-4000-8000-000000000003'), ('expired', '16000000-0000-4000-8000-000000000004'),
  ('fresh', '16000000-0000-4000-8000-000000000005'), ('sandbox', '16000000-0000-4000-8000-000000000006'),
  ('recalled', '16000000-0000-4000-8000-000000000011');

create function pg_temp.control_test_hold(p_label text)
returns uuid language sql as $$
  select r.reservation_id from checkout_control_fixtures f
  cross join lateral public.reserve_checkout_v1(9.5, 78.5,
    jsonb_build_array(jsonb_build_object('product_id', case when f.label = 'recalled'
      then '26000000-0000-4000-8000-000000000002' else '26000000-0000-4000-8000-000000000001' end,
      'quantity', 1)), f.hold_request_id) r
  where f.label = p_label;
$$;

do $$
declare
  v_fixture checkout_control_fixtures%rowtype;
begin
  for v_fixture in select * from checkout_control_fixtures where label <> 'fresh' loop
    perform set_config('request.jwt.claim.sub', v_fixture.buyer_id::text, true);
    update checkout_control_fixtures f set hold_id = pg_temp.control_test_hold(v_fixture.label)
    where f.label = v_fixture.label;
  end loop;
end;
$$;

do $$
begin
  perform p.* from checkout_control_fixtures f
  cross join lateral public.staging_razorpay_checkout_attempt_v1(f.buyer_id, f.hold_id, true) p
  where f.label in ('unbound', 'bound', 'released', 'expired', 'recalled');
  perform p.* from checkout_control_fixtures f
  cross join lateral public.bind_checkout_payment_v1(f.buyer_id, f.hold_id, 'order_PauseBoundFixture', 4500, 'INR') p
  where f.label = 'bound';
end;
$$;

select ok(not has_table_privilege('authenticated', 'zooget_private.checkout_control_events', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.checkout_control_events', 'INSERT'), 'Audit table is private');
select ok(has_function_privilege('anon', 'public.storefront_checkout_status_v1(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hub_checkout_control_v1(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hub_set_checkout_control_v1(text,boolean,uuid,uuid,text)', 'EXECUTE'),
  'Anonymous clients can read only the checkout availability boolean');

set local role anon;
select ok(public.storefront_checkout_status_v1('ramanathapuram-city-center'), 'Public status starts open');
select is(public.storefront_checkout_status_v1('checkout-controls-other-hub'), false, 'Other hubs fail closed');
select is(public.storefront_checkout_status_v1(null), false, 'Unspecified hub fails closed');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000001';
select throws_ok($$select public.hub_checkout_control_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Buyer cannot read administrative checkout history');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, null, null, null)$$,
  'P0001', 'forbidden', 'Buyer cannot change checkout state');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000008';
select throws_ok($$select public.hub_checkout_control_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Dispatcher cannot read admin checkout history');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000009';
select throws_ok($$select public.hub_checkout_control_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Inactive admin cannot read checkout controls');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000010';
select throws_ok($$select public.hub_checkout_control_v1('checkout-controls-other-hub')$$,
  'P0001', 'forbidden', 'Checkout controls are restricted to the pilot hub');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000007';
insert into checkout_control_results values ('original', public.hub_checkout_control_v1('ramanathapuram-city-center'));
select ok((select snapshot->>'checkout_enabled' = 'true' and snapshot->>'can_reopen' = 'true'
  and snapshot->'history' = '[]'::jsonb from checkout_control_results where label = 'original'),
  'Admin sees existing state and no fabricated history');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, gen_random_uuid(),
  gen_random_uuid(), E'bad\nreason')$$, 'P0001', 'invalid_request', 'Control characters in audit reasons are rejected');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, gen_random_uuid(),
  gen_random_uuid(), '  no  ')$$, 'P0001', 'invalid_request', 'Audit reason has a bounded trimmed length');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, gen_random_uuid(),
  gen_random_uuid(), repeat('a', 161))$$, 'P0001', 'invalid_request', 'An oversized audit reason is rejected');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, gen_random_uuid(),
  null, 'Pause drill')$$, 'P0001', 'invalid_request', 'A mutation must include a request ID');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, gen_random_uuid(),
  gen_random_uuid(), 'Pause drill')$$, 'P0001', 'stale_checkout_control', 'Stale revisions cannot change checkout');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', true,
  (snapshot->>'revision')::uuid, gen_random_uuid(), 'Already open') from checkout_control_results where label = 'original'$$,
  'P0001', 'checkout_state_unchanged', 'A no-op does not create an audit event');

insert into checkout_control_results
select 'paused', public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, (snapshot->>'revision')::uuid,
  '36000000-0000-4000-8000-000000000001', '  Pause drill  ')
from checkout_control_results where label = 'original';
select ok((select snapshot->>'checkout_enabled' = 'false' and snapshot->>'can_reopen' = 'true'
  and snapshot->'history'->0->>'reason' = 'Pause drill' and jsonb_array_length(snapshot->'history') = 1
  from checkout_control_results where label = 'paused'), 'Pause writes a single sanitized audit event');
select isnt((select snapshot->>'revision' from checkout_control_results where label = 'paused'),
  (select snapshot->>'revision' from checkout_control_results where label = 'original'), 'A pause advances the hub revision');
select ok((select (snapshot->'history'->0) ?& array['event_id','checkout_enabled','reason','changed_at']
  and not ((snapshot->'history'->0) ?| array['actor_id','request_id','expected_revision','resulting_revision'])
  from checkout_control_results where label = 'paused'), 'History returns only the contracted event fields');
select is((select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, (snapshot->>'revision')::uuid,
  '36000000-0000-4000-8000-000000000001', 'Pause drill') from checkout_control_results where label = 'original'),
  (select snapshot from checkout_control_results where label = 'paused'), 'Exact normalized replay ignores stale expected revision');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, (snapshot->>'revision')::uuid,
  '36000000-0000-4000-8000-000000000001', 'Different reason') from checkout_control_results where label = 'original'$$,
  'P0001', 'request_conflict', 'A request ID cannot be reused with changed intent');
reset role;

select ok((select c.actor_id = '16000000-0000-4000-8000-000000000007'::uuid
  and c.resulting_revision = h.admin_revision and not h.checkout_enabled and h.enabled
  from zooget_private.checkout_control_events c join zooget_private.hubs h on h.slug = c.hub_slug
  where c.request_id = '36000000-0000-4000-8000-000000000001'), 'Private audit ties the admin and exact post-write revision to the pause');
select is(public.storefront_checkout_status_v1('ramanathapuram-city-center'), false, 'Public status reports the checkout pause');
select ok(exists(select 1 from public.storefront_catalog_v1('ramanathapuram-city-center') where slug = 'checkout-controls-rice')
  and (select b.serviceable from public.check_serviceability_v1(9.5, 78.5) b),
  'Browsing and geographic coverage remain available while new checkout is paused');

set local role authenticated;
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000005';
select throws_ok($$select pg_temp.control_test_hold('fresh')$$,
  'P0001', 'checkout_closed', 'Pause denies a fresh hold');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000001';
select is(pg_temp.control_test_hold('unbound'), (select hold_id from checkout_control_fixtures where label = 'unbound'),
  'An existing hold replay returns the same reservation');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000003';
select ok((select public.release_checkout_v1(hold_id) from checkout_control_fixtures where label = 'released'),
  'Buyer can release an existing unpaid hold during the pause');
reset role;

set local role service_role;
select throws_ok($$select p.* from checkout_control_fixtures f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(f.buyer_id, f.hold_id, true) p where f.label = 'unbound'$$,
  'P0001', 'checkout_closed', 'Pause denies new gateway start for a held basket');
select throws_ok($$select p.* from checkout_control_fixtures f cross join lateral
  public.bind_checkout_payment_v1(f.buyer_id, f.hold_id, 'order_PauseUnboundFixture', 4500, 'INR') p where f.label = 'unbound'$$,
  'P0001', 'checkout_closed', 'Pause after preparation denies a new gateway binding');
select throws_ok($$select p.* from checkout_control_fixtures f cross join lateral
  public.place_staging_test_order_v1(f.buyer_id, f.hold_id) p where f.label = 'sandbox'$$,
  'P0001', 'checkout_closed', 'Pause denies new no-charge checkout for an existing hold');
select is((select p.provider_order_id from checkout_control_fixtures f cross join lateral
  public.bind_checkout_payment_v1(f.buyer_id, f.hold_id, 'order_PauseBoundFixture', 4500, 'INR') p where f.label = 'bound'),
  'order_PauseBoundFixture', 'An exact bound payment retry remains idempotent');
select is((select status from public.record_staging_razorpay_capture_v1('order_PauseBoundFixture', 'pay_PauseBoundFixture', 4500, 'INR')),
  'confirmed', 'A pre-bound Razorpay Test Mode capture settles after checkout pauses');
select is((select status from public.record_staging_razorpay_capture_v1('order_PauseBoundFixture', 'pay_PauseBoundFixture', 4500, 'INR')),
  'confirmed', 'A replay settles the same existing capture');
reset role;

select is((select available_units from zooget_private.hub_catalog where product_id = '26000000-0000-4000-8000-000000000001'),
  19, 'The one bound capture deducts stock once');
select is((select p.provider_order_id from zooget_private.checkout_payments p join checkout_control_fixtures f
  on p.reservation_id = f.hold_id where f.label = 'unbound'), null, 'A paused new bind leaves provider evidence unbound');

set local role authenticated;
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000002';
select ok((select count(*) = 1 from public.customer_orders_v2()), 'The owner can track an order during checkout pause');
select ok((select status = 'open' from public.customer_open_order_support_v1(
  (select order_id from public.customer_orders_v2()), 'delivery', gen_random_uuid())),
  'The owner can open order support during checkout pause');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000008';
select set_config('request.jwt.claims', jsonb_build_object('sub', auth.uid(), 'session_id', auth.uid())::text, true);
select ok(jsonb_array_length(public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') >= 1,
  'The dispatcher can still access accepted orders');
reset role;

update zooget_private.hubs set enabled = false where slug = 'ramanathapuram-city-center';
set local role authenticated;
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000007';
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', true,
  (public.hub_checkout_control_v1('ramanathapuram-city-center')->>'revision')::uuid, gen_random_uuid(), 'Reopen drill')$$,
  'P0001', 'service_area_unavailable', 'Reopen requires the hub to be enabled');
reset role;
update zooget_private.hubs set enabled = true where slug = 'ramanathapuram-city-center';
update zooget_private.service_zones set enabled = false where hub_slug = 'ramanathapuram-city-center';

set local role authenticated;
select ok(not (public.hub_checkout_control_v1('ramanathapuram-city-center')->>'can_reopen')::boolean,
  'Admin snapshot indicates no available delivery area');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', true,
  (public.hub_checkout_control_v1('ramanathapuram-city-center')->>'revision')::uuid, gen_random_uuid(), 'Reopen drill')$$,
  'P0001', 'service_area_unavailable', 'Reopen requires an enabled delivery zone');
reset role;

update zooget_private.service_zones set enabled = true where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
insert into checkout_control_results
select 'reopened', public.hub_set_checkout_control_v1('ramanathapuram-city-center', true,
  (public.hub_checkout_control_v1('ramanathapuram-city-center')->>'revision')::uuid,
  '36000000-0000-4000-8000-000000000002', 'Reopen drill');
select ok((select snapshot->>'checkout_enabled' = 'true' and jsonb_array_length(snapshot->'history') = 2
  and snapshot->'history'->0->>'reason' = 'Reopen drill' from checkout_control_results where label = 'reopened'),
  'Reopening restores new checkout and adds one audit event');
select is((select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, (snapshot->>'revision')::uuid,
  '36000000-0000-4000-8000-000000000001', 'Pause drill') from checkout_control_results where label = 'original'),
  (select snapshot from checkout_control_results where label = 'reopened'), 'Replay after a later decision returns current state');
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000005';
select ok(pg_temp.control_test_hold('fresh') is not null, 'A fresh checkout hold succeeds after reopening');
reset role;

update zooget_private.checkout_reservations r
set created_at = clock_timestamp() - interval '20 minutes', expires_at = clock_timestamp() - interval '10 minutes'
from checkout_control_fixtures f where f.label = 'expired' and r.id = f.hold_id;

set local role authenticated;
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000007';
do $$
begin
  perform * from public.start_product_recall_v1('46000000-0000-4000-8000-000000000001', 'Recall after preparation');
end;
$$;
reset role;

set local role service_role;
select is((select p.provider_order_id from checkout_control_fixtures f cross join lateral
  public.bind_checkout_payment_v1(f.buyer_id, f.hold_id, 'order_PauseUnboundFixture', 4500, 'INR') p where f.label = 'unbound'),
  'order_PauseUnboundFixture', 'A viable prepared hold can bind after reopening');
select throws_ok($$select p.* from checkout_control_fixtures f cross join lateral
  public.bind_checkout_payment_v1(f.buyer_id, f.hold_id, 'order_PauseReleasedFixture', 4500, 'INR') p where f.label = 'released'$$,
  'P0001', 'reservation_expired', 'Reopen cannot bind a released hold');
select throws_ok($$select p.* from checkout_control_fixtures f cross join lateral
  public.bind_checkout_payment_v1(f.buyer_id, f.hold_id, 'order_PauseExpiredFixture', 4500, 'INR') p where f.label = 'expired'$$,
  'P0001', 'reservation_expired', 'Reopen cannot bind an expired hold');
select throws_ok($$select p.* from checkout_control_fixtures f cross join lateral
  public.bind_checkout_payment_v1(f.buyer_id, f.hold_id, 'order_PauseRecallFixture', 4500, 'INR') p where f.label = 'recalled'$$,
  'P0001', 'reservation_expired', 'Recall after gateway preparation also blocks a new bind');
select ok((select p.order_id is not null from checkout_control_fixtures f cross join lateral
  public.place_staging_test_order_v1(f.buyer_id, f.hold_id) p where f.label = 'sandbox'),
  'Existing no-charge checkout still settles normally after reopening');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '16000000-0000-4000-8000-000000000007';
do $$
declare
  v_state jsonb;
begin
  for i in 1..11 loop
    v_state := public.hub_checkout_control_v1('ramanathapuram-city-center');
    perform public.hub_set_checkout_control_v1('ramanathapuram-city-center', not (v_state->>'checkout_enabled')::boolean,
      (v_state->>'revision')::uuid, gen_random_uuid(), 'History event ' || i);
  end loop;
end;
$$;
select is(jsonb_array_length(public.hub_checkout_control_v1('ramanathapuram-city-center')->'history'), 10,
  'The admin history window is bounded');
select is(public.hub_checkout_control_v1('ramanathapuram-city-center')->'history'->0->>'reason', 'History event 11',
  'The admin history lists newest first');
reset role;
select is((select count(*) from zooget_private.checkout_control_events), 13::bigint,
  'All real changes are audited and exact retries produce no extra events');

select * from finish();
rollback;
