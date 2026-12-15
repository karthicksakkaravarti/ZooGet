begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select ok((select bool_and(has_function_privilege('authenticated', rpc, 'execute')
    and not has_function_privilege('anon', rpc, 'execute') and not has_function_privilege('service_role', rpc, 'execute'))
  from unnest(array[
    'public.hub_fulfillment_v1(text)', 'public.hub_pilot_fulfillment_v1(text)',
    'public.advance_order_fulfillment_v1(uuid,text,uuid,uuid,text)',
    'public.reassign_staging_delivery_v1(uuid,uuid,uuid,uuid,text)',
    'public.reassign_pilot_delivery_v1(uuid,uuid,uuid,uuid,text)'
  ]) rpc), 'Queue, handoff and reassignment retain authenticated-only execution');
select ok((select bool_and(not has_function_privilege('authenticated', rpc, 'execute')
    and not has_function_privilege('anon', rpc, 'execute') and not has_function_privilege('service_role', rpc, 'execute'))
  from unnest(array[
    'zooget_private.require_fulfillment_session(timestamptz)', 'zooget_private.finish_fulfillment_session()',
    'zooget_private.hub_fulfillment_v1(text)', 'zooget_private.advance_order_fulfillment_v1(uuid,text,uuid,uuid,text)',
    'zooget_private.reassign_delivery(uuid,uuid,uuid,uuid,text,boolean)'
  ]) rpc), 'No caller can directly execute a helper, private queue or unguarded mutation');

create function pg_temp.fid(n integer) returns uuid language sql immutable as $$
  select ('45800000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;
-- Match PostgREST, using a single signed-claims object, no legacy subject setting.
create function pg_temp.login(n integer, p_session integer, p_aal text default 'aal1')
returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', jsonb_build_object(
    'sub', pg_temp.fid(n), 'session_id', pg_temp.fid(p_session), 'role', 'authenticated', 'aal', p_aal
  )::text, true);
end;
$$;
create function pg_temp.queue() returns jsonb language sql stable as $$
  select public.hub_fulfillment_v1('ramanathapuram-city-center');
$$;
create temporary table handoff (order_id uuid primary key, pin text);
grant select on handoff to authenticated;
create function pg_temp.step(p_action text, p_request integer, p_pin text default null)
returns text language sql as $$
  select coalesce(f.error_code, f.status) from public.advance_order_fulfillment_v1(
    (select order_id from handoff), p_action, pg_temp.fid(p_request),
    case when p_action='assign_rider' then pg_temp.fid(3) end, p_pin) f;
$$;
create function pg_temp.replace_rider() returns uuid language sql as $$
  select (public.reassign_staging_delivery_v1((select order_id from handoff),
    pg_temp.fid(3), pg_temp.fid(4), pg_temp.fid(26), 'Test shift change')->>'rider_id')::uuid;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.fid(n), '918458' || lpad(n::text, 6, '0'), now() from generate_series(1, 5) n;
insert into auth.sessions (id, user_id, created_at, updated_at)
select pg_temp.fid(n+10), pg_temp.fid(n), now(), now() from generate_series(1, 5) n;
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.fid(2), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.fid(2), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.fid(3), 'rider', true, 'First rider'),
  ('ramanathapuram-city-center', pg_temp.fid(4), 'rider', true, 'Next rider');
insert into zooget_private.staging_checkout_testers (user_id) values (pg_temp.fid(1));
update zooget_private.hubs set enabled=true, checkout_enabled=true where slug='ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))',4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.fid(6), 'session-fixture', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', pg_temp.fid(6), 2500, 5, true);
select pg_temp.login(1,11);
do $$
declare
  v_reservation uuid;
begin
  select reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5,78.5,
    jsonb_build_array(jsonb_build_object('product_id', pg_temp.fid(6), 'quantity', 1)), gen_random_uuid(),
    'Private drop-off', 'Fixture only');
  insert into handoff (order_id) select order_id from public.place_staging_test_order_v1(pg_temp.fid(1), v_reservation);
end;
$$;

set local role authenticated;
select pg_temp.login(5,15);
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'A valid session alone grants no queue access');
select pg_temp.login(2,13);
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'A borrowed session cannot read the queue');
select throws_ok($$select pg_temp.step('start_picking',21)$$, 'P0001', 'forbidden', 'A borrowed session cannot pick');
select pg_temp.login(2,null);
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'No session id means no staff access');
set local request.jwt.claims = '{"sub":"45800000-0000-4000-8000-000000000002","session_id":"bogus",
  "user_metadata":{"session_id":"45800000-0000-4000-8000-000000000012"}}';
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'Malformed session id cannot fall back to user metadata');
set local request.jwt.claims = '{"sub":"invalid","session_id":"45800000-0000-4000-8000-000000000012"}';
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'Malformed subject fails closed');
select pg_temp.login(2,12);
select ok(pg_temp.queue()->'roles'='["dispatcher","picker"]'::jsonb, 'Valid signed staff session retains both roles');
select is(pg_temp.step('start_picking',21),'picking','Authorized picking is preserved');
reset role;

savepoint blocked_account;
update auth.users set banned_until=clock_timestamp()+interval '1 hour' where id=pg_temp.fid(2);
set local role authenticated;
select throws_ok($$select pg_temp.step('pack',22)$$, 'P0001', 'forbidden', 'Suspended actor cannot pack');
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'Suspended actor cannot read a destination');
rollback to blocked_account;
savepoint deleted_account;
update auth.users set deleted_at=now() where id=pg_temp.fid(2);
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'Soft-deleted actor cannot read the queue');
rollback to deleted_account;
savepoint anonymous_account;
update auth.users set is_anonymous=true where id=pg_temp.fid(2);
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'Anonymous Auth identity cannot operate as staff');
rollback to anonymous_account;
savepoint future_session;
update auth.sessions set created_at=clock_timestamp()+interval '1 day' where id=pg_temp.fid(12);
select throws_ok($$select pg_temp.queue()$$, 'P0001', 'forbidden', 'A future session cannot authorize staff');
rollback to future_session;
set local role authenticated;
select is(pg_temp.step('pack',22),'packed','Valid session can pack');
reset role;

update auth.sessions set not_after=now() where id=pg_temp.fid(12);
set local role authenticated;
select throws_ok($$select pg_temp.step('pack',22)$$, 'P0001', 'forbidden', 'Expiry blocks exact replay of a committed transition');
select throws_ok($$select pg_temp.step('assign_rider',23)$$, 'P0001', 'forbidden', 'Expiry blocks rider assignment');
reset role;
update auth.sessions set not_after=null where id=pg_temp.fid(12);
set local role authenticated;
select is(pg_temp.step('assign_rider',23),'packed','The authorized dispatcher can assign after session recovery');
reset role;

-- A test-only hook expires the real fixture session after each side effect.
-- The outer guard must undo the entire statement, including PIN state.
create function pg_temp.expire_actor() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update auth.sessions set not_after=clock_timestamp() where id=(auth.jwt()->>'session_id')::uuid;
  return new;
end;
$$;
create trigger expire_after_step after insert on zooget_private.order_fulfillment_requests
for each row execute function pg_temp.expire_actor();
set local role authenticated;
select throws_ok($$select pg_temp.step('dispatch',24)$$,'P0001','forbidden','Expiry during dispatch aborts the transition');
reset role;
select ok((select status='packed' and rider_id=pg_temp.fid(3) from zooget_private.checkout_orders join handoff on id=order_id)
  and not exists (select 1 from zooget_private.order_delivery_challenges join handoff using (order_id))
  and not exists (select 1 from zooget_private.order_fulfillment_requests where request_id=pg_temp.fid(24)),
  'Aborted dispatch leaves no order, PIN or replay mutation');
drop trigger expire_after_step on zooget_private.order_fulfillment_requests;
set local role authenticated;
select is(pg_temp.step('dispatch',24),'out_for_delivery','A valid retry using the original id succeeds');
select pg_temp.login(1,11);
reset role;
update handoff set pin=public.get_order_delivery_pin_v1(order_id);
set local role authenticated;
select pg_temp.login(3,13);
select ok(pg_temp.queue()#>>'{orders,0,delivery_address,address_line}'='Private drop-off',
  'Assigned rider keeps the existing address while the session is active');
reset role;
delete from auth.sessions where id=pg_temp.fid(13);
set local role authenticated;
select throws_ok($$select pg_temp.queue()$$,'P0001','forbidden','A signed-out rider loses the address and coordinates immediately');
select throws_ok($$select pg_temp.step('deliver',25,(select pin from handoff))$$,
  'P0001','forbidden','A revoked rider cannot use the valid PIN');
select pg_temp.login(2,13);
select throws_ok($$select pg_temp.replace_rider()$$,'P0001','forbidden','Missing session cannot rotate the challenge');
select pg_temp.login(2,12);
reset role;
create trigger expire_after_swap after insert on zooget_private.delivery_reassignment_requests
for each row execute function pg_temp.expire_actor();
set local role authenticated;
select throws_ok($$select pg_temp.replace_rider()$$,'P0001','forbidden','Expiry during reassignment aborts rotation');
reset role;
select ok((select rider_id=pg_temp.fid(3) from zooget_private.checkout_orders join handoff on id=order_id)
  and (select c.pin=h.pin and c.failed_attempts=0 from zooget_private.order_delivery_challenges c join handoff h using(order_id))
  and not exists (select 1 from zooget_private.delivery_reassignment_requests where request_id=pg_temp.fid(26)),
  'Aborted reassignment leaves original rider, PIN and attempt budget intact');
drop trigger expire_after_swap on zooget_private.delivery_reassignment_requests;
set local role authenticated;
select is(pg_temp.replace_rider(),pg_temp.fid(4),'Fresh dispatcher can still reassign and rotate the PIN');
select pg_temp.login(2,null);
select throws_ok($$select pg_temp.replace_rider()$$,'P0001','forbidden','Reassignment replay requires a fresh session');
select pg_temp.login(1,11);
reset role;
update handoff set pin=public.get_order_delivery_pin_v1(order_id);
create trigger expire_after_handoff after insert on zooget_private.order_fulfillment_requests
for each row execute function pg_temp.expire_actor();
set local role authenticated;
select pg_temp.login(4,14);
select throws_ok($$select pg_temp.step('deliver',27,'bad')$$,'P0001','forbidden','Post-check covers a rejected PIN too');
select throws_ok($$select pg_temp.step('deliver',28,(select pin from handoff))$$,
  'P0001','forbidden','Expiry during successful handoff rolls back the confirmation');
reset role;
select ok((select c.pin=h.pin and c.failed_attempts=0 from zooget_private.order_delivery_challenges c join handoff h using(order_id))
  and (select status='out_for_delivery' from zooget_private.checkout_orders join handoff on id=order_id)
  and not exists (select 1 from zooget_private.order_fulfillment_requests where request_id in (pg_temp.fid(27),pg_temp.fid(28))),
  'No attempt consumed, challenge deleted, order completed or replay recorded for an expired rider');
drop trigger expire_after_handoff on zooget_private.order_fulfillment_requests;
set local role authenticated;
select is(pg_temp.step('deliver',28,(select pin from handoff)),'delivered','Current rider with valid PIN still completes delivery');
reset role;
delete from auth.sessions where id=pg_temp.fid(14);
set local role authenticated;
select throws_ok($$select pg_temp.step('deliver',28,(select pin from handoff))$$,
  'P0001','forbidden','Signed-out rider cannot replay a committed PIN handoff');
reset role;
insert into auth.sessions (id,user_id,created_at,updated_at) values (pg_temp.fid(16),pg_temp.fid(4),now(),now());
set local role authenticated;
select pg_temp.login(4,16);
select is(pg_temp.step('deliver',28,(select pin from handoff)),'delivered',
  'A new valid session for the same actor may safely retry a lost response');

-- Simulate the existing designation check in this rollback-only transaction.
reset role;
insert into zooget_private.production_pilot_deployment default values;
set local role authenticated;
select pg_temp.login(2,12);
select throws_ok($$select public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')$$,
  '42501','mfa_required','Valid paid operators still require MFA');
select pg_temp.login(2,13,'aal2');
select throws_ok($$select public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')$$,
  'P0001','forbidden','Elevated assurance cannot replace an active session on the paid queue');
select throws_ok($$select public.reassign_pilot_delivery_v1(gen_random_uuid(),pg_temp.fid(3),pg_temp.fid(4),
  gen_random_uuid(),'Test shift change')$$,'P0001','forbidden','Paid reassignment needs a session as well as MFA');
select pg_temp.login(2,12,'aal2');
select ok(public.hub_pilot_fulfillment_v1('ramanathapuram-city-center')->'roles'='["dispatcher","picker"]'::jsonb,
  'Verified staff retain the same paid queue roles');

select * from finish();
rollback;
