begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(63);

create function pg_temp.window_test_user(p_number integer)
returns uuid language sql immutable as $$
  select ('1d000000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;

insert into auth.users (id)
select pg_temp.window_test_user(n) from generate_series(1, 11) n;

update zooget_private.hubs
set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';

insert into zooget_private.hubs (slug, city_slug, name_en, name_ta, enabled, checkout_enabled)
values ('checkout-window-other-hub', 'ramanathapuram', 'Other', 'மற்றவை', true, true);

insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values
  ('ramanathapuram-city-center', pg_temp.window_test_user(1), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.window_test_user(2), 'admin', false),
  ('ramanathapuram-city-center', pg_temp.window_test_user(3), 'dispatcher', true),
  ('checkout-window-other-hub', pg_temp.window_test_user(4), 'admin', true);

insert into zooget_private.staging_checkout_testers (user_id)
select pg_temp.window_test_user(n) from generate_series(5, 11) n;

insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values
  ('2d000000-0000-4000-8000-000000000001', 'checkout-window-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true),
  ('2d000000-0000-4000-8000-000000000002', 'checkout-window-oats', 'Oats', 'ஓட்ஸ்', '1 kg', 'pantry', true);

insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values
  ('ramanathapuram-city-center', '2d000000-0000-4000-8000-000000000001', 2500, 10, true),
  ('ramanathapuram-city-center', '2d000000-0000-4000-8000-000000000002', 2500, 10, true);

create temporary table window_test_results (label text primary key, value jsonb);
grant select, insert on window_test_results to authenticated;
grant select on window_test_results to service_role;

create function pg_temp.window_test_snapshot()
returns jsonb language sql as $$
  select public.hub_checkout_windows_v1('ramanathapuram-city-center');
$$;

create function pg_temp.window_test_edit(
  p_action text, p_request_id uuid, p_expected_revision uuid default null,
  p_starts_at timestamptz default null, p_ends_at timestamptz default null,
  p_order_limit integer default null, p_window_id uuid default null,
  p_reason text default 'Operating window rehearsal'
)
returns jsonb language sql as $$
  select public.hub_update_checkout_windows_v1(
    'ramanathapuram-city-center', p_action,
    coalesce(p_expected_revision, (pg_temp.window_test_snapshot()->>'revision')::uuid),
    p_request_id, p_reason, p_starts_at, p_ends_at, p_order_limit, p_window_id
  );
$$;

create function pg_temp.window_test_hold(p_request_id uuid, p_use_v2 boolean default false)
returns jsonb language plpgsql as $$
declare
  v_item uuid := case when p_use_v2 then '2d000000-0000-4000-8000-000000000002'::uuid
    else '2d000000-0000-4000-8000-000000000001'::uuid end;
  v_basket jsonb := jsonb_build_array(jsonb_build_object('product_id', v_item, 'quantity', 1));
begin
  if p_use_v2 then
    return (select to_jsonb(r) from public.reserve_checkout_v2(9.5, 78.5,
      v_basket, p_request_id, 'Fixture address', 'Fixture landmark') r);
  end if;
  return (select to_jsonb(r) from public.reserve_checkout_v1(9.5, 78.5, v_basket, p_request_id) r);
end;
$$;

select ok(not has_table_privilege('authenticated', 'zooget_private.staging_checkout_window_policies', 'UPDATE')
  and not has_table_privilege('authenticated', 'zooget_private.staging_checkout_windows', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.staging_checkout_windows', 'INSERT'),
  'Operating window tables remain private');

set local role anon;
select ok(public.storefront_checkout_status_v1('ramanathapuram-city-center'),
  'Disabled seeded policy preserves the current storefront checkout gate');
select throws_ok($$select pg_temp.window_test_snapshot()$$, '42501',
  'permission denied for function hub_checkout_windows_v1', 'Anonymous caller cannot see the admin window schedule');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000005';
select throws_ok($$select pg_temp.window_test_snapshot()$$, 'P0001', 'forbidden',
  'Shopper cannot read the admin window schedule');
select throws_ok($$select public.hub_update_checkout_windows_v1('ramanathapuram-city-center', 'disable',
  gen_random_uuid(), gen_random_uuid(), 'Shopper attempted admin edit', null, null, null, null)$$,
  'P0001', 'forbidden', 'Shopper cannot update window enforcement');
insert into window_test_results values ('legacy_hold', pg_temp.window_test_hold(gen_random_uuid()));
select ok((select value->>'reservation_id' is not null from window_test_results where label = 'legacy_hold'),
  'An existing customer can hold stock under the disabled policy');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000002';
select throws_ok($$select pg_temp.window_test_snapshot()$$, 'P0001', 'forbidden',
  'Inactive admin cannot see window configuration');
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000003';
select throws_ok($$select pg_temp.window_test_snapshot()$$, 'P0001', 'forbidden',
  'Dispatcher cannot see window configuration');
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000004';
select throws_ok($$select pg_temp.window_test_snapshot()$$, 'P0001', 'forbidden',
  'Admin of another hub cannot see the city-center configuration');
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000001';
select throws_ok($$select public.hub_checkout_windows_v1('checkout-window-other-hub')$$, 'P0001', 'forbidden',
  'City-center admin cannot request a different hub');

insert into window_test_results values ('initial', pg_temp.window_test_snapshot());
select is((select value->>'enforcement_enabled' from window_test_results where label = 'initial'), 'false',
  'The seeded operating window policy is disabled');
select is((select value #>> '{availability,status}' from window_test_results where label = 'initial'), 'open',
  'Existing service zone and checkout toggles still determine availability');
select is((select value->'windows' from window_test_results where label = 'initial'), '[]'::jsonb,
  'No operating windows are assumed before configuration');

select throws_ok($$select pg_temp.window_test_edit('enable', gen_random_uuid())$$,
  'P0001', 'window_required', 'An operator cannot enable without a future window');
select throws_ok($$select pg_temp.window_test_edit('schedule', gen_random_uuid(),
  p_starts_at => now() - interval '30 minutes', p_ends_at => now() + interval '30 minutes', p_order_limit => 1)$$,
  'P0001', 'window_started', 'An operator cannot schedule a window that has started');
select throws_ok($$select pg_temp.window_test_edit('schedule', gen_random_uuid(),
  p_starts_at => now() + interval '2 hours', p_ends_at => now() + interval '1 hour', p_order_limit => 1)$$,
  'P0001', 'invalid_request', 'Window end must follow its start');
select throws_ok($$select pg_temp.window_test_edit('disable', gen_random_uuid(), p_order_limit => 1)$$,
  'P0001', 'invalid_request', 'Unused action fields are rejected');
select throws_ok($$select pg_temp.window_test_edit('cancel', gen_random_uuid(), p_window_id => gen_random_uuid())$$,
  'P0001', 'window_not_found', 'Cancellation requires an exact scheduled window');

insert into window_test_results values ('scheduled', pg_temp.window_test_edit('schedule',
  '3d000000-0000-4000-8000-000000000001',
  (select (value->>'revision')::uuid from window_test_results where label = 'initial'),
  now() + interval '1 hour', now() + interval '2 hours', 1));

select is((select value #>> '{windows,0,order_limit}' from window_test_results where label = 'scheduled'), '1',
  'The scheduled window exposes the configured limit');
select ok((select value #>> '{windows,0,can_cancel}' = 'true'
  and value->>'revision' <> (select value->>'revision' from window_test_results where label = 'initial')
  from window_test_results where label = 'scheduled'),
  'Scheduling rotates the policy revision and allows future cancellation');
select is((select jsonb_array_length(value->'history') from window_test_results where label = 'scheduled'), 1,
  'Scheduling adds one history event');
select is(
  pg_temp.window_test_edit('schedule', '3d000000-0000-4000-8000-000000000001',
    (select (value->>'revision')::uuid from window_test_results where label = 'initial'),
    now() + interval '1 hour', now() + interval '2 hours', 1) - 'observed_at',
  (select value - 'observed_at' from window_test_results where label = 'scheduled'),
  'An exact schedule retry returns the snapshot and does not repeat the mutation');
select throws_ok($$select pg_temp.window_test_edit('schedule', '3d000000-0000-4000-8000-000000000001',
  (select (value->>'revision')::uuid from window_test_results where label = 'initial'),
  now() + interval '1 hour', now() + interval '2 hours', 2)$$,
  'P0001', 'request_conflict', 'Retry key cannot change an earlier schedule payload');
select throws_ok($$select pg_temp.window_test_edit('schedule', gen_random_uuid(),
  (select (value->>'revision')::uuid from window_test_results where label = 'initial'),
  now() + interval '3 hours', now() + interval '4 hours', 1)$$,
  'P0001', 'stale_capacity_policy', 'A new request with an old revision cannot change the policy');
select throws_ok($$select pg_temp.window_test_edit('schedule', gen_random_uuid(),
  p_starts_at => now() + interval '90 minutes', p_ends_at => now() + interval '150 minutes', p_order_limit => 1)$$,
  'P0001', 'window_overlap', 'Partial overlap is rejected');
select throws_ok($$select pg_temp.window_test_edit('enable', gen_random_uuid())$$,
  'P0001', 'legacy_holds_active', 'Enforcement cannot strand an active legacy hold');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000005';
select ok((select public.release_checkout_v1((value->>'reservation_id')::uuid)
  from window_test_results where label = 'legacy_hold'),
  'The owner can release an unpaid legacy hold without creating a payment');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000001';
insert into window_test_results values ('adjacent', pg_temp.window_test_edit('schedule', gen_random_uuid(),
  p_starts_at => now() + interval '2 hours', p_ends_at => now() + interval '3 hours', p_order_limit => 2));
select is((select jsonb_array_length(value->'windows') from window_test_results where label = 'adjacent'),
  2, 'Adjacent ranges can meet at the half-open window boundary');
insert into window_test_results values ('cancelled', pg_temp.window_test_edit('cancel', gen_random_uuid(),
  p_window_id => (select (value #>> '{windows,1,window_id}')::uuid from window_test_results where label = 'adjacent')));
select is((select jsonb_array_length(value->'windows') from window_test_results where label = 'cancelled'),
  1, 'Cancellation removes only the selected future window from the active schedule');

reset role;
update zooget_private.staging_checkout_windows
set starts_at = now() - interval '1 minute'
where window_id = (select (value #>> '{windows,0,window_id}')::uuid from window_test_results where label = 'scheduled');
set local role authenticated;
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.window_test_edit('enable', gen_random_uuid())$$,
  'P0001', 'window_started', 'Enforcement cannot be enabled during an already active interval');
select throws_ok($$select pg_temp.window_test_edit('cancel', gen_random_uuid(),
  p_window_id => (select (value #>> '{windows,0,window_id}')::uuid from window_test_results where label = 'scheduled'))$$,
  'P0001', 'window_started', 'An active operating window cannot be cancelled');

reset role;
update zooget_private.staging_checkout_windows
set starts_at = now() + interval '1 hour'
where window_id = (select (value #>> '{windows,0,window_id}')::uuid from window_test_results where label = 'scheduled');
set local role authenticated;
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000001';
insert into window_test_results values ('enabled', pg_temp.window_test_edit('enable', gen_random_uuid()));
select is((select value->>'enforcement_enabled' from window_test_results where label = 'enabled'), 'true',
  'A configured future interval permits enabling after legacy holds are released');
select is((select value #>> '{availability,status}' from window_test_results where label = 'enabled'), 'scheduled',
  'A future interval reports scheduled availability');
select is((select (value #>> '{availability,opens_at}')::timestamptz from window_test_results where label = 'enabled'),
  now() + interval '1 hour', 'Scheduled state reports the next opening time');
select throws_ok($$select pg_temp.window_test_edit('enable', gen_random_uuid())$$,
  'P0001', 'capacity_unchanged', 'An unrelated request cannot re-enable an already enabled policy');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000006';
select throws_ok($$select pg_temp.window_test_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'A fresh hold is rejected before the opening time');

reset role;
update zooget_private.staging_checkout_windows
set starts_at = now() - interval '1 minute', ends_at = now() + interval '3 hours'
where window_id = (select (value #>> '{windows,0,window_id}')::uuid from window_test_results where label = 'scheduled');

set local role authenticated;
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000006';
insert into window_test_results values ('first_slot',
  pg_temp.window_test_hold('3d000000-0000-4000-8000-000000000002'));
select is(pg_temp.window_test_hold('3d000000-0000-4000-8000-000000000002'),
  (select value from window_test_results where label = 'first_slot'),
  'A hold replay preserves reservation, expiry, and price while capacity is full');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000007';
select throws_ok($$select pg_temp.window_test_hold(gen_random_uuid(), true)$$, 'P0001', 'checkout_closed',
  'Version 2 shares the last slot with version 1 even on a different stocked product');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000001';
select is(pg_temp.window_test_snapshot() #>> '{availability,status}', 'at_capacity',
  'Admin availability distinguishes a full window');
select is(pg_temp.window_test_snapshot() #>> '{windows,0,held_count}', '1',
  'One live hold consumes one slot');
select is(pg_temp.window_test_snapshot() #>> '{windows,0,accepted_count}', '0',
  'A hold does not count as an accepted order');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000006';
select ok((select public.release_checkout_v1((value->>'reservation_id')::uuid)
  from window_test_results where label = 'first_slot'),
  'The owner releases the last reserved slot');
select ok((select public.release_checkout_v1((value->>'reservation_id')::uuid)
  from window_test_results where label = 'first_slot'), 'Repeating release is idempotent');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000007';
insert into window_test_results values ('expires', pg_temp.window_test_hold(gen_random_uuid(), true));
select ok((select value->>'reservation_id' is not null from window_test_results where label = 'expires'),
  'Released capacity can be held by another buyer');

reset role;
select is((select checkout_window_id from zooget_private.checkout_reservations
  where id = (select (value->>'reservation_id')::uuid from window_test_results where label = 'expires')),
  (select (value #>> '{windows,0,window_id}')::uuid from window_test_results where label = 'scheduled'),
  'Version 2 stores the chosen checkout window on the hold');
select is((select count(*) from zooget_private.checkout_payments p
  join zooget_private.checkout_reservations r on r.id=p.reservation_id
  where r.checkout_window_id = (select (value #>> '{windows,0,window_id}')::uuid
    from window_test_results where label = 'scheduled')), 0::bigint,
  'Hold admission, rejection and release create no payment records');

update zooget_private.checkout_reservations
set created_at = now() - interval '11 minutes', expires_at = now() - interval '1 minute'
where id = (select (value->>'reservation_id')::uuid from window_test_results where label = 'expires');

set local role authenticated;
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000008';
insert into window_test_results values ('bound', pg_temp.window_test_hold('3d000000-0000-4000-8000-000000000003'));
select ok((select value->>'reservation_id' is not null from window_test_results where label = 'bound'),
  'An expired unpaid reservation frees a slot without a sweeper');

set local role service_role;
select is((select p.status from window_test_results f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(pg_temp.window_test_user(8), (f.value->>'reservation_id')::uuid, true) p
  where f.label='bound'), 'pending', 'The current service RPC prepares payment for the admitted hold');
select is((select p.provider_order_id from window_test_results f cross join lateral
  public.bind_checkout_payment_v1(pg_temp.window_test_user(8), (f.value->>'reservation_id')::uuid,
    'order_CheckoutWindowBound', 2500, 'INR') p where f.label='bound'),
  'order_CheckoutWindowBound', 'The service binds one synthetic Test Mode order before close');

reset role;
update zooget_private.staging_checkout_windows set order_limit = 3
where window_id = (select (value #>> '{windows,0,window_id}')::uuid from window_test_results where label = 'scheduled');
set local role authenticated;
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000009';
insert into window_test_results values ('not_bound', pg_temp.window_test_hold(gen_random_uuid(), true));
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000011';
insert into window_test_results values ('sandbox', pg_temp.window_test_hold(gen_random_uuid()));
set local role service_role;
select is((select p.status from window_test_results f cross join lateral
  public.staging_razorpay_checkout_attempt_v1(pg_temp.window_test_user(9), (f.value->>'reservation_id')::uuid, true) p
  where f.label='not_bound'), 'pending', 'A second fixture is prepared without binding it');

reset role;
update zooget_private.staging_checkout_windows
set starts_at = now() - interval '30 minutes', ends_at = now() - interval '1 minute'
where window_id = (select (value #>> '{windows,0,window_id}')::uuid from window_test_results where label = 'scheduled');

set local role authenticated;
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000010';
select throws_ok($$select pg_temp.window_test_hold(gen_random_uuid(), true)$$, 'P0001', 'checkout_closed',
  'Fresh checkout closes after the configured interval');
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000008';
select is(pg_temp.window_test_hold('3d000000-0000-4000-8000-000000000003'),
  (select value from window_test_results where label = 'bound'),
  'After closing, exact replay can still recover an unexpired hold');

set local role service_role;
select throws_ok($$select p.* from window_test_results f cross join lateral
  public.bind_checkout_payment_v1(pg_temp.window_test_user(9), (f.value->>'reservation_id')::uuid,
    'order_CheckoutWindowTooLate', 2500, 'INR') p where f.label='not_bound'$$,
  'P0001', 'checkout_closed', 'A gateway order that was prepared but never bound cannot bind after closing');

select throws_ok($$select p.* from window_test_results f cross join lateral
  public.place_staging_test_order_v1(pg_temp.window_test_user(11), (f.value->>'reservation_id')::uuid) p
  where f.label='sandbox'$$, 'P0001', 'checkout_closed',
  'A fresh sandbox payment cannot begin after closing');

select is((select status from public.record_staging_razorpay_capture_v1(
  'order_CheckoutWindowBound', 'pay_CheckoutWindowBound', 2500, 'INR')), 'confirmed',
  'A previously bound and unexpired payment settles after the operating window ends');
select is((select status from public.record_staging_razorpay_capture_v1(
  'order_CheckoutWindowBound', 'pay_CheckoutWindowBound', 2500, 'INR')), 'confirmed',
  'Repeating the capture after close still resolves the original accepted order');

reset role;
select is((select count(*) from zooget_private.checkout_orders o
  where o.reservation_id = (select (value->>'reservation_id')::uuid from window_test_results where label='bound')),
  1::bigint, 'One order is created for the eventual capture');
select is((select count(*) from zooget_private.checkout_captures
  where provider_payment_id='pay_CheckoutWindowBound'), 1::bigint,
  'One captured payment is recorded when the provider retries');
select is((select checkout_window_id from zooget_private.checkout_orders o
  where o.reservation_id = (select (value->>'reservation_id')::uuid from window_test_results where label='bound')),
  (select (value #>> '{windows,0,window_id}')::uuid from window_test_results where label='scheduled'),
  'An after-hours capture retains the original window on the order');
select is((select available_units from zooget_private.hub_catalog
  where hub_slug='ramanathapuram-city-center' and product_id='2d000000-0000-4000-8000-000000000001'),
  9, 'The previously bound paid order deducts stock once');

set local role authenticated;
set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000009';
select ok((select public.release_checkout_v1((value->>'reservation_id')::uuid)
  from window_test_results where label='not_bound'), 'An owner can release the remaining unpaid hold after closing');

set local request.jwt.claim.sub = '1d000000-0000-4000-8000-000000000001';
select is(pg_temp.window_test_snapshot() #>> '{availability,status}', 'closed',
  'The operating window dashboard shows closed when there is no future interval');
select is(pg_temp.window_test_edit('disable', gen_random_uuid()) #>> '{availability,status}', 'open',
  'Disabling enforcement restores the existing checkout gate');

reset role;
select * from finish();
rollback;
