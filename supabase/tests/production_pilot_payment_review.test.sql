begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(47);

create function pg_temp.review_buyer(p_number integer)
returns uuid language sql immutable as $$
  select ('b8100000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid;
$$;

create temporary table review_fixtures (
  label text primary key,
  buyer_id uuid not null,
  reservation_id uuid not null,
  quote_id uuid not null,
  provider_order_id text not null,
  provider_payment_id text not null,
  case_id uuid
);
grant select on review_fixtures to authenticated, service_role;

create function pg_temp.review_case(p_label text)
returns uuid language sql stable as $$
  select f.case_id from pg_temp.review_fixtures f where f.label = p_label;
$$;

create function pg_temp.review_hold(p_buyer integer, p_label text, p_bind boolean)
returns void language plpgsql as $$
declare
  v_buyer_id uuid := pg_temp.review_buyer(p_buyer);
  v_reservation_id uuid;
  v_quote_id uuid;
  v_order_id text := 'order_Review' || p_label;
begin
  perform set_config('request.jwt.claim.sub', v_buyer_id::text, true);
  select r.reservation_id into strict v_reservation_id from public.reserve_checkout_v2(9.5, 78.5,
    '[{"product_id":"b8200000-0000-4000-8000-000000000001","quantity":1}]', gen_random_uuid(),
    'Private review address', 'Private review landmark') r;
  v_quote_id := (public.customer_checkout_quote_v1(v_reservation_id)->>'quote_id')::uuid;
  perform public.accept_checkout_quote_v1(v_reservation_id, v_quote_id);
  perform * from public.pilot_checkout_payment_attempt_v1(v_buyer_id,v_reservation_id,v_quote_id,true);
  if p_bind then
    perform * from public.pilot_bind_checkout_payment_v1(v_buyer_id,v_reservation_id,v_quote_id,v_order_id);
  end if;
  insert into review_fixtures values (p_label,v_buyer_id,v_reservation_id,v_quote_id,v_order_id,'pay_Review'||p_label,null);
end;
$$;

create function pg_temp.review_retry(p_label text, p_request uuid, p_reason text default 'binding_checked')
returns jsonb language sql as $$
  select public.hub_pilot_retry_payment_case_v1('ramanathapuram-city-center',pg_temp.review_case(p_label),p_request,p_reason);
$$;

create function pg_temp.review_detail(p_label text)
returns jsonb language sql as $$
  select public.hub_pilot_payment_case_v1('ramanathapuram-city-center',pg_temp.review_case(p_label));
$$;

select ok((select bool_and(has_function_privilege('authenticated', f.signature, 'EXECUTE')
    and not has_function_privilege('anon', f.signature, 'EXECUTE')
    and not has_function_privilege('service_role', f.signature, 'EXECUTE'))
  from (values ('public.hub_pilot_payment_cases_v1(text,integer,boolean)'),
    ('public.hub_pilot_payment_case_v1(text,uuid)'),
    ('public.hub_pilot_retry_payment_case_v1(text,uuid,uuid,text)')) f(signature)),
  'Review RPCs require authenticated staff rather than an anonymous or service caller');
select ok((select count(*) = 2 and bool_and(c.relrowsecurity) from pg_class c where c.oid in
  ('zooget_private.pilot_payment_review_cases'::regclass,'zooget_private.pilot_payment_replay_audit'::regclass))
  and not has_table_privilege('authenticated','zooget_private.pilot_payment_review_cases','SELECT')
  and not has_table_privilege('service_role','zooget_private.pilot_payment_replay_audit','INSERT'),
  'Case registry and audit evidence remain private');

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.review_buyer(n), '916' || lpad(n::text, 9, '0'), statement_timestamp() - interval '1 day'
from unnest(array[1,2,3,4,5,6,90,91]) n;
insert into zooget_private.hub_staff_memberships (hub_slug,user_id,role,active)
values ('ramanathapuram-city-center',pg_temp.review_buyer(90),'admin',true),
  ('ramanathapuram-city-center',pg_temp.review_buyer(91),'admin',false);
set local role authenticated;
set local request.jwt.claim.sub = 'b8100000-0000-4000-8000-000000000090';
select throws_ok($$select public.hub_pilot_payment_cases_v1('ramanathapuram-city-center')$$,
  'P0001','checkout_closed','Staging review queue fails closed even for a valid admin');
select throws_ok($$select public.hub_pilot_payment_case_v1('ramanathapuram-city-center',gen_random_uuid())$$,
  'P0001','checkout_closed','Staging case detail fails closed');
select throws_ok($$select public.hub_pilot_retry_payment_case_v1('ramanathapuram-city-center',
  gen_random_uuid(),gen_random_uuid(),'binding_checked')$$,'P0001','checkout_closed','Staging retry fails closed');
reset role;

do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
update zooget_private.hubs set enabled=true,checkout_enabled=true where slug='ramanathapuram-city-center';
insert into zooget_private.service_zones (id,hub_slug,area,enabled)
values ('b8200000-0000-4000-8000-000000000011','ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))',4326),true);
update zooget_private.staging_checkout_window_policies set enforcement_enabled=true
where hub_slug='ramanathapuram-city-center';
insert into zooget_private.staging_checkout_windows (hub_slug,starts_at,ends_at,order_limit)
values ('ramanathapuram-city-center',clock_timestamp()-interval '30 minutes',clock_timestamp()+interval '1 hour',10);
insert into zooget_private.pilot_checkout_policy (hub_slug,intake_enabled,zone_id,zone_revision,window_revision)
select w.hub_slug,true,z.id,z.admin_revision,w.revision from zooget_private.staging_checkout_window_policies w
join zooget_private.service_zones z on z.hub_slug=w.hub_slug where z.id='b8200000-0000-4000-8000-000000000011';
insert into zooget_private.pilot_checkout_invites (user_id,valid_from,valid_until)
select pg_temp.review_buyer(n),clock_timestamp()-interval '1 day',clock_timestamp()+interval '1 day'
from generate_series(1,6) n;
insert into zooget_private.products (id,slug,name_en,name_ta,pack_size,category,enabled)
values ('b8200000-0000-4000-8000-000000000001','review-priced-fixture','Fixture rice','அரிசி','1 kg','pantry',true);
insert into zooget_private.hub_catalog (hub_slug,product_id,price_paise,available_units,enabled)
values ('ramanathapuram-city-center','b8200000-0000-4000-8000-000000000001',4500,30,true);
insert into zooget_private.inventory_lots (lot_id,hub_slug,product_id,lot_code,supplier,received_units,received_by)
values ('b8200000-0000-4000-8000-000000000015','ramanathapuram-city-center',
  'b8200000-0000-4000-8000-000000000001','Review-Lot-A','QA',30,pg_temp.review_buyer(1));
insert into zooget_private.pilot_pricing_policies
  (revision,hub_slug,delivery_fee_paise,delivery_included_tax_paise,delivery_additional_tax_paise,approval_reference)
values ('b8300000-0000-4000-8000-000000000001','ramanathapuram-city-center',800,30,40,'Review fixture approval');
insert into zooget_private.pilot_product_prices (pricing_revision,product_id,unit_price_paise,included_tax_paise,additional_tax_paise)
values ('b8300000-0000-4000-8000-000000000001','b8200000-0000-4000-8000-000000000001',4500,150,20);
update zooget_private.pilot_pricing_policies set active=true where revision='b8300000-0000-4000-8000-000000000001';

do $$
begin
  perform pg_temp.review_hold(1,'Retry',false);
  perform pg_temp.review_hold(2,'DirectLate',true);
  perform pg_temp.review_hold(3,'Conflict',false);
  perform pg_temp.review_hold(4,'Disagree',true);
  perform pg_temp.review_hold(5,'DirectPaid',true);
  perform pg_temp.review_hold(6,'InternalFailure',false);
end;
$$;
update zooget_private.checkout_reservations
set created_at=clock_timestamp()-interval '20 minutes',expires_at=clock_timestamp()-interval '1 minute'
where id=(select reservation_id from review_fixtures where label='DirectLate');

set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_ReviewRetry','pay_ReviewRetry',5360,'INR'),'unmatched',
  'A verified early webhook remains unmatched before binding');
select is(public.pilot_receive_razorpay_capture_v1('order_ReviewConflict','pay_ReviewConflict',5360,'INR'),'unmatched',
  'First signed tuple remains the canonical receipt for a later conflict');
select is(public.pilot_receive_razorpay_capture_v1('order_Divergent','pay_ReviewConflict',5361,'INR'),'needs_review',
  'A divergent signed tuple is durable conflict evidence');
select is(public.pilot_receive_razorpay_capture_v1('order_ReviewDisagree','pay_ReviewDisagree',5361,'INR'),'needs_review',
  'A bound amount mismatch is a stable review result');
select is(public.pilot_receive_razorpay_capture_v1('order_ReviewInternalFailure','pay_ReviewInternalFailure',5360,'INR'),'unmatched',
  'Create a verified receipt for the internal-error test');
select is((select status from public.pilot_record_checkout_capture_v1(
    'order_ReviewDirectLate','pay_ReviewDirectLate',5360,'INR')), 'refund_required',
  'The direct checkout path records a late capture without a webhook');
select is((select status from public.pilot_record_checkout_capture_v1(
    'order_ReviewDirectPaid','pay_ReviewDirectPaid',5360,'INR')), 'confirmed',
  'Successful direct confirmation creates canonical evidence');
reset role;

select is_empty($$select 1 from zooget_private.pilot_payment_review_cases where provider_payment_id='pay_ReviewRetry'$$,
  'Early webhook registration is deferred so it cannot deadlock with the canonical capture owner lock');
set local role service_role;
select lives_ok('set constraints all immediate',
  'Deferred registration works after the webhook returns to the service role');
reset role;
update review_fixtures f set case_id = k.case_id from zooget_private.pilot_payment_review_cases k
where k.provider_payment_id = f.provider_payment_id;
select is((select count(*) from review_fixtures where case_id is not null),6::bigint,
  'Both webhook-only and direct-capture-only evidence have opaque cases');

set local role authenticated;
set local request.jwt.claim.sub = 'b8100000-0000-4000-8000-000000000001';
select throws_ok($$select public.hub_pilot_payment_cases_v1('ramanathapuram-city-center')$$,
  'P0001','forbidden','A buyer cannot read the staff review queue');
select throws_ok($$select pg_temp.review_detail('Retry')$$,'P0001','forbidden','A buyer cannot read known case detail');
select throws_ok($$select pg_temp.review_retry('Retry',gen_random_uuid())$$,'P0001','forbidden','A buyer cannot replay payment evidence');
set local request.jwt.claim.sub = 'b8100000-0000-4000-8000-000000000091';
select throws_ok($$select public.hub_pilot_payment_cases_v1('ramanathapuram-city-center')$$,
  'P0001','forbidden','An inactive admin cannot review pilot payment evidence');
set local request.jwt.claim.sub = 'b8100000-0000-4000-8000-000000000090';
select throws_ok($$select public.hub_pilot_payment_cases_v1('another-hub')$$,'P0001','forbidden','An admin cannot review another hub');
select throws_ok($$select public.hub_pilot_payment_case_v1('ramanathapuram-city-center',gen_random_uuid())$$,
  'P0001','forbidden','Unknown opaque case IDs reveal no evidence');
select is(jsonb_array_length(public.hub_pilot_payment_cases_v1('ramanathapuram-city-center')->'cases'),5,
  'Open exceptions exclude confirmed direct captures');
select is(jsonb_array_length(public.hub_pilot_payment_cases_v1('ramanathapuram-city-center',0,true)->'cases'),6,
  'A staff history read can include resolved canonical captures');
select ok(pg_temp.review_detail('Retry')->'case' @> '{"status":"unmatched","source":"webhook","can_retry":true,"can_refund":false}',
  'Unmatched signed evidence is an auditable retry candidate');
select ok(pg_temp.review_detail('DirectLate')->'case' @> '{"status":"refund_required","source":"capture","can_retry":false,"can_refund":true}',
  'A direct late capture is refundable even without a webhook receipt');
select ok(pg_temp.review_detail('Conflict')->'case' @> '{"status":"needs_review","conflict_count":1,"can_retry":false,"can_refund":false}',
  'Conflicting signed evidence blocks blind replay');
select ok(pg_temp.review_detail('Conflict')->'conflicts'->0 @> '{"state":"conflict","amount_paise":5361,"currency":"INR"}',
  'Conflict detail preserves permitted tuple evidence');
select ok(pg_temp.review_detail('DirectPaid')->'case' @> '{"status":"resolved","source":"capture","can_refund":false}',
  'A successful direct capture resolves without a webhook');
select ok(not (pg_temp.review_detail('Conflict')::text ~ 'pay_Review|order_Review|order_Divergent|buyer_id|reservation_id|actor_id|Private review'),
  'Staff case output omits provider identifiers and customer data');
select throws_ok($$select pg_temp.review_retry('Conflict',gen_random_uuid())$$,'P0001','case_not_retryable',
  'Admins cannot replay even the original tuple when conflict evidence exists');
select throws_ok($$select pg_temp.review_retry('Retry',gen_random_uuid(),'override')$$,'P0001','invalid_request',
  'Replay reasons are a narrow vocabulary and admit no arbitrary payload');
select is(pg_temp.review_retry('Retry','b8400000-0000-4000-8000-000000000001')->>'status','unmatched',
  'An auditable pre-binding retry keeps the signed receipt unmatched');
reset role;

select ok(exists (select 1 from zooget_private.pilot_payment_replay_audit a
  where a.case_id=pg_temp.review_case('Retry') and a.actor_id=pg_temp.review_buyer(90)
    and a.request_id='b8400000-0000-4000-8000-000000000001' and a.reason='binding_checked' and a.outcome='unmatched'),
  'Audit evidence identifies the authorized actor, exact request and retry reason');

do $$
declare
  f record;
begin
  for f in select * from review_fixtures where label in ('Retry','Conflict','InternalFailure') loop
    perform * from public.pilot_bind_checkout_payment_v1(f.buyer_id,f.reservation_id,f.quote_id,f.provider_order_id);
  end loop;
end;
$$;
update zooget_private.pilot_checkout_policy set intake_enabled=false;
do $$ begin
  perform * from public.pilot_record_checkout_capture_v1('order_ReviewDisagree','pay_ReviewDisagree',5360,'INR');
end $$;

create function pg_temp.fail_review_capture() returns trigger language plpgsql as $$
begin
  if new.provider_payment_id = 'pay_ReviewInternalFailure' then
    raise exception 'internal provider reference %', new.provider_payment_id;
  end if;
  return new;
end;
$$;
create trigger qa_fail_review_capture before insert on zooget_private.checkout_captures
  for each row execute function pg_temp.fail_review_capture();

set local role authenticated;
set local request.jwt.claim.sub = 'b8100000-0000-4000-8000-000000000090';
select is(pg_temp.review_retry('Retry','b8400000-0000-4000-8000-000000000001')->>'status','unmatched',
  'A repeated request returns the original audited outcome without another capture attempt');
select is(pg_temp.review_retry('Retry','b8400000-0000-4000-8000-000000000002')->>'status','resolved',
  'An exact new retry resolves after the provider binds even while intake is paused');
select is(pg_temp.review_retry('Retry','b8400000-0000-4000-8000-000000000002')->>'status','resolved',
  'A settled retry can replay its original result idempotently');
select throws_ok($$select pg_temp.review_retry('Conflict','b8400000-0000-4000-8000-000000000002')$$,
  'P0001','request_conflict','An audit request cannot be reused across cases');
select ok(pg_temp.review_detail('Retry')->'case' @> '{"status":"resolved","source":"both","can_retry":false}'
    and jsonb_array_length(pg_temp.review_detail('Retry')->'replays')=2,
  'Case reference stays the same across both sources with both intentional retries recorded');
select throws_ok($$select pg_temp.review_retry('Conflict',gen_random_uuid())$$,'P0001','case_not_retryable',
  'A later valid binding does not override conflicting evidence');
select ok(pg_temp.review_detail('Disagree')->'case' @> '{"status":"needs_review","source":"both"}',
  'A later confirmed capture does not erase a mismatched signed receipt');
select throws_ok($$select pg_temp.review_retry('InternalFailure',gen_random_uuid())$$,
  'P0001','review_retry_failed','Unexpected database errors do not expose a provider payment ID');
reset role;

select is_empty($$select 1 from zooget_private.checkout_captures where provider_payment_id in
  ('pay_ReviewConflict','pay_ReviewInternalFailure')$$,'Blocked or failed retries create no capture evidence');
select is((select count(*) from zooget_private.pilot_payment_replay_audit),2::bigint,
  'Idempotency and failed replay leave only the two committed audit actions');
select is((select available_units from zooget_private.hub_catalog
  where product_id='b8200000-0000-4000-8000-000000000001'),27,
  'Only the three confirmed captures consume inventory');

update zooget_private.pilot_payment_review_cases set refund_resolved_at=clock_timestamp()
where case_id=pg_temp.review_case('DirectLate');
set local role authenticated;
select ok(pg_temp.review_detail('DirectLate')->'case' @> '{"status":"resolved","can_refund":false}'
  and pg_temp.review_detail('DirectLate')->'case'->>'resolved_at' is not null,
  'Verified refund completion resolves the opaque case, with historical evidence retained');
reset role;

set local role service_role;
do $$
declare n integer;
begin
  for n in 1..27 loop
    perform public.pilot_receive_razorpay_capture_v1('order_ReviewPage'||n,'pay_ReviewPage'||n,5360,'INR');
  end loop;
end;
$$;
set local role authenticated;
select ok(public.hub_pilot_payment_cases_v1('ramanathapuram-city-center',0,true)->>'has_more'='true'
  and jsonb_array_length(public.hub_pilot_payment_cases_v1('ramanathapuram-city-center',0,true)->'cases')=25,
  'First queue page is bounded and signals remaining cases');
select ok(public.hub_pilot_payment_cases_v1('ramanathapuram-city-center',25,true)->>'has_more'='false'
  and jsonb_array_length(public.hub_pilot_payment_cases_v1('ramanathapuram-city-center',25,true)->'cases')=8,
  'Offset paging returns the rest of the deterministic queue');
reset role;

select * from finish();
rollback;
