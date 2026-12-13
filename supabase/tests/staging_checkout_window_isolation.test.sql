begin;
set transaction isolation level repeatable read;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(1);

insert into auth.users (id) values ('1e000000-0000-4000-8000-000000000001');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', '1e000000-0000-4000-8000-000000000001', 'admin', true);

set local role authenticated;
set local request.jwt.claim.sub = '1e000000-0000-4000-8000-000000000001';
select throws_ok($$select public.hub_update_checkout_windows_v1(
  'ramanathapuram-city-center', 'enable',
  (public.hub_checkout_windows_v1('ramanathapuram-city-center')->>'revision')::uuid,
  gen_random_uuid(), 'Activate the scheduled checkout window', null, null, null, null
)$$, '0A000', 'Checkout window updates require READ COMMITTED isolation',
  'Activation rejects an isolation level that could hide a newly committed legacy hold');
reset role;

select * from finish();
rollback;
