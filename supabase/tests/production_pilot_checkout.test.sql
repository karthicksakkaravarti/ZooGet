begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(77);

create function pg_temp.pilot_buyer(p_number integer)
returns uuid language sql immutable as $$
  select ('1e000000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;

create function pg_temp.pilot_hold(
  p_request_id uuid, p_legacy boolean default false, p_longitude double precision default 78.5
)
returns jsonb language plpgsql as $$
declare
  v_items constant jsonb := '[{"product_id":"2e000000-0000-4000-8000-000000000001","quantity":1}]';
begin
  if p_legacy then
    return (select to_jsonb(r) from public.reserve_checkout_v1(9.5, p_longitude, v_items, p_request_id) r);
  end if;
  return (select to_jsonb(r) from public.reserve_checkout_v2(9.5, p_longitude, v_items, p_request_id,
    'Pilot fixture address', 'Pilot fixture landmark') r);
end;
$$;

create temporary table pilot_test_holds (label text primary key, result jsonb not null);
grant select, insert on pilot_test_holds to authenticated;
grant select on pilot_test_holds to service_role;

create function pg_temp.pilot_hold_id(p_label text)
returns uuid language sql stable as $$
  select (f.result->>'reservation_id')::uuid from pg_temp.pilot_test_holds f where f.label = p_label;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.pilot_buyer(n),
  case n when 5 then '+14155550123' when 7 then '+919000000007' when 9 then null
    else '919' || lpad(n::text, 9, '0') end,
  case when n not in (2, 9) then statement_timestamp() - interval '1 day' end
from generate_series(1, 9) n;

update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values
  ('2e000000-0000-4000-8000-000000000011', 'ramanathapuram-city-center',
    extensions.st_geomfromtext('POLYGON((78 9, 78.6 9, 78.6 10, 78 10, 78 9))', 4326), true),
  ('2e000000-0000-4000-8000-000000000012', 'ramanathapuram-city-center',
    extensions.st_geomfromtext('POLYGON((78.7 9, 79 9, 79 10, 78.7 10, 78.7 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('2e000000-0000-4000-8000-000000000001', 'production-pilot-fixture', 'Fixture rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '2e000000-0000-4000-8000-000000000001', 2500, 20, true);

select ok((select count(*) = 3 and bool_and(c.relrowsecurity) from pg_class c
  where c.relnamespace = 'zooget_private'::regnamespace
    and c.relname in ('production_pilot_deployment', 'pilot_checkout_policy', 'pilot_checkout_invites'))
  and not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name)
    cross join unnest(array['production_pilot_deployment', 'pilot_checkout_policy', 'pilot_checkout_invites']) t(table_name)
    where has_table_privilege(r.role_name, 'zooget_private.' || t.table_name,
      'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
  ), 'Deployment designation, pilot policy and invitations are private from every API role');
select ok(not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name)
    where has_function_privilege(r.role_name, 'zooget_private.designate_production_pilot()', 'EXECUTE')
  ), 'API roles cannot designate their database for the production pilot');
select is_empty('select 1 from zooget_private.production_pilot_deployment',
  'Applying the migration leaves an existing database undesignated');

set local role anon;
select ok(public.storefront_checkout_status_v1('ramanathapuram-city-center'),
  'Without designation, the established staging storefront can still open');
reset role;
select throws_ok('select zooget_private.designate_production_pilot()', 'P0001', 'checkout_closed',
  'The database owner cannot designate a hub with checkout already open');

insert into zooget_private.staging_checkout_testers (user_id) values (pg_temp.pilot_buyer(9));
set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000009';
insert into pilot_test_holds values ('staging', pg_temp.pilot_hold(gen_random_uuid(), true, 78.8));
set local role service_role;
select is((select status from public.staging_razorpay_checkout_attempt_v1(
    pg_temp.pilot_buyer(9), pg_temp.pilot_hold_id('staging'), true)),
  'pending', 'An undesignated staging tester can use Test Mode without the pilot phone or polygon');
reset role;

update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';
delete from zooget_private.staging_checkout_testers where user_id = pg_temp.pilot_buyer(9);
select throws_ok('select zooget_private.designate_production_pilot()', 'P0001', 'forbidden',
  'Closing intake alone does not allow designation over existing checkout state');
delete from zooget_private.checkout_payments where reservation_id = pg_temp.pilot_hold_id('staging');
delete from zooget_private.checkout_reservations where id = pg_temp.pilot_hold_id('staging');
insert into zooget_private.staging_checkout_testers (user_id) values (pg_temp.pilot_buyer(9));
select throws_ok('select zooget_private.designate_production_pilot()', 'P0001', 'forbidden',
  'A staging tester roster alone prevents production designation');
delete from zooget_private.staging_checkout_testers where user_id = pg_temp.pilot_buyer(9);

select lives_ok('select zooget_private.designate_production_pilot()',
  'The database owner can designate a fresh, closed database');
select is((select count(*) from zooget_private.production_pilot_deployment where singleton
    and designated_at is not null), 1::bigint, 'Designation records one dated marker');

update zooget_private.hubs set checkout_enabled = true where slug = 'ramanathapuram-city-center';
set local role anon;
select is(public.storefront_checkout_window_status_v1('ramanathapuram-city-center')->>'status',
  'paused', 'A designated storefront with no approved pilot policy remains paused');
select is(public.storefront_checkout_status_v1('ramanathapuram-city-center'), false,
  'The legacy storefront gate also remains closed without a pilot policy');
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid(), true)$$, 'P0001', 'checkout_closed',
  'The v1 reservation RPC fails closed without a pilot policy');
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'The v2 reservation RPC fails closed without a pilot policy');
reset role;

insert into zooget_private.staging_checkout_windows (window_id, hub_slug, starts_at, ends_at, order_limit)
values ('2e000000-0000-4000-8000-000000000020', 'ramanathapuram-city-center',
  statement_timestamp() - interval '30 minutes', statement_timestamp() + interval '1 hour', 1);
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until, revoked_at)
select pg_temp.pilot_buyer(n),
  statement_timestamp() + case when n = 8 then interval '1 hour' else interval '-1 day' end,
  statement_timestamp() + case when n = 3 then interval '-1 hour' else interval '1 day' end,
  case when n = 4 then statement_timestamp() - interval '1 minute' end
from unnest(array[1, 2, 3, 4, 5, 7, 8]) n;
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision
from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug
where z.id = '2e000000-0000-4000-8000-000000000011';

set local role anon;
select is(public.storefront_checkout_window_status_v1('ramanathapuram-city-center')->>'status',
  'paused', 'Pinning the window policy does not open intake while enforcement is disabled');
reset role;
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
update zooget_private.pilot_checkout_policy set window_revision = gen_random_uuid()
where hub_slug = 'ramanathapuram-city-center';
set local role anon;
select is(public.storefront_checkout_window_status_v1('ramanathapuram-city-center')->>'status',
  'paused', 'An outdated window policy revision pauses the designated storefront');
reset role;
set local role authenticated;
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'A stale window policy pin also denies checkout admission');
reset role;
update zooget_private.pilot_checkout_policy p set window_revision = w.revision
from zooget_private.staging_checkout_window_policies w where w.hub_slug = p.hub_slug;

update zooget_private.service_zones set area = area where id = '2e000000-0000-4000-8000-000000000011';
set local role anon;
select is(public.storefront_checkout_window_status_v1('ramanathapuram-city-center')->>'status',
  'paused', 'Editing the approved polygon invalidates its pilot pin until reapproval');
reset role;
set local role authenticated;
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid(), true)$$, 'P0001', 'checkout_closed',
  'A stale polygon pin denies v1 checkout even when another zone is enabled');
reset role;
update zooget_private.pilot_checkout_policy p set zone_revision = z.admin_revision
from zooget_private.service_zones z where z.id = p.zone_id;

insert into zooget_private.pilot_pricing_policies
  (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
values ('2e000000-0000-4000-8000-000000000030', 'ramanathapuram-city-center', 0, 0, 0, 'Pilot checkout admission fixture');
insert into zooget_private.pilot_product_prices
  (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
values ('2e000000-0000-4000-8000-000000000030', '2e000000-0000-4000-8000-000000000001', 2500, 0, 0);
update zooget_private.pilot_pricing_policies set active = true where revision = '2e000000-0000-4000-8000-000000000030';

set local role anon;
select is(public.storefront_checkout_window_status_v1('ramanathapuram-city-center')->>'status',
  'open', 'With current pins and room in an active window, the designated storefront opens');
select ok((select serviceable from public.check_serviceability_v1(9.5, 78.5))
  and not (select serviceable from public.check_serviceability_v1(9.5, 78.8)),
  'The storefront location check also distinguishes the approved polygon from an enabled alternate');
reset role;
set local role authenticated;
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid(), false, 78.8)$$, 'P0001', 'checkout_closed',
  'An alternate enabled polygon for the same hub does not admit a pilot checkout');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000002';
set local request.jwt.claims = '{"sub":"1e000000-0000-4000-8000-000000000002","role":"authenticated","phone":"+919000000002","phone_confirmed_at":"2026-01-01T00:00:00Z"}';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'Claims alleging phone verification cannot replace confirmation on the Auth row');
reset request.jwt.claims;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000003';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid(), true)$$, 'P0001', 'checkout_closed',
  'A verified buyer cannot reserve after their invitation expires');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000004';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'A verified buyer cannot reserve after their invitation is revoked');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000005';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'A confirmed phone outside India does not admit a pilot checkout');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000006';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid(), true)$$, 'P0001', 'checkout_closed',
  'A verified Indian phone without an invitation cannot reserve');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000008';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'A future invitation does not admit a pilot checkout yet');

set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000001';
insert into pilot_test_holds values ('legacy',
  pg_temp.pilot_hold('3e000000-0000-4000-8000-000000000001', true));
select isnt(pg_temp.pilot_hold_id('legacy'), null,
  'An invited buyer with a confirmed Auth phone can make a v1 hold');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000007';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'A v1 hold consumes the same last operating slot as a v2 hold');
set local role service_role;
select throws_ok($$select * from public.prepare_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('legacy'))$$, 'P0001', 'checkout_closed',
  'Payment preparation requires a v2 address snapshot even for an admitted v1 hold');
reset role;
select is_empty($$select 1 from zooget_private.checkout_payments where reservation_id = pg_temp.pilot_hold_id('legacy')$$,
  'A v1 hold without an address leaves no payment attempt');

update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
set local role anon;
select is(public.storefront_checkout_window_status_v1('ramanathapuram-city-center')->>'status',
  'paused', 'Explicit pilot pause closes the storefront even with an active operating window');
reset role;
set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000001';
select is(pg_temp.pilot_hold('3e000000-0000-4000-8000-000000000001', true),
  (select result from pilot_test_holds where label = 'legacy'),
  'Exact v1 retry still finds the existing hold while intake is paused');
select ok(public.release_checkout_v1(pg_temp.pilot_hold_id('legacy')), 'The v1 owner can release the hold during a pause');
reset role;

update zooget_private.pilot_checkout_policy set intake_enabled = true where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000007';
insert into pilot_test_holds values ('bound', pg_temp.pilot_hold('3e000000-0000-4000-8000-000000000007'));
select is((select result #>> '{delivery_address,address_line}' from pilot_test_holds where label = 'bound'),
  'Pilot fixture address', 'An admitted v2 hold stores the delivery address after capacity is released');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000001';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid(), true)$$, 'P0001', 'checkout_closed',
  'A v2 hold also consumes the last slot for v1 callers');
reset role;
select is((select checkout_window_id from zooget_private.checkout_reservations
    where id = pg_temp.pilot_hold_id('bound')),
  '2e000000-0000-4000-8000-000000000020'::uuid, 'The v2 hold persists the window it actually consumed');

update zooget_private.staging_checkout_windows set order_limit = 3
where window_id = '2e000000-0000-4000-8000-000000000020';
set local role authenticated;
insert into pilot_test_holds values ('unbound', pg_temp.pilot_hold(gen_random_uuid()));
do $$
declare
  v_hold uuid := pg_temp.pilot_hold_id('unbound');
begin
  perform public.accept_checkout_quote_v1(v_hold, (public.customer_checkout_quote_v1(v_hold)->>'quote_id')::uuid);
  perform set_config('request.jwt.claim.sub', pg_temp.pilot_buyer(7)::text, true);
  v_hold := pg_temp.pilot_hold_id('bound');
  perform public.accept_checkout_quote_v1(v_hold, (public.customer_checkout_quote_v1(v_hold)->>'quote_id')::uuid);
end;
$$;
reset role;
insert into zooget_private.staging_checkout_testers (user_id) values (pg_temp.pilot_buyer(1));
set local role service_role;
select throws_ok($$select * from public.place_staging_test_order_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'))$$, 'P0001', 'forbidden',
  'A staging roster entry cannot place a no-charge order in a designated database');
select throws_ok($$select * from public.staging_razorpay_checkout_attempt_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'), true)$$, 'P0001', 'forbidden',
  'A staging roster entry cannot open a Test Mode payment in a designated database');
select throws_ok($$select * from public.staging_razorpay_checkout_attempt_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'), false)$$, 'P0001', 'forbidden',
  'The staging gateway status endpoint also rejects designated requests');
select is((select status from public.prepare_checkout_payment_v1(pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'))),
  'pending', 'An admitted v2 hold can prepare a live-shaped payment');
select throws_ok($$select * from public.bind_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'), 'sandbox_order_PilotFixture', 2500, 'INR')$$,
  'P0001', 'forbidden', 'The first live binding rejects sandbox provider order IDs');
select is((select status from public.prepare_checkout_payment_v1(pg_temp.pilot_buyer(7), pg_temp.pilot_hold_id('bound'))),
  'pending', 'The second admitted v2 hold can prepare independently');
select is((select provider_order_id from public.bind_checkout_payment_v1(
    pg_temp.pilot_buyer(7), pg_temp.pilot_hold_id('bound'), 'order_PilotBoundFixture', 2500, 'INR')),
  'order_PilotBoundFixture', 'The first live binding accepts a Razorpay-shaped order ID');
reset role;

update zooget_private.checkout_payments set razorpay_test = true, pilot_quote_id = null
where reservation_id = pg_temp.pilot_hold_id('unbound');
set local role service_role;
select throws_ok($$select * from public.prepare_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'))$$, 'P0001', 'forbidden',
  'A marked Test Mode payment cannot be prepared for the designated pilot');
select throws_ok($$select * from public.bind_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'), 'order_PilotMarkedTest', 2500, 'INR')$$,
  'P0001', 'forbidden', 'A marked Test Mode payment cannot bind a superficially valid provider order');
reset role;
update zooget_private.checkout_payments p set razorpay_test = false, pilot_quote_id = q.quote_id
from zooget_private.pilot_checkout_quotes q
where p.reservation_id = pg_temp.pilot_hold_id('unbound') and q.reservation_id = p.reservation_id;

update zooget_private.pilot_checkout_invites set revoked_at = statement_timestamp()
where user_id = pg_temp.pilot_buyer(1);
set local role service_role;
select throws_ok($$select * from public.prepare_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'))$$, 'P0001', 'checkout_closed',
  'Preparing an existing pending attempt rechecks revocation');
select throws_ok($$select * from public.bind_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'), 'order_PilotRevoked', 2500, 'INR')$$,
  'P0001', 'checkout_closed', 'First binding also rechecks the invitation');
reset role;
update zooget_private.pilot_checkout_invites set revoked_at = null where user_id = pg_temp.pilot_buyer(1);

update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
set local role service_role;
select throws_ok($$select * from public.prepare_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'))$$, 'P0001', 'checkout_closed',
  'Pausing intake prevents re-preparing an existing unbound payment');
select throws_ok($$select * from public.bind_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'), 'order_PilotPaused', 2500, 'INR')$$,
  'P0001', 'checkout_closed', 'Pausing intake prevents the first binding of an existing unbound payment');
select is((select status from public.get_checkout_payment_v1(pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'))),
  'pending', 'Pausing leaves status lookup available for an existing unbound payment');
select throws_ok($$select * from public.prepare_checkout_payment_v1(
  pg_temp.pilot_buyer(7), pg_temp.pilot_hold_id('bound'))$$, 'P0001', 'checkout_closed',
  'An existing bound attempt cannot reopen pending payment during a pause');
select is((select provider_order_id from public.get_checkout_payment_v1(
  pg_temp.pilot_buyer(7), pg_temp.pilot_hold_id('bound'))),
  'order_PilotBoundFixture', 'Pausing leaves read-only status available for an existing bound payment');
select is((select provider_order_id from public.bind_checkout_payment_v1(
    pg_temp.pilot_buyer(7), pg_temp.pilot_hold_id('bound'), 'order_PilotBoundFixture', 2500, 'INR')),
  'order_PilotBoundFixture', 'An identical binding retry recovers the existing bound order during a pause');
reset role;

update zooget_private.pilot_checkout_policy set intake_enabled = true where hub_slug = 'ramanathapuram-city-center';
update zooget_private.staging_checkout_windows set ends_at = statement_timestamp() - interval '1 minute'
where window_id = '2e000000-0000-4000-8000-000000000020';
insert into zooget_private.staging_checkout_windows (window_id, hub_slug, starts_at, ends_at, order_limit)
values ('2e000000-0000-4000-8000-000000000021', 'ramanathapuram-city-center',
  statement_timestamp() - interval '30 seconds', statement_timestamp() + interval '1 hour', 3);
set local role anon;
select is(public.storefront_checkout_window_status_v1('ramanathapuram-city-center')->>'status',
  'open', 'An active successor window opens the storefront for new holds');
reset role;
set local role service_role;
select throws_ok($$select * from public.prepare_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'))$$, 'P0001', 'checkout_closed',
  'An existing pending payment cannot prepare against a different active window');
select throws_ok($$select * from public.bind_checkout_payment_v1(
  pg_temp.pilot_buyer(1), pg_temp.pilot_hold_id('unbound'), 'order_PilotWrongWindow', 2500, 'INR')$$,
  'P0001', 'checkout_closed', 'An existing pending payment cannot first bind against a different active window');
reset role;

create temporary table pilot_checkout_control_results (label text primary key, snapshot jsonb not null);
grant select, insert on pilot_checkout_control_results to authenticated;
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', pg_temp.pilot_buyer(6), 'admin', true),
  ('ramanathapuram-city-center', pg_temp.pilot_buyer(9), 'admin', false);

set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000009';
set local request.jwt.claims = '{"aal":"aal2"}';
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false,
  gen_random_uuid(), gen_random_uuid(), 'Staffed pilot pause')$$,
  'P0001', 'forbidden', 'Verified assurance alone does not let an inactive admin pause the pilot');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000006';
set local request.jwt.claims = '{"aal":"aal1"}';
select throws_ok($$select public.hub_checkout_control_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'Single-factor admins cannot read the paid checkout controls');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false,
  gen_random_uuid(), gen_random_uuid(), 'Staffed pilot pause')$$,
  '42501', 'mfa_required', 'Even an active pilot admin needs verified assurance to pause checkout');

set local request.jwt.claims = '{"aal":"aal2"}';
insert into pilot_checkout_control_results values ('open', public.hub_checkout_control_v1('ramanathapuram-city-center'));
insert into pilot_checkout_control_results
select 'paused', public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, (snapshot->>'revision')::uuid,
  '3e000000-0000-4000-8000-000000000021', '  Staffed pilot pause  ')
from pilot_checkout_control_results where label = 'open';
select ok((select snapshot->'checkout_enabled' = 'false'::jsonb and snapshot->'can_reopen' = 'true'::jsonb
  and snapshot->'history'->0->>'reason' = 'Staffed pilot pause'
  from pilot_checkout_control_results where label = 'paused'),
  'A verified city-center admin pauses the pilot and can see the resulting control snapshot');
select is((select public.hub_set_checkout_control_v1('ramanathapuram-city-center', false, (snapshot->>'revision')::uuid,
  '3e000000-0000-4000-8000-000000000021', 'Staffed pilot pause') from pilot_checkout_control_results where label = 'open'),
  (select snapshot from pilot_checkout_control_results where label = 'paused'),
  'An exact paid pause retry returns the existing snapshot even when its expected revision is now stale');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', true, (snapshot->>'revision')::uuid,
  gen_random_uuid(), 'Staffed pilot reopen') from pilot_checkout_control_results where label = 'open'$$,
  'P0001', 'stale_checkout_control', 'A different request cannot reopen with the revision from before the pause');
reset role;
select ok((select count(*) = 1 and bool_and(e.actor_id = pg_temp.pilot_buyer(6) and not e.checkout_enabled
  and e.reason = 'Staffed pilot pause' and e.resulting_revision = h.admin_revision)
  from zooget_private.checkout_control_events e join zooget_private.hubs h on h.slug = e.hub_slug),
  'The paid pause and its replay leave one audit row with the verified actor and resulting revision');

set local role anon;
select is(public.storefront_checkout_window_status_v1('ramanathapuram-city-center')->>'status',
  'paused', 'The manual pause closes shopper intake during the approved successor window');
set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000007';
set local request.jwt.claims = '{"aal":"aal1"}';
select throws_ok($$select pg_temp.pilot_hold(gen_random_uuid())$$, 'P0001', 'checkout_closed',
  'A currently invited buyer cannot reserve during the manual pause even with free operating capacity');

set local role service_role;
select is((select status from public.record_checkout_capture_v1(
    'order_PilotBoundFixture', 'pay_PilotBoundFixture', 2500, 'INR')), 'confirmed',
  'A previously bound live payment can settle after its window closes and an admin pauses the pilot');
select is((select status from public.record_checkout_capture_v1(
    'order_PilotBoundFixture', 'pay_PilotBoundFixture', 2500, 'INR')), 'confirmed',
  'Live capture replay after pause returns the original recorded result');
select is((select status from public.prepare_checkout_payment_v1(pg_temp.pilot_buyer(7), pg_temp.pilot_hold_id('bound'))),
  'confirmed', 'The completed payment is recoverable during a pilot pause');
reset role;
select is((select count(*) from zooget_private.checkout_orders where reservation_id = pg_temp.pilot_hold_id('bound')),
  1::bigint, 'The bound payment produces one order across capture retries');
select is((select count(*) from zooget_private.checkout_captures where provider_payment_id = 'pay_PilotBoundFixture'),
  1::bigint, 'The gateway replay records one live capture');
select is((select provider_order_id from zooget_private.checkout_payments
    where reservation_id = pg_temp.pilot_hold_id('unbound')), null,
  'Every refused first binding leaves the payment unbound');

update zooget_private.pilot_checkout_policy set window_revision = gen_random_uuid()
where hub_slug = 'ramanathapuram-city-center';
set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000006';
set local request.jwt.claims = '{"aal":"aal2"}';
select is(public.hub_checkout_control_v1('ramanathapuram-city-center')->'can_reopen', 'false'::jsonb,
  'The paid control snapshot reports that stale schedule approval blocks reopening');
select throws_ok($$select public.hub_set_checkout_control_v1('ramanathapuram-city-center', true,
  (snapshot->>'revision')::uuid, '3e000000-0000-4000-8000-000000000022', 'Staffed pilot reopen')
  from pilot_checkout_control_results where label = 'paused'$$,
  'P0001', 'service_area_unavailable', 'Even the current hub revision cannot reopen without an approved schedule revision');
reset role;
update zooget_private.pilot_checkout_policy p set window_revision = w.revision
from zooget_private.staging_checkout_window_policies w where w.hub_slug = p.hub_slug;

set local role authenticated;
insert into pilot_checkout_control_results
select 'reopened', public.hub_set_checkout_control_v1('ramanathapuram-city-center', true, (snapshot->>'revision')::uuid,
  '3e000000-0000-4000-8000-000000000022', 'Staffed pilot reopen')
from pilot_checkout_control_results where label = 'paused';
select ok((select snapshot->'checkout_enabled' = 'true'::jsonb and snapshot->'can_reopen' = 'true'::jsonb
  and jsonb_array_length(snapshot->'history') = 2 and snapshot->'history'->0->>'reason' = 'Staffed pilot reopen'
  from pilot_checkout_control_results where label = 'reopened'),
  'Once the schedule revision is approved, the verified admin reopens and records a separate audit event');
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000007';
set local request.jwt.claims = '{"aal":"aal1"}';
insert into pilot_test_holds values ('reopened', pg_temp.pilot_hold(gen_random_uuid()));
reset role;
select is((select checkout_window_id from zooget_private.checkout_reservations
  where id = pg_temp.pilot_hold_id('reopened')), '2e000000-0000-4000-8000-000000000021'::uuid,
  'After manual reopening the invited buyer reserves in the approved successor window');

select * from finish();
rollback;
