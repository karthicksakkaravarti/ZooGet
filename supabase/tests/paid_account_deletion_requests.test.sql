begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

create function pg_temp.deletion_id(n integer)
returns uuid language sql immutable as $$
  select ('f4540000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

create function pg_temp.deletion_phone(n integer)
returns text language sql immutable as $$
  select '+917' || lpad(n::text, 9, '0');
$$;

create function pg_temp.submit_deletion(n integer, p_session integer default null, p_phone integer default null,
  p_request integer default null, p_hash text default repeat('a',64))
returns table (status text, requested_at timestamptz)
language sql as $$
  select * from public.request_pilot_account_deletion_v1(pg_temp.deletion_id(n), pg_temp.deletion_id(coalesce(p_session,n) + 100),
    pg_temp.deletion_id(coalesce(p_request,n) + 200), p_hash, pg_temp.deletion_phone(coalesce(p_phone,n)));
$$;

select ok(has_function_privilege('service_role', 'public.request_pilot_account_deletion_v1(uuid,uuid,uuid,text,text)', 'execute')
  and has_function_privilege('service_role', 'public.pilot_account_deletion_request_status_v1(uuid,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.request_pilot_account_deletion_v1(uuid,uuid,uuid,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.pilot_account_deletion_request_status_v1(uuid,text)', 'execute'),
  'Request and proof status RPCs are service-only');
select ok((select bool_and(relrowsecurity) from pg_class where oid in (
  'zooget_private.pilot_account_deletion_requests'::regclass,'zooget_private.pilot_account_deletion_request_policies'::regclass))
  and not has_table_privilege('service_role', 'zooget_private.pilot_account_deletion_requests', 'select')
  and not has_table_privilege('authenticated', 'zooget_private.pilot_account_deletion_request_policies', 'select'),
  'Raw subject, policy and receipt hashes are private');

insert into auth.users (id, aud, role, phone, phone_confirmed_at, email, email_confirmed_at, encrypted_password)
select pg_temp.deletion_id(n), 'authenticated', 'authenticated',
  case when n = 1 then substring(pg_temp.deletion_phone(n) from 2) else pg_temp.deletion_phone(n) end,
  case when n <> 11 then now() - interval '1 day' end,
  case when n = 1 then 'fixture-linked@example.com' end,
  case when n = 1 then now() - interval '1 day' end,
  case when n = 1 then 'synthetic-password-hash' end
from generate_series(1, 14) n;

insert into auth.identities (provider_id, user_id, identity_data, provider, created_at, updated_at)
values ('synthetic-linked-email', pg_temp.deletion_id(1), '{"email":"fixture-linked@example.com"}', 'email', now(), now());
insert into auth.sessions (id, user_id, created_at, updated_at, not_after)
select pg_temp.deletion_id(n + 100), pg_temp.deletion_id(n), case when n = 8 then now() - interval '6 minutes' else now() end,
  now(), case when n = 10 then now() - interval '1 minute' end
from generate_series(1, 14) n;
insert into auth.mfa_amr_claims (id, session_id, created_at, updated_at, authentication_method)
select gen_random_uuid(), pg_temp.deletion_id(n + 100), now(),
  case when n = 9 then now() - interval '6 minutes' else now() end, case when n = 13 then 'password' else 'otp' end
from generate_series(1, 14) n;

select throws_ok($$select * from pg_temp.submit_deletion(1)$$, 'P0001', 'deletion_unavailable',
  'Request processing is closed in an undesignated environment');
select is((select count(*) from public.pilot_account_deletion_request_status_v1(pg_temp.deletion_id(201), repeat('a',64))),
  0::bigint, 'Undesignated status returns no receipt');

do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.deletion_id(7), 'admin', false, null),
  ('ramanathapuram-city-center', pg_temp.deletion_id(14), 'admin', true, null),
  ('ramanathapuram-city-center', pg_temp.deletion_id(14), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.deletion_id(14), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.deletion_id(14), 'rider', true, 'Synthetic delivery rider');

select is((select count(*) from zooget_private.pilot_account_deletion_request_policies), 0::bigint,
  'The migration contains no active or inactive policy seed');
select throws_ok($$select * from pg_temp.submit_deletion(1)$$, 'P0001', 'deletion_unavailable',
  'Fresh proof cannot enable unapproved request intake');
insert into zooget_private.pilot_account_deletion_request_policies (
  revision, approval_reference, customer_notice_url, deletion_timing_reference, approved_by, approved_at, active
) values (pg_temp.deletion_id(30), 'Synthetic approval', 'https://zooget.example/privacy', 'Synthetic owner-reviewed response procedure',
  pg_temp.deletion_id(14), clock_timestamp() + interval '1 hour', true);
select throws_ok($$select * from pg_temp.submit_deletion(1)$$, 'P0001', 'deletion_unavailable',
  'A future approval does not permit a request yet');
update zooget_private.pilot_account_deletion_request_policies set active = false where revision = pg_temp.deletion_id(30);
insert into zooget_private.pilot_account_deletion_request_policies (
  revision, approval_reference, customer_notice_url, deletion_timing_reference, approved_by, approved_at, active
) values (pg_temp.deletion_id(31), 'Synthetic current approval', 'https://zooget.example/privacy',
  'Synthetic current response procedure', pg_temp.deletion_id(14), clock_timestamp(), true);
select throws_ok($$update zooget_private.pilot_account_deletion_request_policies set deletion_timing_reference = 'New timing'
  where revision = pg_temp.deletion_id(31)$$, 'P0001', 'deletion_policy_immutable',
  'The approved response procedure cannot be rewritten in place');

set local role service_role;
select throws_ok($$select * from pg_temp.submit_deletion(1, p_session => 2)$$, 'P0001', 'recent_sign_in_required',
  'A different user session cannot open the operation');
select throws_ok($$select * from pg_temp.submit_deletion(1, p_phone => 2)$$, 'P0001', 'account_unavailable',
  'The trusted OTP-confirmed phone must still match the current Auth phone');
select throws_ok($$select * from pg_temp.submit_deletion(7)$$, 'P0001', 'account_unavailable',
  'An inactive former staff account cannot use the customer route');
select throws_ok($$select * from pg_temp.submit_deletion(14)$$, 'P0001', 'account_unavailable',
  'An active hub staff account cannot use the customer route');
select throws_ok($$select * from pg_temp.submit_deletion(8)$$, 'P0001', 'recent_sign_in_required',
  'Refresh cannot replace an old Auth session with fresh verification');
select throws_ok($$select * from pg_temp.submit_deletion(9)$$, 'P0001', 'recent_sign_in_required',
  'A recent session with an old OTP claim cannot finalize the request');
select throws_ok($$select * from pg_temp.submit_deletion(10)$$, 'P0001', 'recent_sign_in_required',
  'An expired same-owner session cannot request deletion');
select throws_ok($$select * from pg_temp.submit_deletion(11)$$, 'P0001', 'account_unavailable',
  'A phone must be currently confirmed');
select throws_ok($$select * from pg_temp.submit_deletion(13)$$, 'P0001', 'recent_sign_in_required',
  'A current password-only session is not fresh SMS evidence');
select throws_ok($$select * from pg_temp.submit_deletion(12, p_hash => repeat('A',64))$$, 'P0001', 'invalid_request',
  'Malformed receipt proof is rejected before opening any operation');
reset role;

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values (pg_temp.deletion_id(20), 'ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))',4326), true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', now() - interval '30 minutes', now() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
select w.hub_slug, true, z.id, z.admin_revision, w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug where z.id = pg_temp.deletion_id(20);
insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
select pg_temp.deletion_id(n), now() - interval '1 hour', now() + interval '1 hour' from generate_series(1,6) n;

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.deletion_id(21), 'synthetic-deletion-item', 'Synthetic deletion item', 'சோதனை பொருள்', '1 kg','pantry',true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', pg_temp.deletion_id(21), 2500, 20, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values (pg_temp.deletion_id(22), 'ramanathapuram-city-center', pg_temp.deletion_id(21), 'DELETE-FIXTURE', 'Synthetic supplier', 20,
  pg_temp.deletion_id(14));
insert into zooget_private.pilot_pricing_policies
  (revision,hub_slug,delivery_fee_paise,delivery_included_tax_paise,delivery_additional_tax_paise,approval_reference)
values (pg_temp.deletion_id(23),'ramanathapuram-city-center',500,0,25,'Synthetic pricing');
insert into zooget_private.pilot_product_prices
  (pricing_revision,product_id,unit_price_paise,included_tax_paise,additional_tax_paise)
values (pg_temp.deletion_id(23),pg_temp.deletion_id(21),2500,100,0);
update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.deletion_id(23);

create temporary table deletion_checkouts (buyer integer primary key, reservation_id uuid not null, quote_id uuid);
grant select, insert, update on deletion_checkouts to authenticated;
grant select on deletion_checkouts to service_role;
create function pg_temp.deletion_basket()
returns jsonb language sql immutable as $$
  select jsonb_build_array(jsonb_build_object('product_id',pg_temp.deletion_id(21),'quantity',1));
$$;

create function pg_temp.deletion_checkout(p_request uuid default gen_random_uuid())
returns uuid language sql as $$
  select reservation_id from public.reserve_checkout_v2(9.5,78.5,pg_temp.deletion_basket(),p_request,
    'Synthetic deletion street','Synthetic landmark');
$$;

create function pg_temp.deletion_reservation(n integer)
returns uuid language sql stable as $$
  select reservation_id from deletion_checkouts where buyer = n;
$$;
create function pg_temp.deletion_quote(n integer)
returns uuid language sql stable as $$
  select quote_id from deletion_checkouts where buyer = n;
$$;

set local role authenticated;
do $$
begin
  for n in 1..4 loop
    perform set_config('request.jwt.claim.sub',pg_temp.deletion_id(n)::text,true);
    insert into deletion_checkouts values (n,pg_temp.deletion_checkout(pg_temp.deletion_id(n + 300)),null);
    if n < 4 then
      update deletion_checkouts set quote_id = (public.customer_checkout_quote_v1(reservation_id)->>'quote_id')::uuid where buyer = n;
    end if;
    if n < 3 then
      perform public.accept_checkout_quote_v1(pg_temp.deletion_reservation(n),pg_temp.deletion_quote(n));
    end if;
  end loop;
end;
$$;
reset role;

set local role service_role;
select * from public.pilot_checkout_payment_attempt_v1(pg_temp.deletion_id(1),pg_temp.deletion_reservation(1),pg_temp.deletion_quote(1),true);
select * from public.pilot_bind_checkout_payment_v1(pg_temp.deletion_id(1),pg_temp.deletion_reservation(1),pg_temp.deletion_quote(1),'order_DeletionBound');
select * from public.pilot_checkout_payment_attempt_v1(pg_temp.deletion_id(2),pg_temp.deletion_reservation(2),pg_temp.deletion_quote(2),true);
reset role;

create temporary table deletion_results (buyer integer primary key, status text not null, requested_at timestamptz not null);
grant select, insert on deletion_results to service_role;
set local role service_role;
insert into deletion_results
select n,r.* from unnest(array[1,2,3,4,5,12]) n cross join lateral pg_temp.submit_deletion(n) r;
select is((select status from deletion_results where buyer = 12),'requested',
  'An existing confirmed phone customer with no purchases or invite can submit a request');
select is((select status from deletion_results where buyer = 1),'requested',
  'A paid order in progress and a linked email do not prevent recording this verified SMS request');
select is((select requested_at from pg_temp.submit_deletion(1)), (select requested_at from deletion_results where buyer = 1),
  'An exact retry returns the original server timestamp');
select throws_ok($$select * from pg_temp.submit_deletion(1, p_hash => repeat('b',64))$$,'P0001','request_conflict',
  'A changed hash cannot reuse an existing request ID');
select throws_ok($$select * from pg_temp.submit_deletion(6, p_request => 1)$$,'P0001','request_conflict',
  'A different verified customer cannot claim an existing operation ID even with the right hash');
select throws_ok($$select * from pg_temp.submit_deletion(1, p_request => 99)$$,'P0001','already_requested',
  'A different receipt cannot open a second operation for the same customer');
select is((select requested_at from public.pilot_account_deletion_request_status_v1(pg_temp.deletion_id(201),repeat('a',64))),
  (select requested_at from deletion_results where buyer = 1),'The original opaque proof reads status without an account bearer');
select ok((select (to_jsonb(s) - array['status','requested_at']) = '{}'::jsonb and status = 'requested'
  from public.pilot_account_deletion_request_status_v1(pg_temp.deletion_id(201),repeat('a',64)) s),
  'Receipt status discloses only request status and timestamp');
select is((select count(*) from public.pilot_account_deletion_request_status_v1(pg_temp.deletion_id(201),repeat('b',64))),
  0::bigint,'A wrong receipt proof is indistinguishable from an unknown request');
select throws_ok($$select * from public.pilot_checkout_payment_attempt_v1(
  pg_temp.deletion_id(2),pg_temp.deletion_reservation(2),pg_temp.deletion_quote(2),true)$$,
  'P0001','checkout_closed','A previously unbound attempt cannot restart checkout');
select throws_ok($$select * from public.pilot_bind_checkout_payment_v1(
  pg_temp.deletion_id(2),pg_temp.deletion_reservation(2),pg_temp.deletion_quote(2),'order_DeletionUnbound')$$,
  'P0001','checkout_closed','Deletion arriving between prepare and provider binding closes the first binding');
select is((select provider_order_id from public.pilot_bind_checkout_payment_v1(
  pg_temp.deletion_id(1),pg_temp.deletion_reservation(1),pg_temp.deletion_quote(1),'order_DeletionBound')),
  'order_DeletionBound','Replay of an existing provider order retains the exact binding');
select is((select status from public.pilot_checkout_payment_attempt_v1(
  pg_temp.deletion_id(1),pg_temp.deletion_reservation(1),pg_temp.deletion_quote(1),false)),
  'pending','Read-only reconciliation is available for previously bound checkout');
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(3)::text,true);
select throws_ok($$select public.accept_checkout_quote_v1(pg_temp.deletion_reservation(3),pg_temp.deletion_quote(3))$$,
  'P0001','checkout_closed','Previously offered terms cannot be newly accepted');
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(4)::text,true);
select throws_ok($$select public.customer_checkout_quote_v1(pg_temp.deletion_reservation(4))$$,
  'P0001','checkout_closed','An unquoted hold cannot obtain new quote terms');
select ok(public.release_checkout_v1(pg_temp.deletion_reservation(4)),'An owner can still release their own earlier hold');
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(5)::text,true);
select throws_ok($$select pg_temp.deletion_checkout()$$,'P0001','checkout_closed','Addressed checkout cannot create a new hold');
select throws_ok($$select * from public.reserve_checkout_v1(9.5,78.5,pg_temp.deletion_basket(),gen_random_uuid())$$,
  'P0001','checkout_closed','Legacy unaddressed entry point cannot bypass the buyer intake fence');
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(6)::text,true);
select ok(pg_temp.deletion_checkout() is not null,'Other invited buyers still have normal intake');
reset role;

set constraints zooget_private.register_pilot_payment_receipt_case immediate;
set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_DeletionBound','pay_DeletionBound',3025,'INR'),
  'acknowledged','Previously bound verified provider capture still produces the paid order');
select is(public.pilot_receive_razorpay_capture_v1('order_DeletionBound','pay_DeletionExtra',3025,'INR'),
  'refund_required','An extra verified capture still enters the existing refund path');
reset role;
create temporary table deletion_fulfillment as select id from zooget_private.checkout_orders where reservation_id = pg_temp.deletion_reservation(1);
grant select on deletion_fulfillment to authenticated;
set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(1)::text,true);
select is((select status from public.customer_open_pilot_order_support_v1((select id from deletion_fulfillment),'delivery',gen_random_uuid())),
  'open','Owner support remains available for the pending deletion account');
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(14)::text,true);
select set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
  jsonb_build_object('sub', auth.uid(), 'session_id', pg_temp.deletion_id(114)))::text, true);
select is((select status from public.advance_order_fulfillment_v1((select id from deletion_fulfillment),'start_picking',gen_random_uuid())),
  'picking','Staff fulfillment continues for the already accepted paid order');
select ok(public.confirm_pilot_picked_lot_v1((select id from deletion_fulfillment),pg_temp.deletion_id(21),'DELETE-FIXTURE'),
  'Staff can verify the previously paid physical lot');
select is((select status from public.advance_order_fulfillment_v1((select id from deletion_fulfillment),'pack',gen_random_uuid())),
  'packed','The already paid order can pack while the request is pending');
select is((select status from public.advance_order_fulfillment_v1(
  (select id from deletion_fulfillment),'assign_rider',gen_random_uuid(),pg_temp.deletion_id(14))),
  'packed','Dispatchers can still assign the paid order');
select is((select status from public.advance_order_fulfillment_v1((select id from deletion_fulfillment),'dispatch',gen_random_uuid())),
  'out_for_delivery','Existing paid delivery can be dispatched');
do $$
declare
  v_order uuid := (select id from deletion_fulfillment);
  v_pin text;
begin
  perform set_config('request.jwt.claim.sub',pg_temp.deletion_id(1)::text,true);
  v_pin := public.get_order_delivery_pin_v1(v_order);
  perform set_config('request.jwt.claim.sub',pg_temp.deletion_id(14)::text,true);
  perform set_config('request.jwt.claims', (coalesce(auth.jwt(), '{}'::jsonb) ||
    jsonb_build_object('sub', auth.uid(), 'session_id', pg_temp.deletion_id(114)))::text, true);
  if (select status from public.advance_order_fulfillment_v1(v_order,'deliver',gen_random_uuid(),null,v_pin))
    is distinct from 'delivered' then raise exception 'Existing paid delivery lost its original handoff'; end if;
end;
$$;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(1)::text,true);
select is(public.customer_pilot_order_receipt_v1((select id from deletion_fulfillment))->>'status',
  'delivered','The owner still sees the delivered receipt while the request is pending');
reset role;
select is((select r.status from zooget_private.pilot_payment_review_cases c cross join lateral
  public.pilot_capture_refund_v1(pg_temp.deletion_id(14),c.case_id,'prepare','Synthetic extra capture',pg_temp.deletion_id(91)) r
  where c.provider_payment_id = 'pay_DeletionExtra'),'pending','Approved staff can still prepare the extra capture refund');

update zooget_private.pilot_account_deletion_request_policies set active = false where revision = pg_temp.deletion_id(31);
set local role service_role;
select is((select status from public.pilot_account_deletion_request_status_v1(pg_temp.deletion_id(201),repeat('a',64))),
  'requested','Retiring the approval leaves prior receipt status intact');
select is((select status from pg_temp.submit_deletion(1)),'requested','Exact replay remains safe after approval retirement');
select throws_ok($$select * from pg_temp.submit_deletion(6)$$,'P0001','deletion_unavailable','Retired approval cannot accept a new operation');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(5)::text,true);
select throws_ok($$select pg_temp.deletion_checkout()$$,'P0001','checkout_closed',
  'Retiring request intake does not reopen checkout for an already pending buyer');
reset role;
select ok((select count(*) = 6 and bool_and(policy_revision = pg_temp.deletion_id(31))
  from zooget_private.pilot_account_deletion_requests),
  'Exactly one record per verified buyer pins the original approved procedure');
select ok(exists (select 1 from auth.users where id = pg_temp.deletion_id(1) and deleted_at is null)
  and exists (select 1 from auth.sessions where user_id = pg_temp.deletion_id(1))
  and exists (select 1 from zooget_private.checkout_delivery_addresses where reservation_id = pg_temp.deletion_reservation(1)),
  'Accepting a request does not erase Auth, revoke sessions, or change the existing paid address');

select * from finish();
rollback;
