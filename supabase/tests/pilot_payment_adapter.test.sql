begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(41);

select ok((select bool_and(has_function_privilege('service_role', f.signature, 'EXECUTE')
    and not has_function_privilege('anon', f.signature, 'EXECUTE')
    and not has_function_privilege('authenticated', f.signature, 'EXECUTE'))
  from (values ('public.pilot_checkout_payment_attempt_v1(uuid,uuid,uuid,boolean)'),
    ('public.pilot_bind_checkout_payment_v1(uuid,uuid,uuid,text)'),
    ('public.pilot_record_checkout_capture_v1(text,text,bigint,text)')) f(signature)),
  'Only the service role can call the production payment adapter');

set local role service_role;
select throws_ok($$select * from public.pilot_checkout_payment_attempt_v1(gen_random_uuid(), gen_random_uuid(),
  gen_random_uuid(), true)$$, 'P0001', 'checkout_closed', 'An undesignated database cannot start paid-pilot checkout');
select throws_ok($$select * from public.pilot_bind_checkout_payment_v1(gen_random_uuid(), gen_random_uuid(),
  gen_random_uuid(), 'order_Unmarked')$$, 'P0001', 'checkout_closed', 'Binding also requires durable production designation');
select throws_ok($$select * from public.pilot_record_checkout_capture_v1('order_Unmarked','pay_Unmarked',5000,'INR')$$,
  'P0001','checkout_closed','An undesignated database refuses production capture');
reset role;

create function pg_temp.adapter_buyer(p_number integer)
returns uuid language sql immutable as $$
  select ('a7100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;

create temporary table adapter_fixtures (
  label text primary key,
  buyer_id uuid not null,
  reservation_id uuid not null,
  quote_id uuid not null
);
grant select, insert on adapter_fixtures to authenticated;
grant select on adapter_fixtures to service_role;

create function pg_temp.adapter_hold(p_buyer integer, p_label text, p_accept boolean default true)
returns void language plpgsql as $$
declare
  v_buyer_id uuid := pg_temp.adapter_buyer(p_buyer);
  v_reservation_id uuid;
  v_quote_id uuid;
begin
  perform set_config('request.jwt.claim.sub', v_buyer_id::text, true);
  select r.reservation_id into strict v_reservation_id from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"a7200000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid(),
    'Payment fixture address', 'Fixture landmark') r;
  v_quote_id := (public.customer_checkout_quote_v1(v_reservation_id)->>'quote_id')::uuid;
  if p_accept then perform public.accept_checkout_quote_v1(v_reservation_id, v_quote_id); end if;
  insert into adapter_fixtures values (p_label,v_buyer_id,v_reservation_id,v_quote_id);
end;
$$;

create function pg_temp.adapter_attempt(p_label text, p_prepare boolean)
returns table (reservation_id uuid, quote_id uuid, receipt text, amount_paise bigint, currency text,
  provider_order_id text, status text, order_id uuid) language sql as $$
  select a.* from pg_temp.adapter_fixtures f
  cross join lateral public.pilot_checkout_payment_attempt_v1(f.buyer_id,f.reservation_id,f.quote_id,p_prepare) a
  where f.label = p_label;
$$;

create function pg_temp.adapter_bind(p_label text, p_order_id text)
returns table (reservation_id uuid, quote_id uuid, receipt text, amount_paise bigint, currency text,
  provider_order_id text, status text, order_id uuid) language sql as $$
  select a.* from pg_temp.adapter_fixtures f
  cross join lateral public.pilot_bind_checkout_payment_v1(f.buyer_id,f.reservation_id,f.quote_id,p_order_id) a
  where f.label = p_label;
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.adapter_buyer(n), '917' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from generate_series(1,7) n;
do $$ begin perform zooget_private.designate_production_pilot(); end $$;
update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (id, hub_slug, area, enabled)
values ('a7200000-0000-4000-8000-000000000011','ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))',4326),true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
where hub_slug = 'ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
values ('ramanathapuram-city-center', statement_timestamp() - interval '30 minutes',
  statement_timestamp() + interval '1 hour', 10);
insert into zooget_private.pilot_checkout_policy (hub_slug,intake_enabled,zone_id,zone_revision,window_revision)
select w.hub_slug,true,z.id,z.admin_revision,w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug = w.hub_slug where z.id = 'a7200000-0000-4000-8000-000000000011';
insert into zooget_private.pilot_checkout_invites (user_id,valid_from,valid_until)
select pg_temp.adapter_buyer(n),statement_timestamp() - interval '1 day',statement_timestamp() + interval '1 day'
from generate_series(1,7) n;
insert into zooget_private.products (id,slug,name_en,name_ta,pack_size,category,enabled)
values ('a7200000-0000-4000-8000-000000000001','adapter-priced-fixture','Fixture rice','அரிசி','1 kg','pantry',true);
insert into zooget_private.hub_catalog (hub_slug,product_id,price_paise,available_units,enabled)
values ('ramanathapuram-city-center','a7200000-0000-4000-8000-000000000001',4500,30,true);
insert into zooget_private.inventory_lots (lot_id,hub_slug,product_id,lot_code,supplier,received_units,received_by)
values ('a7200000-0000-4000-8000-000000000015','ramanathapuram-city-center',
  'a7200000-0000-4000-8000-000000000001','Adapter-Lot-A','QA fixture',30,pg_temp.adapter_buyer(1));
insert into zooget_private.pilot_pricing_policies
  (revision,hub_slug,delivery_fee_paise,delivery_included_tax_paise,delivery_additional_tax_paise,approval_reference)
values ('a7300000-0000-4000-8000-000000000001','ramanathapuram-city-center',800,30,40,'Adapter QA pricing approval');
insert into zooget_private.pilot_product_prices (pricing_revision,product_id,unit_price_paise,included_tax_paise,additional_tax_paise)
values ('a7300000-0000-4000-8000-000000000001','a7200000-0000-4000-8000-000000000001',4500,150,20);
update zooget_private.pilot_pricing_policies set active = true where revision = 'a7300000-0000-4000-8000-000000000001';

set local role authenticated;
do $$
begin
  perform pg_temp.adapter_hold(1,'primary');
  perform pg_temp.adapter_hold(2,'expired');
  perform pg_temp.adapter_hold(3,'unbound');
  perform pg_temp.adapter_hold(4,'unaccepted',false);
  perform pg_temp.adapter_hold(5,'legacy');
  perform pg_temp.adapter_hold(6,'staging');
  perform pg_temp.adapter_hold(7,'deleted');
end;
$$;
reset role;

-- Deliberately incompatible rows model corrupt bootstrap state without using staging gateways.
insert into zooget_private.checkout_payments (reservation_id,receipt,amount_paise,provider_order_id,razorpay_test)
select f.reservation_id,'fixture-'||f.label,5360,
  case f.label when 'legacy' then 'order_AdapterLegacy' else 'order_AdapterStaging' end,f.label='staging'
from adapter_fixtures f where f.label in ('legacy','staging');

set local role service_role;
select throws_ok($$select * from pg_temp.adapter_attempt('unaccepted',true)$$,
  'P0001','quote_required','An offered but unaccepted quote cannot start a payment');
select throws_ok($$select a.* from adapter_fixtures f
  cross join lateral public.pilot_checkout_payment_attempt_v1(f.buyer_id,f.reservation_id,
    (select quote_id from adapter_fixtures where label='expired'),true) a where f.label='primary'$$,
  'P0001','quote_mismatch','Start rejects an accepted quote from a different reservation');
select is_empty($$select a.* from adapter_fixtures f
  cross join lateral public.pilot_checkout_payment_attempt_v1(pg_temp.adapter_buyer(2),f.reservation_id,f.quote_id,true) a
  where f.label='primary'$$, 'A different buyer cannot prepare the owner attempt');
select throws_ok($$select * from pg_temp.adapter_attempt('legacy',true)$$,
  'P0001','payment_mismatch','Start cannot adopt a legacy nonquote ledger row');
select throws_ok($$select * from pg_temp.adapter_bind('staging','order_AdapterStaging')$$,
  'P0001','payment_mismatch','Bind cannot adopt a staging ledger row');
select is_empty($$select * from pg_temp.adapter_attempt('legacy',false)$$,
  'Status never exposes legacy ledger rows');
select is_empty($$select * from public.pilot_record_checkout_capture_v1('order_AdapterLegacy','pay_AdapterLegacy',5360,'INR')$$,
  'Capture excludes a legacy nonquote order');
select is_empty($$select * from public.pilot_record_checkout_capture_v1('order_AdapterStaging','pay_AdapterStaging',5360,'INR')$$,
  'Capture excludes the staging gateway ledger');

-- The result uses the database consented amount rather than the item subtotal supplied by another caller.
select ok((select a.reservation_id=f.reservation_id and a.quote_id=f.quote_id and a.amount_paise=5360 and a.currency='INR'
    and a.status='pending' and a.receipt='ZG-'||replace(f.reservation_id::text,'-','')
    and a.provider_order_id is null and a.order_id is null
  from adapter_fixtures f cross join lateral public.pilot_checkout_payment_attempt_v1(
    f.buyer_id,f.reservation_id,f.quote_id,true) a where f.label='primary'), 'Start returns exact quote and payable identifiers');
select is_empty($$select * from pg_temp.adapter_attempt('primary',false)$$,
  'Customer status does not expose an unbound attempt');
select throws_ok($$select * from pg_temp.adapter_bind('primary','sandbox_order_invalid')$$,
  'P0001','invalid_provider_id','Bind accepts only Razorpay order IDs');
select throws_ok($$select a.* from adapter_fixtures f
  cross join lateral public.pilot_bind_checkout_payment_v1(f.buyer_id,f.reservation_id,
    (select quote_id from adapter_fixtures where label='expired'),'order_AdapterWrongQuote') a where f.label='primary'$$,
  'P0001','quote_mismatch','Bind cannot substitute a different consent');
select ok((select provider_order_id='order_AdapterPrimary' and amount_paise=5360 and currency='INR' and status='pending'
  from pg_temp.adapter_bind('primary','order_AdapterPrimary')), 'First bind records the provider order for the exact payable');

do $$
declare
  f record;
begin
  for f in select * from adapter_fixtures where label in ('expired','unbound','deleted') loop
    perform * from public.pilot_checkout_payment_attempt_v1(f.buyer_id,f.reservation_id,f.quote_id,true);
  end loop;
end;
$$;
select is((select provider_order_id from pg_temp.adapter_bind('expired','order_AdapterExpired')),
  'order_AdapterExpired','Bind the late-capture fixture');
select is((select provider_order_id from pg_temp.adapter_bind('deleted','order_AdapterDeleted')),
  'order_AdapterDeleted','Bind the removed-reservation fixture');
select is_empty($$select a.* from adapter_fixtures f
  cross join lateral public.pilot_checkout_payment_attempt_v1(pg_temp.adapter_buyer(2),f.reservation_id,f.quote_id,false) a
  where f.label='primary'$$, 'Bound customer status remains owner-scoped');

reset role;
update zooget_private.pilot_checkout_invites set revoked_at = statement_timestamp()
where user_id=pg_temp.adapter_buyer(1);
set local role service_role;
select throws_ok($$select * from pg_temp.adapter_attempt('primary',true)$$,
  'P0001','checkout_closed','A pending start revalidates the revoked invitation even when already bound');
reset role;
update zooget_private.pilot_checkout_policy set intake_enabled = false;
update zooget_private.checkout_reservations
set created_at = statement_timestamp() - interval '20 minutes', expires_at = statement_timestamp() - interval '1 minute'
where id=(select reservation_id from adapter_fixtures where label='expired');
delete from zooget_private.checkout_reservations where id=(select reservation_id from adapter_fixtures where label='deleted');

set local role service_role;
select throws_ok($$select * from pg_temp.adapter_bind('unbound','order_AdapterBlockedByPause')$$,
  'P0001','checkout_closed','A pause between start and first bind prevents a new provider binding');
select is((select provider_order_id from pg_temp.adapter_bind('primary','order_AdapterPrimary')), 'order_AdapterPrimary',
  'Exact bind replay remains available after intake pause and invitation revocation');
select throws_ok($$select * from pg_temp.adapter_bind('primary','order_AdapterReplacement')$$,
  'P0001','payment_conflict','A different provider order cannot replace the bound ID');
select ok((select a.status='pending' and a.provider_order_id='order_AdapterExpired' and
    a.amount_paise=5360 and a.currency='INR' and a.quote_id=f.quote_id
  from adapter_fixtures f cross join lateral public.pilot_checkout_payment_attempt_v1(f.buyer_id,f.reservation_id,f.quote_id,false) a
  where f.label='expired'), 'Read-only status returns an exact bound attempt after hold expiry');
select is_empty($$select * from public.pilot_record_checkout_capture_v1('order_NotBoundToZooGet','pay_Unmatched',5360,'INR')$$,
  'An unrelated gateway payment produces no ledger result');
select throws_ok($$select * from public.pilot_record_checkout_capture_v1('order_AdapterPrimary','bad-payment-id',5360,'INR')$$,
  'P0001','invalid_provider_id','Recognize only the live adapter Razorpay payment ID format');
select throws_ok($$select * from public.pilot_record_checkout_capture_v1('order_AdapterPrimary','pay_WrongAmount',4500,'INR')$$,
  'P0001','payment_mismatch','The provider amount must match the approved total rather than the merchandise subtotal');
select throws_ok($$select * from public.pilot_record_checkout_capture_v1('order_AdapterPrimary','pay_WrongCurrency',5360,'USD')$$,
  'P0001','payment_mismatch','The provider currency must match the payment ledger');
select ok((select a.reservation_id=f.reservation_id and a.quote_id=f.quote_id and a.offer_matches and a.order_id is not null
  from adapter_fixtures f cross join lateral (
    select c.*, c.amount_paise=5360 and c.currency='INR' and c.status='confirmed'
      and c.provider_order_id='order_AdapterPrimary' as offer_matches
    from public.pilot_record_checkout_capture_v1('order_AdapterPrimary','pay_AdapterPrimary',5360,'INR') c
  ) a where f.label='primary'), 'A valid capture settles the bound quote after checkout is paused and invite revoked');
select is((select status from public.pilot_record_checkout_capture_v1('order_AdapterPrimary','pay_AdapterPrimary',5360,'INR')),
  'confirmed','Capture retry reuses the existing confirmed result');
select ok((select status='refund_required' and order_id is null and currency='INR'
  from public.pilot_record_checkout_capture_v1('order_AdapterPrimary','pay_AdapterExtra',5360,'INR')),
  'An extra captured payment retains its own refund-required result even with a confirmed order');
select ok((select a.status='confirmed' and a.order_id is not null and a.provider_order_id='order_AdapterPrimary'
  from adapter_fixtures f cross join lateral public.pilot_checkout_payment_attempt_v1(f.buyer_id,f.reservation_id,f.quote_id,false) a
  where f.label='primary'), 'Overall bound status remains confirmed after a duplicate charge');
select ok((select a.status='confirmed' and a.order_id is not null
  from adapter_fixtures f cross join lateral public.pilot_checkout_payment_attempt_v1(f.buyer_id,f.reservation_id,f.quote_id,true) a
  where f.label='primary'), 'A start retried after settlement returns the terminal result without opening payment');
select is((select status from public.pilot_record_checkout_capture_v1('order_AdapterExpired','pay_AdapterExpired',5360,'INR')),
  'refund_required','A capture after the hold expired is retained for refund review');
select ok((select a.quote_id=f.quote_id and a.status='refund_required' and a.order_id is null and a.amount_paise=5360
  from adapter_fixtures f cross join lateral public.pilot_record_checkout_capture_v1(
    'order_AdapterDeleted','pay_AdapterDeleted',5360,'INR') a where f.label='deleted'),
  'A bound quote remains usable for refund evidence after its reservation data is removed');
reset role;

select is((select available_units from zooget_private.hub_catalog
  where product_id='a7200000-0000-4000-8000-000000000001'),29,'Exactly one confirmed capture consumes inventory');
select is((select subtotal_paise from zooget_private.checkout_orders
  where reservation_id=(select reservation_id from adapter_fixtures where label='primary')),4500::bigint,
  'The paid total does not alter the original merchandise subtotal');
select is_empty($$select 1 from zooget_private.checkout_captures where provider_payment_id
  in ('pay_WrongAmount','pay_WrongCurrency','pay_AdapterLegacy','pay_AdapterStaging','pay_Unmatched')$$,
  'Rejected and unrelated capture events leave no payment evidence');
select is((select provider_order_id from zooget_private.checkout_payments
  where reservation_id=(select reservation_id from adapter_fixtures where label='unbound')),null,
  'A denied first bind leaves the attempt unbound');
select is_empty($$select 1 from zooget_private.checkout_payments
  where reservation_id=(select reservation_id from adapter_fixtures where label='unaccepted')$$,
  'Unaccepted quotes leave no partially prepared attempt');

select * from finish();
rollback;
