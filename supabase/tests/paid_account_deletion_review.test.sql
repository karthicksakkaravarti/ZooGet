begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

create function pg_temp.deletion_id(n integer)
returns uuid language sql immutable as $$
  select ('f4550000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

create function pg_temp.deletion_phone(n integer)
returns text language sql immutable as $$
  select '+916' || lpad(n::text, 9, '0');
$$;

create function pg_temp.submit_deletion(n integer, p_session integer default null, p_phone integer default null,
  p_request integer default null, p_hash text default repeat('a',64))
returns table (status text, requested_at timestamptz)
language sql as $$
  select * from public.request_pilot_account_deletion_v1(pg_temp.deletion_id(n), pg_temp.deletion_id(coalesce(p_session,n) + 100),
    pg_temp.deletion_id(coalesce(p_request,n) + 200), p_hash, pg_temp.deletion_phone(coalesce(p_phone,n)));
$$;


insert into auth.users (id, aud, role, phone, phone_confirmed_at)
select pg_temp.deletion_id(n), 'authenticated', 'authenticated', pg_temp.deletion_phone(n), now() - interval '1 day'
from generate_series(1, 14) n;

insert into auth.sessions (id, user_id, created_at, updated_at)
select pg_temp.deletion_id(n + 100), pg_temp.deletion_id(n), now(), now() from generate_series(1,4) n;
insert into auth.mfa_amr_claims (id, session_id, created_at, updated_at, authentication_method)
select gen_random_uuid(), pg_temp.deletion_id(n + 100), now(), now(), 'otp' from generate_series(1,4) n;

do $$ begin perform zooget_private.designate_production_pilot(); end $$;
set local request.jwt.claims = '{"aal":"aal2"}';
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center',pg_temp.deletion_id(8),'admin',true,null),
  ('ramanathapuram-city-center',pg_temp.deletion_id(9),'admin',true,null),
  ('ramanathapuram-city-center',pg_temp.deletion_id(10),'admin',true,null),
  ('ramanathapuram-city-center',pg_temp.deletion_id(11),'admin',true,null),
  ('ramanathapuram-city-center',pg_temp.deletion_id(14),'admin',true,null),
  ('ramanathapuram-city-center',pg_temp.deletion_id(14),'picker',true,null),
  ('ramanathapuram-city-center',pg_temp.deletion_id(14),'dispatcher',true,null),
  ('ramanathapuram-city-center',pg_temp.deletion_id(14),'rider',true,'Privacy fixture rider');

insert into zooget_private.pilot_account_deletion_request_policies (
  revision, approval_reference, customer_notice_url, deletion_timing_reference, approved_by, approved_at, active
) values (pg_temp.deletion_id(31),'Synthetic consent source','https://zooget.example/privacy','Synthetic intake procedure',
  pg_temp.deletion_id(14),clock_timestamp(),true);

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
values (pg_temp.deletion_id(21), 'synthetic-privacy-review-item', 'Synthetic deletion item', 'சோதனை பொருள்', '1 kg','pantry',true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', pg_temp.deletion_id(21), 2500, 20, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
values (pg_temp.deletion_id(22), 'ramanathapuram-city-center', pg_temp.deletion_id(21), 'PRIVACY-FIXTURE', 'Synthetic supplier', 20,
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
  for n in 2..4 loop
    perform set_config('request.jwt.claim.sub',pg_temp.deletion_id(n)::text,true);
    insert into deletion_checkouts values (n,pg_temp.deletion_checkout(pg_temp.deletion_id(n + 300)),null);
    if n <= 4 then
      update deletion_checkouts set quote_id = (public.customer_checkout_quote_v1(reservation_id)->>'quote_id')::uuid where buyer = n;
    end if;
    if n <= 4 then
      perform public.accept_checkout_quote_v1(pg_temp.deletion_reservation(n),pg_temp.deletion_quote(n));
    end if;
  end loop;
end;
$$;
reset role;

set local role service_role;
select * from public.pilot_checkout_payment_attempt_v1(pg_temp.deletion_id(4),pg_temp.deletion_reservation(4),pg_temp.deletion_quote(4),true);
select * from public.pilot_bind_checkout_payment_v1(pg_temp.deletion_id(4),pg_temp.deletion_reservation(4),pg_temp.deletion_quote(4),'order_PrivacyAmbiguous');
select * from public.pilot_checkout_payment_attempt_v1(pg_temp.deletion_id(2),pg_temp.deletion_reservation(2),pg_temp.deletion_quote(2),true);
select * from public.pilot_bind_checkout_payment_v1(pg_temp.deletion_id(2),pg_temp.deletion_reservation(2),pg_temp.deletion_quote(2),'order_PrivacyBound');
select * from public.pilot_checkout_payment_attempt_v1(pg_temp.deletion_id(3),pg_temp.deletion_reservation(3),pg_temp.deletion_quote(3),true);
reset role;


set constraints zooget_private.register_pilot_payment_receipt_case immediate;
set local role service_role;
select * from pg_temp.submit_deletion(1);
select * from pg_temp.submit_deletion(2);
select * from pg_temp.submit_deletion(3);
select * from pg_temp.submit_deletion(4);
reset role;
update zooget_private.checkout_reservations
set created_at = now() - interval '20 minutes', expires_at = now() - interval '10 minutes'
where id = pg_temp.deletion_reservation(3);

create function pg_temp.review_case(n integer)
returns table (request_id uuid, status text, requested_at timestamptz, updated_at timestamptz, snapshot_revision text,
  finance_reviewed_at timestamptz, operations_reviewed_at timestamptz, blockers jsonb)
language sql as $$
  select r.* from public.hub_pilot_account_deletion_reviews_v1('ramanathapuram-city-center') r
  where r.request_id = pg_temp.deletion_id(200+n);
$$;

create function pg_temp.review_action(n integer, p_action text, p_operation integer,
  p_dispute text default null, p_settlement text default null, p_verified_at timestamptz default null,
  p_recall text default null)
returns table (request_id uuid, status text, requested_at timestamptz, updated_at timestamptz, snapshot_revision text,
  finance_reviewed_at timestamptz, operations_reviewed_at timestamptz, blockers jsonb)
language sql as $$
  select w.* from pg_temp.review_case(n) r cross join lateral public.review_pilot_account_deletion_v1(
    r.request_id,p_action,pg_temp.deletion_id(p_operation),r.updated_at,r.snapshot_revision,
    case when p_action in ('record_finance','record_operations') then 'Synthetic reviewer evidence' end,
    p_dispute,p_settlement,p_verified_at,p_recall) w;
$$;

select ok(not has_table_privilege('authenticated','zooget_private.pilot_account_deletion_review_events','select')
  and not has_table_privilege('service_role','zooget_private.pilot_account_deletion_review_events','delete')
  and not has_table_privilege('authenticated','zooget_private.pilot_account_deletion_review_entitlements','insert')
  and not has_function_privilege('anon','public.hub_pilot_account_deletion_reviews_v1(text,timestamptz,uuid)','execute'),
  'Private grant and evidence data remain inaccessible and audit records cannot be deleted by API roles');
select is((select count(*) from zooget_private.pilot_account_deletion_review_entitlements),0::bigint,
  'The migration assigns no privacy-review entitlement');
select is((select count(*) from zooget_private.pilot_account_deletion_disposition_policies),0::bigint,
  'The migration grants no disposition approval');

set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(8)::text,true);
select ok((select not finance and not operations from public.hub_pilot_account_deletion_review_access_v1('ramanathapuram-city-center')),
  'An ordinary MFA hub admin has no review role by default');
select throws_ok($$select * from pg_temp.review_case(1)$$,'42501','forbidden',
  'An ordinary hub admin cannot see even a redacted deletion queue');
reset role;

insert into zooget_private.pilot_account_deletion_review_entitlements (grant_id,user_id,role,approval_reference,granted_by,granted_at) values
  (pg_temp.deletion_id(61),pg_temp.deletion_id(9),'finance','Synthetic finance grant',pg_temp.deletion_id(14),clock_timestamp()),
  (pg_temp.deletion_id(62),pg_temp.deletion_id(10),'operations','Synthetic operations grant',pg_temp.deletion_id(14),clock_timestamp()),
  (pg_temp.deletion_id(63),pg_temp.deletion_id(11),'finance','Synthetic secondary grant',pg_temp.deletion_id(14),clock_timestamp()),
  (pg_temp.deletion_id(64),pg_temp.deletion_id(11),'operations','Synthetic secondary grant',pg_temp.deletion_id(14),clock_timestamp());

create temporary table first_review_preview (request_id uuid, updated_at timestamptz, snapshot_revision text);
grant insert, select on first_review_preview to authenticated;

set local role authenticated;
set local request.jwt.claims = '{"aal":"aal1","user_metadata":{"aal":"aal2"}}';
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(9)::text,true);
select throws_ok($$select * from pg_temp.review_case(1)$$,'42501','mfa_required',
  'A valid grant does not let metadata stand in for signed MFA');
set local request.jwt.claims = '{"aal":"aal2"}';
select ok((select finance and not operations from public.hub_pilot_account_deletion_review_access_v1('ramanathapuram-city-center')),
  'Finance entitlement does not imply Operations');
select ok((select status = 'requested' and blockers->>'dispute_holds' = '1'
  and blockers->>'settlement_holds' = '1' and blockers->>'disposition_approval_missing' = '1' from pg_temp.review_case(1)),
  'A request with no orders still awaits external Finance checks and independent approval');
select is((select blockers->>'open_holds' from pg_temp.review_case(2)),'1','An unexpired held basket is an operational blocker');
select is((select blockers->>'bound_payments_without_capture' from pg_temp.review_case(2)),'1',
  'A legitimate bound order is not presumed settled before a canonical capture');
select ok((select blockers->>'open_holds' = '0' and blockers->>'unbound_payments' = '1' from pg_temp.review_case(3)),
  'Expired checkout does not discharge a prepared but locally unbound payment');
select is(public.hub_pilot_account_deletion_review_detail_v1('ramanathapuram-city-center',pg_temp.deletion_id(202),'provider_order'),
  '{"references":["order_PrivacyBound"],"has_more":false}'::jsonb,'Finance can find exact provider order references in a separate view');
select ok((public.hub_pilot_account_deletion_review_detail_v1('ramanathapuram-city-center',pg_temp.deletion_id(203),
  'provider_receipt')->'references'->>0) ~ '^ZG-[a-f0-9]{32}$','Finance can look up a possible lost binding by its deterministic receipt');
insert into first_review_preview
select request_id,updated_at,snapshot_revision from pg_temp.review_case(1);
set local timezone = 'Asia/Kolkata';
select is((select snapshot_revision from pg_temp.review_case(1)),(select snapshot_revision from first_review_preview),
  'The private snapshot revision remains stable across session time zones');
set local timezone = 'UTC';

select is((select status from pg_temp.review_action(1,'start_review',80)),'under_review','Finance can open an authorized review');
select is((select r.status from first_review_preview p cross join lateral public.review_pilot_account_deletion_v1(
  p.request_id,'start_review',pg_temp.deletion_id(80),p.updated_at,p.snapshot_revision) r),'under_review',
  'An exact operation replay is idempotent');
select throws_ok($$select * from pg_temp.review_action(1,'start_review',80)$$,'P0001','request_conflict',
  'An existing operation ID cannot be rebound to a new review revision');
select throws_ok($$select * from pg_temp.review_action(1,'record_operations',81,p_recall=>'clear')$$,'42501','forbidden',
  'Finance cannot create Operations evidence without independent entitlement');
select throws_ok($$select * from pg_temp.review_action(1,'record_finance',82,'clear','clear',now()-interval '1 day')$$,
  'P0001','invalid_request','A verification done before the deletion request is not current evidence');
select is((select status from pg_temp.review_action(1,'record_finance',82,'open','unknown',clock_timestamp())),
  'under_review','Finance records explicit dispute and settlement uncertainty without marking ready');
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(10)::text,true);
select throws_ok($$select public.hub_pilot_account_deletion_review_detail_v1(
  'ramanathapuram-city-center',pg_temp.deletion_id(202),'provider_order')$$,'42501','forbidden',
  'Operations cannot retrieve Finance-only provider references');
select ok((select blockers->>'recall_followup_holds' = '1'
  from pg_temp.review_action(1,'record_operations',81,p_recall=>'open')),
  'Operations-reported open recall follow-up remains a hold even when the local lot graph has no recall');
select is((select status from pg_temp.review_action(1,'record_operations',83,p_recall=>'clear')),'under_review',
  'Operations records independent evidence without changing customer data');
select throws_ok($$select * from pg_temp.review_action(1,'mark_ready',84)$$,'P0001','review_blocked',
  'Unknown settlement and an open dispute cannot be bypassed');
reset role;

insert into zooget_private.pilot_account_deletion_disposition_policies
  (revision,approval_reference,finance_evidence_max_age_seconds,disposition_reference,approved_by,approved_at,active)
values (pg_temp.deletion_id(65),'Synthetic review approval',300,'Synthetic reviewed retention/disposition procedure',
  pg_temp.deletion_id(14),clock_timestamp(),true);

set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(9)::text,true);
select is((select status from pg_temp.review_action(1,'record_finance',85,'clear','clear',clock_timestamp())),
  'under_review','Current external Finance evidence independently clears both checks');
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(10)::text,true);
select is((select status from pg_temp.review_action(1,'mark_ready',86)),'ready_for_erasure',
  'The independent Operations reviewer can mark a fully verified request ready');
reset role;

set local role service_role;
select ok((select status = 'ready_for_erasure' and (to_jsonb(s) - array['status','requested_at']) = '{}'::jsonb
  from public.pilot_account_deletion_request_status_v1(pg_temp.deletion_id(201),repeat('a',64)) s),
  'The receipt links only to progress and requested date without operational or personal details');
select is((select status from pg_temp.submit_deletion(1)),'requested',
  'Exact acceptance replay retains the request contract even after review progress');
reset role;
select ok(exists (select 1 from auth.users where id = pg_temp.deletion_id(1) and deleted_at is null)
  and exists (select 1 from auth.sessions where user_id = pg_temp.deletion_id(1)),
  'Ready for erasure does not erase the identity or terminate its sessions');
select is((select count(*) from zooget_private.pilot_account_deletion_review_events where operation_id = pg_temp.deletion_id(80)),
  1::bigint,'Exact replays create only one protected audit event');
select ok((select e.disposition_policy_revision = pg_temp.deletion_id(65) from zooget_private.pilot_account_deletion_review_events e
    where e.operation_id = pg_temp.deletion_id(86)),
  'The conditional ready decision pins the precise disposition policy');

-- Simulate the authorized freshness window elapsing without changing evidence.
update zooget_private.pilot_account_deletion_reviews set finance_verified_at = clock_timestamp() - interval '6 minutes'
where request_id = pg_temp.deletion_id(201);
select is((select status from public.pilot_account_deletion_request_status_v1(pg_temp.deletion_id(201),repeat('a',64))),
  'under_review','Old external Finance evidence makes prior readiness conditional again');

set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(9)::text,true);
select * from pg_temp.review_action(1,'record_finance',87,'clear','clear',clock_timestamp());
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(10)::text,true);
select is((select status from pg_temp.review_action(1,'mark_ready',88)),'ready_for_erasure',
  'Fresh Finance evidence and unchanged independent Operations evidence restore readiness');
reset role;
update zooget_private.pilot_account_deletion_review_entitlements set revoked_at = clock_timestamp() where grant_id = pg_temp.deletion_id(61);
insert into zooget_private.pilot_account_deletion_review_entitlements (grant_id,user_id,role,approval_reference,granted_by,granted_at)
values (pg_temp.deletion_id(66),pg_temp.deletion_id(9),'finance','Synthetic regrant',pg_temp.deletion_id(14),clock_timestamp());
select is((select status from public.pilot_account_deletion_request_status_v1(pg_temp.deletion_id(201),repeat('a',64))),
  'under_review','A new grant does not resurrect evidence recorded under a revoked grant');

set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(11)::text,true);
select * from pg_temp.review_action(1,'record_finance',89,'clear','clear',clock_timestamp());
select * from pg_temp.review_action(1,'record_operations',90,p_recall=>'clear');
select throws_ok($$select * from pg_temp.review_action(1,'mark_ready',91)$$,'P0001','review_blocked',
  'One user granted both roles cannot satisfy independent reviewer evidence');
insert into first_review_preview
select request_id,updated_at,snapshot_revision from pg_temp.review_case(2);
reset role;

set local role service_role;
select is(public.pilot_receive_razorpay_capture_v1('order_PrivacyBound','pay_PrivacyBound',3025,'INR'),
  'acknowledged','The existing buyer guard leaves previously bound capture functional during review');
select is(public.pilot_receive_razorpay_capture_v1('order_PrivacyBound','pay_PrivacyExtra',3025,'INR'),
  'refund_required','An extra capture remains actionable in the established refund flow');
select is(public.pilot_receive_razorpay_capture_v1('order_PrivacyAmbiguous','pay_PrivacyAmbiguous',4000,'INR'),
  'needs_review','The signed receipt with conflicting amount stays visible by provider order');
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(9)::text,true);
select ok((select blockers->>'open_fulfillment' = '1' and blockers->>'unresolved_refunds' = '1'
  from pg_temp.review_case(2)),'Confirmed but unfinished delivery and a late capture both block readiness');
select throws_ok($$select r.* from first_review_preview d cross join lateral public.review_pilot_account_deletion_v1(
  d.request_id,'start_review',pg_temp.deletion_id(92),d.updated_at,d.snapshot_revision) r
  where d.request_id = pg_temp.deletion_id(202)$$,'P0001','stale_review',
  'Changing checkout evidence invalidates the reviewed snapshot even without a review update');
select ok((select blockers->>'ambiguous_captures' = '1' and blockers->>'bound_payments_without_capture' = '1'
  from pg_temp.review_case(4)),'A conflicting signed receipt cannot stand in for verified capture');
select is(public.hub_pilot_account_deletion_review_detail_v1('ramanathapuram-city-center',pg_temp.deletion_id(204),'provider_payment'),
  '{"references":["pay_PrivacyAmbiguous"],"has_more":false}'::jsonb,'Finance can find an ambiguous receipt without a matched reservation');
reset role;

-- Exercise incomplete recovery evidence independently of the healthy fixture.
savepoint incomplete_recovery;
delete from zooget_private.order_inventory_lots t using zooget_private.checkout_orders o
where t.order_id = o.id and o.reservation_id = pg_temp.deletion_reservation(2);
delete from zooget_private.checkout_orders o where o.reservation_id = pg_temp.deletion_reservation(2);
set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(9)::text,true);
select is((select blockers->>'ambiguous_captures' from pg_temp.review_case(2)),'1',
  'A confirmed capture with no canonical order after incomplete recovery remains an ambiguity');
reset role;
rollback to incomplete_recovery;

create temporary table privacy_late_refund as
select a.* from zooget_private.pilot_payment_review_cases k cross join lateral public.pilot_capture_refund_v1(
  pg_temp.deletion_id(14),k.case_id,'prepare','Synthetic privacy late capture',pg_temp.deletion_id(95)) a
where k.provider_payment_id = 'pay_PrivacyExtra';
select r.status from privacy_late_refund a cross join lateral public.record_pilot_capture_refund_v1(
  pg_temp.deletion_id(14),a.case_id,a.attempt_id,a.provider_payment_id,a.provider_order_id,
  'rfnd_PrivacyExtra',a.amount_paise,a.currency,a.refund_receipt,'processed') r;
set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(9)::text,true);
select is((select blockers->>'unresolved_refunds' from pg_temp.review_case(2)),'0',
  'A canonically bound and resolved late refund clears its blocker');
reset role;
update zooget_private.pilot_payment_review_cases set refund_resolved_at = null where provider_payment_id = 'pay_PrivacyExtra';
set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(9)::text,true);
select is((select blockers->>'unresolved_refunds' from pg_temp.review_case(2)),'1',
  'A refund ID and processed row without the canonical late-resolution marker do not clear the blocker');
reset role;

-- Queue continuation uses an immutable chronological cursor, separate from the
-- staff-review updated timestamp and from the customer's proof.
insert into zooget_private.pilot_account_deletion_requests (request_id,user_id,policy_revision,receipt_hash,requested_at)
select pg_temp.deletion_id(n+300),pg_temp.deletion_id(n),pg_temp.deletion_id(31),repeat('b',64),now()-interval '1 minute'
from generate_series(40,65) n;

set local role authenticated;
select set_config('request.jwt.claim.sub',pg_temp.deletion_id(10)::text,true);
select is((select count(*) from public.hub_pilot_account_deletion_reviews_v1('ramanathapuram-city-center')),
  25::bigint,'The first queue page is bounded');
select is((select count(*) from (
  select r.requested_at,r.request_id from public.hub_pilot_account_deletion_reviews_v1('ramanathapuram-city-center') r
  order by r.requested_at,r.request_id limit 1
) last cross join lateral public.hub_pilot_account_deletion_reviews_v1(
  'ramanathapuram-city-center',last.requested_at,last.request_id) p),5::bigint,
  'The queue cursor finds the remainder even when many timestamps are identical');
reset role;

select * from finish();
rollback;
