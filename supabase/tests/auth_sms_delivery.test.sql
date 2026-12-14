begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(22);

select ok(has_function_privilege('service_role', 'public.claim_auth_sms_delivery_v1(text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.finish_auth_sms_delivery_v1(text, boolean)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.claim_auth_sms_delivery_v1(text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.finish_auth_sms_delivery_v1(text, boolean)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.claim_auth_sms_delivery_v1(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.finish_auth_sms_delivery_v1(text, boolean)', 'EXECUTE'),
  'Both SMS replay RPCs require the service role');
select ok((select relrowsecurity from pg_class where oid = 'zooget_private.auth_sms_deliveries'::regclass)
  and not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name)
    where has_table_privilege(role_name, 'zooget_private.auth_sms_deliveries', 'SELECT, INSERT, UPDATE, DELETE')
  ), 'No API role has direct ledger access');
select is((select array_agg(attname::text order by attnum) from pg_attribute
  where attrelid = 'zooget_private.auth_sms_deliveries'::regclass and attnum > 0 and not attisdropped),
  array['event_hash', 'created_at', 'state'], 'The ledger stores only the digest, creation time and state');

set local role authenticated;
select throws_ok($$select public.claim_auth_sms_delivery_v1(repeat('a', 64))$$, '42501',
  'permission denied for function claim_auth_sms_delivery_v1', 'Customers cannot create claims');
reset role;
set local role anon;
select throws_ok($$select public.finish_auth_sms_delivery_v1(repeat('a', 64), true)$$, '42501',
  'permission denied for function finish_auth_sms_delivery_v1', 'Anonymous callers cannot finish a claim');
reset role;

set local role service_role;
select throws_ok($$select public.claim_auth_sms_delivery_v1(repeat('A', 64))$$, '22023',
  'invalid_request', 'Uppercase event digests are rejected');
select throws_ok($$select public.claim_auth_sms_delivery_v1(repeat('a', 63))$$, '22023',
  'invalid_request', 'Short event digests are rejected');
select throws_ok($$select public.finish_auth_sms_delivery_v1(null, true)$$, '22023',
  'invalid_request', 'Finishing requires a valid event digest');
select throws_ok($$select public.finish_auth_sms_delivery_v1(repeat('a', 64), null)$$, '22023',
  'invalid_request', 'Finishing requires an explicit result');
select is(public.finish_auth_sms_delivery_v1(repeat('a', 64), true), false, 'An unknown digest cannot finish');
select is(public.claim_auth_sms_delivery_v1(repeat('a', 64)), 'claimed', 'The first request claims the event');
select is(public.claim_auth_sms_delivery_v1(repeat('a', 64)), 'processing', 'A duplicate cannot claim an open event');
select is(public.finish_auth_sms_delivery_v1(repeat('a', 64), true), true, 'The first successful send finishes the event');
select is(public.finish_auth_sms_delivery_v1(repeat('a', 64), true), true, 'The same successful finish is idempotent');
select is(public.finish_auth_sms_delivery_v1(repeat('a', 64), false), false, 'A conflicting finish cannot replace success');
select is(public.claim_auth_sms_delivery_v1(repeat('a', 64)), 'sent', 'The hook can recognize a sent replay');
select is(public.claim_auth_sms_delivery_v1(repeat('b', 64)), 'claimed', 'A distinct event can be claimed');
select ok(public.finish_auth_sms_delivery_v1(repeat('b', 64), false)
  and public.finish_auth_sms_delivery_v1(repeat('b', 64), false),
  'A failed send is terminal and repeating the same finish succeeds');
select is(public.finish_auth_sms_delivery_v1(repeat('b', 64), true), false, 'A conflicting finish cannot replace failure');
select is(public.claim_auth_sms_delivery_v1(repeat('b', 64)), 'failed', 'The hook can recognize a failed replay');
reset role;

insert into zooget_private.auth_sms_deliveries (event_hash, created_at, state)
select lpad(to_hex(n), 64, '0'), clock_timestamp() - interval '25 hours' + n * interval '1 second',
  case n % 3 when 0 then 'sent' when 1 then 'processing' else 'failed' end
from generate_series(1, 101) n;
insert into zooget_private.auth_sms_deliveries (event_hash, created_at, state)
values (repeat('c', 64), clock_timestamp() - interval '23 hours', 'sent');

set local role service_role;
select is(public.claim_auth_sms_delivery_v1(repeat('d', 64)), 'claimed', 'Cleanup runs as part of a normal claim');
reset role;
select ok((select count(*) = 1 from zooget_private.auth_sms_deliveries where event_hash like '0000%')
  and exists (select 1 from zooget_private.auth_sms_deliveries where event_hash = lpad(to_hex(101), 64, '0'))
  and exists (select 1 from zooget_private.auth_sms_deliveries where event_hash = repeat('c', 64)),
  'One claim prunes at most 100 of the oldest rows and preserves events under 24 hours old');

select * from finish();
rollback;
