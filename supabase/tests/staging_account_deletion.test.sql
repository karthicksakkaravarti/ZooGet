begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(37);

create function pg_temp.deletion_test_user(n integer)
returns uuid language sql immutable as $$
  select ('1f000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.deletion_test_session(n integer)
returns uuid language sql immutable as $$
  select ('2f000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.deletion_test_request(n integer)
returns uuid language sql immutable as $$
  select ('3f000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.deletion_test_hold(n integer)
returns uuid language sql immutable as $$
  select ('4f000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.delete_fixture(n integer, proof text default repeat('a', 64))
returns text language sql as $$
  select public.staging_delete_disposable_account_v1(pg_temp.deletion_test_user(n), pg_temp.deletion_test_session(n),
    pg_temp.deletion_test_request(n), proof)
$$;

select ok(has_function_privilege('service_role', 'public.staging_delete_disposable_account_v1(uuid,uuid,uuid,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.staging_disposable_account_deletion_status_v1(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.staging_delete_disposable_account_v1(uuid,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.staging_disposable_account_deletion_status_v1(uuid,text)', 'EXECUTE'),
  'Both deletion and receipt RPCs are service-only');
select ok((select bool_and(relrowsecurity) from pg_class where oid in (
    'zooget_private.staging_account_deletion_testers'::regclass, 'zooget_private.staging_account_deletion_receipts'::regclass))
  and not has_table_privilege('service_role', 'zooget_private.staging_account_deletion_receipts', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.staging_account_deletion_testers', 'INSERT'),
  'Receipts and operator enrollment are private and have no service table grants');

insert into auth.users (id, aud, role, email, email_confirmed_at, encrypted_password, raw_app_meta_data)
select pg_temp.deletion_test_user(n), 'authenticated', 'authenticated',
  case when n = 4 then 'retained-customer@example.com'
    else 'zooget-deletion-' || lpad(to_hex(n), 16, '0') || '@example.com' end,
  now(), 'synthetic-test-password-hash', jsonb_build_object('provider', 'email', 'providers', jsonb_build_array('email'),
    'zooget_deletion_rehearsal', n <> 3)
from generate_series(1, 18) n;

insert into auth.identities (provider_id, user_id, identity_data, provider, created_at, updated_at)
select u.id::text, u.id, jsonb_build_object('sub', u.id, 'email', u.email, 'email_verified', true), 'email', now(), now()
from auth.users u where u.id between pg_temp.deletion_test_user(1) and pg_temp.deletion_test_user(18);
insert into auth.identities (provider_id, user_id, identity_data, provider, created_at, updated_at)
values ('deletion-other-provider', pg_temp.deletion_test_user(14), '{"sub":"deletion-other-provider"}', 'google', now(), now());

insert into auth.sessions (id, user_id, created_at, updated_at, not_after)
select pg_temp.deletion_test_session(n), pg_temp.deletion_test_user(n),
  case when n = 5 then now() - interval '6 minutes' else now() end, now(),
  case when n = 13 then now() - interval '1 second' end
from generate_series(1, 18) n;
insert into auth.mfa_amr_claims (id, session_id, created_at, updated_at, authentication_method)
select gen_random_uuid(), pg_temp.deletion_test_session(n), now(), now(), case when n = 12 then 'otp' else 'password' end
from generate_series(1, 18) n;

insert into zooget_private.staging_account_deletion_testers (user_id)
select pg_temp.deletion_test_user(n) from generate_series(1, 18) n where n <> 2;
insert into zooget_private.staging_checkout_testers (user_id) values (pg_temp.deletion_test_user(6));
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', pg_temp.deletion_test_user(7), 'dispatcher', false);

insert into storage.buckets (id, name, owner_id)
values ('deletion-fixture-owned', 'deletion-fixture-owned', pg_temp.deletion_test_user(11)::text),
  ('deletion-fixture-system', 'deletion-fixture-system', null);
insert into storage.objects (bucket_id, name, owner_id)
values ('deletion-fixture-system', 'synthetic-object', pg_temp.deletion_test_user(10)::text);
insert into storage.s3_multipart_uploads (id, upload_signature, bucket_id, key, version, owner_id)
values ('deletion-fixture-multipart', 'synthetic', 'deletion-fixture-system', 'synthetic-upload', '1',
  pg_temp.deletion_test_user(18)::text);

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('5f000000-0000-4000-8000-000000000001', 'deletion-fixture-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', '5f000000-0000-4000-8000-000000000001', 2500, 20, true);

insert into zooget_private.checkout_reservations
  (id, user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at, released_at)
select pg_temp.deletion_test_hold(n), pg_temp.deletion_test_user(n), 'ramanathapuram-city-center', gen_random_uuid(),
  9.5, 78.5, 2500, '[]', now() - interval '20 minutes',
  case when n = 8 then now() + interval '20 minutes' else now() - interval '10 minutes' end,
  case when n in (1, 16) then now() - interval '15 minutes' end
from unnest(array[1,8,9,15,16]) n;
insert into zooget_private.checkout_reservation_items (reservation_id, product_id, quantity)
values (pg_temp.deletion_test_hold(1), '5f000000-0000-4000-8000-000000000001', 1);
insert into zooget_private.checkout_delivery_addresses (reservation_id, address_line, landmark)
values (pg_temp.deletion_test_hold(1), 'Synthetic 1', 'Synthetic landmark'),
  (pg_temp.deletion_test_hold(15), 'Synthetic 15', 'Synthetic landmark');
insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, provider_order_id, razorpay_test)
values (pg_temp.deletion_test_hold(9), 'ZG-Deletion9', 2500, null, true),
  (pg_temp.deletion_test_hold(16), 'ZG-Deletion16', 2500, 'order_Deletion16', true);
insert into zooget_private.checkout_captures (provider_payment_id, reservation_id, amount_paise, currency, disposition)
values ('pay_Deletion16', pg_temp.deletion_test_hold(16), 2500, 'INR', 'confirmed');
insert into zooget_private.checkout_orders (id, reservation_id, hub_slug, subtotal_paise, items, created_at)
values ('6f000000-0000-4000-8000-000000000001', pg_temp.deletion_test_hold(16), 'ramanathapuram-city-center', 2500, '[]', now());
insert into zooget_private.order_support_tickets (order_id, request_id, category)
values ('6f000000-0000-4000-8000-000000000001', gen_random_uuid(), 'delivery');

set local role authenticated;
select throws_ok($$select pg_temp.delete_fixture(1)$$, '42501',
  'permission denied for function staging_delete_disposable_account_v1', 'Customer cannot call the underlying deletion RPC');
reset role;
set local role service_role;
select is(pg_temp.delete_fixture(2), 'account_unavailable', 'An unenrolled account cannot be deleted');
select is(pg_temp.delete_fixture(3), 'account_unavailable', 'Auth-admin marker is required');
select is(pg_temp.delete_fixture(4), 'account_unavailable', 'Enrollment cannot delete a nonsynthetic address');
select is(pg_temp.delete_fixture(5), 'recent_sign_in_required', 'An old session cannot authorize deletion');
select is(public.staging_delete_disposable_account_v1(pg_temp.deletion_test_user(1), pg_temp.deletion_test_session(2),
  pg_temp.deletion_test_request(1), repeat('a',64)), 'recent_sign_in_required', 'Another user session is not valid proof');
select is(pg_temp.delete_fixture(6), 'account_in_use', 'Existing checkout tester is excluded');
select is(pg_temp.delete_fixture(7), 'account_in_use', 'Inactive staff membership still excludes deletion');
select is(pg_temp.delete_fixture(8), 'account_in_use', 'A current hold blocks deletion');
select is(pg_temp.delete_fixture(9), 'account_in_use', 'Even an unbound payment on an expired hold blocks deletion');
select is(pg_temp.delete_fixture(10), 'account_in_use', 'An owned Storage object blocks deletion');
select is(pg_temp.delete_fixture(11), 'account_in_use', 'An owned Storage bucket blocks deletion');
select is(pg_temp.delete_fixture(18), 'account_in_use', 'An owned in-progress Storage upload blocks deletion');
select is(pg_temp.delete_fixture(12), 'recent_sign_in_required', 'A recent OTP session does not prove password sign-in');
select is(pg_temp.delete_fixture(13), 'recent_sign_in_required', 'Explicitly expired Auth session is rejected');
select is(pg_temp.delete_fixture(14), 'account_unavailable', 'A linked OAuth identity excludes the fixture');
select is(pg_temp.delete_fixture(16), 'account_in_use', 'A paid order and support history block deletion');
select is(pg_temp.delete_fixture(1, repeat('A',64)), 'account_unavailable', 'Deletion only accepts a lowercase proof digest');
select is(public.staging_disposable_account_deletion_status_v1(pg_temp.deletion_test_request(1), repeat('a',64)), false,
  'Uncommitted or failed deletion never produces a successful receipt');
reset role;

create table public.deletion_test_unknown_cascade (user_id uuid references auth.users (id) on delete cascade);
insert into public.deletion_test_unknown_cascade values (pg_temp.deletion_test_user(17));
set local role service_role;
select is(pg_temp.delete_fixture(17), 'account_in_use', 'A future application cascade fails closed');
reset role;
drop table public.deletion_test_unknown_cascade;

set local role service_role;
select is(pg_temp.delete_fixture(1), 'deleted', 'Confirmed disposable account and its released hold are deleted');
select is(pg_temp.delete_fixture(1), 'deleted', 'Exact retry after account removal returns the original result');
select is(pg_temp.delete_fixture(1, repeat('b',64)), 'request_conflict', 'A consumed request cannot be replayed with a different proof');
select is(public.staging_delete_disposable_account_v1(pg_temp.deletion_test_user(15), pg_temp.deletion_test_session(15),
  pg_temp.deletion_test_request(1), repeat('a',64)), 'deleted', 'A completed proof cannot delete a different account');
select is(public.staging_disposable_account_deletion_status_v1(pg_temp.deletion_test_request(1), repeat('a',64)), true,
  'Correct receipt proof confirms deletion without the deleted session');
select is(public.staging_disposable_account_deletion_status_v1(pg_temp.deletion_test_request(1), repeat('b',64)), false,
  'Incorrect proof does not confirm deletion');
select is(public.staging_disposable_account_deletion_status_v1(pg_temp.deletion_test_request(2), repeat('a',64)), false,
  'Proof cannot confirm a different request');
select is(pg_temp.delete_fixture(15, repeat('c',64)), 'deleted', 'Expired hold with no payment does not prevent deletion');
reset role;

select ok(not exists (select 1 from auth.users where id in (pg_temp.deletion_test_user(1), pg_temp.deletion_test_user(15)))
  and not exists (select 1 from auth.sessions where user_id in (pg_temp.deletion_test_user(1), pg_temp.deletion_test_user(15)))
  and not exists (select 1 from auth.identities where user_id in (pg_temp.deletion_test_user(1), pg_temp.deletion_test_user(15)))
  and not exists (select 1 from auth.mfa_amr_claims where session_id in (pg_temp.deletion_test_session(1), pg_temp.deletion_test_session(15))),
  'Successful deletion removes only fixture Auth identity, sessions and password AMR');
select ok(not exists (select 1 from zooget_private.staging_account_deletion_testers
    where user_id in (pg_temp.deletion_test_user(1), pg_temp.deletion_test_user(15)))
  and not exists (select 1 from zooget_private.checkout_reservations where id in (pg_temp.deletion_test_hold(1), pg_temp.deletion_test_hold(15)))
  and not exists (select 1 from zooget_private.checkout_reservation_items where reservation_id = pg_temp.deletion_test_hold(1))
  and not exists (select 1 from zooget_private.checkout_delivery_addresses
    where reservation_id in (pg_temp.deletion_test_hold(1), pg_temp.deletion_test_hold(15))),
  'Enrollment, inactive hold, quantities and transient personal address cascade with the fixture');
select is((select count(*) from auth.users u where u.id between pg_temp.deletion_test_user(1) and pg_temp.deletion_test_user(18)),
  16::bigint, 'Every blocked fixture retains its account');
select ok((select count(*) = 2 from zooget_private.checkout_payments where receipt in ('ZG-Deletion9', 'ZG-Deletion16'))
  and exists (select 1 from zooget_private.checkout_captures where provider_payment_id = 'pay_Deletion16')
  and exists (select 1 from zooget_private.checkout_orders where id = '6f000000-0000-4000-8000-000000000001')
  and exists (select 1 from zooget_private.order_support_tickets where order_id = '6f000000-0000-4000-8000-000000000001')
  and (select available_units = 20 from zooget_private.hub_catalog where product_id = '5f000000-0000-4000-8000-000000000001'),
  'Orders, payment, capture, support and stock evidence are preserved');
select ok(exists (select 1 from zooget_private.staging_checkout_testers where user_id = pg_temp.deletion_test_user(6))
  and exists (select 1 from zooget_private.hub_staff_memberships where user_id = pg_temp.deletion_test_user(7))
  and exists (select 1 from storage.objects where owner_id = pg_temp.deletion_test_user(10)::text)
  and exists (select 1 from storage.buckets where owner_id = pg_temp.deletion_test_user(11)::text)
  and exists (select 1 from storage.s3_multipart_uploads where owner_id = pg_temp.deletion_test_user(18)::text),
  'Existing staff, test enrollment, and Storage ownership are unchanged');
select is((select count(*) from zooget_private.staging_account_deletion_receipts), 2::bigint,
  'Only successful distinct requests leave receipts');
select is((select array_agg(k order by k) from zooget_private.staging_account_deletion_receipts r
  cross join lateral jsonb_object_keys(to_jsonb(r)) k where r.request_id = pg_temp.deletion_test_request(1)),
  array['deleted_at','receipt_hash','request_id'], 'Completed receipt records only the time, opaque request and proof digest');

select * from finish();
rollback;
