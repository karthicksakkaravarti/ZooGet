begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
set local timezone = 'America/Los_Angeles';
select no_plan();

select ok((select bool_and(has_function_privilege('authenticated', rpc, 'execute')
  and not has_function_privilege('anon', rpc, 'execute') and not has_function_privilege('service_role', rpc, 'execute'))
  from unnest(array[
    'public.staging_delivery_workspace_v1()', 'public.staging_dispatch_workspace_v1()',
    'public.staging_set_rider_availability_v1(boolean,uuid)', 'public.staging_acknowledge_pickup_v1(uuid,text,uuid)',
    'public.staging_report_delivery_issue_v1(uuid,text,text,uuid)', 'public.staging_resolve_delivery_issue_v1(uuid,text,uuid)'
  ]) rpc), 'Only authenticated callers can access the six entrypoints');
select ok((select relrowsecurity from pg_class where oid = 'zooget_private.staging_delivery_events'::regclass)
  and not has_table_privilege('authenticated', 'zooget_private.staging_delivery_events', 'select,insert,update,delete')
  and not has_table_privilege('service_role', 'zooget_private.staging_delivery_events', 'select,insert,update,delete')
  and not has_table_privilege('authenticated', 'zooget_private.staging_workspace_assignments', 'select')
  and not has_table_privilege('authenticated', 'zooget_private.staging_open_delivery_issues', 'select')
  and not has_table_privilege('authenticated', 'zooget_private.staging_rider_signals', 'select')
  and not has_function_privilege('authenticated', 'zooget_private.staging_workspace_snapshot(boolean)', 'execute')
  and not has_function_privilege('authenticated',
    'zooget_private.record_staging_delivery_event(text,uuid,uuid,text,text,uuid,boolean)', 'execute'),
  'Private data, events and parameterized helpers cannot bypass the role checks');

create function pg_temp.wid(n integer) returns uuid language sql immutable as $$
  select ('45700000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;
create function pg_temp.sign_in(n integer, session_n integer default null) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', pg_temp.wid(n)::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object(
    'sub', pg_temp.wid(n), 'session_id', pg_temp.wid(100 + coalesce(session_n, n)), 'aal', 'aal1'
  )::text, true);
end;
$$;
create temporary table workspace_orders (label text primary key, order_id uuid not null, reservation_id uuid not null);
create temporary table workspace_facts (label text primary key, data jsonb not null);
grant select on workspace_orders to authenticated;
grant select, insert on workspace_facts to authenticated;

create function pg_temp.ord(p_label text) returns uuid language sql stable as $$
  select order_id from workspace_orders where label = p_label;
$$;
create function pg_temp.fact(p_label text) returns jsonb language sql stable as $$
  select data from workspace_facts where label = p_label;
$$;
create function pg_temp.row_for(p_label text, p_dispatch boolean default false) returns jsonb language sql stable as $$
  select item from jsonb_array_elements((case when p_dispatch then public.staging_dispatch_workspace_v1()
    else public.staging_delivery_workspace_v1() end)->'assignments') item
  where item->>'order_id' = pg_temp.ord(p_label)::text;
$$;
create function pg_temp.rev(p_label text) returns text language sql stable as $$
  select pg_temp.row_for(p_label)->>'revision';
$$;
create function pg_temp.advance(p_label text, p_action text, p_rider integer default null, p_pin text default null)
returns text language sql as $$
  select coalesce(f.error_code, f.status) from public.advance_order_fulfillment_v1(
    pg_temp.ord(p_label), p_action, gen_random_uuid(), pg_temp.wid(p_rider), p_pin) f;
$$;
create function pg_temp.business_state() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'orders', (select jsonb_agg(to_jsonb(o) order by o.id) from zooget_private.checkout_orders o),
    'pins', (select jsonb_agg(to_jsonb(c) order by c.order_id) from zooget_private.order_delivery_challenges c),
    'stock', (select jsonb_agg(to_jsonb(s) order by s.product_id) from zooget_private.hub_catalog s),
    'captures', (select jsonb_agg(to_jsonb(c) order by c.case_id) from zooget_private.checkout_captures c),
    'fulfillment', (select count(*) from zooget_private.order_fulfillment_requests));
$$;

insert into auth.users (id, phone, phone_confirmed_at)
select pg_temp.wid(n), '918457' || lpad(n::text, 6, '0'), now() from generate_series(1, 8) n;
insert into auth.sessions (id, user_id, created_at, updated_at)
select pg_temp.wid(n + 100), pg_temp.wid(n), now(), now() from generate_series(1, 8) n;
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('workspace-other-hub', 'ramanathapuram', 'Other hub', 'மற்றவை');
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
  ('ramanathapuram-city-center', pg_temp.wid(2), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.wid(2), 'picker', true, null),
  ('ramanathapuram-city-center', pg_temp.wid(3), 'rider', true, 'Alpha'),
  ('ramanathapuram-city-center', pg_temp.wid(4), 'rider', true, 'Bravo'),
  ('ramanathapuram-city-center', pg_temp.wid(5), 'rider', false, 'Inactive'),
  ('ramanathapuram-city-center', pg_temp.wid(6), 'admin', true, null),
  ('workspace-other-hub', pg_temp.wid(7), 'rider', true, 'Elsewhere'),
  ('workspace-other-hub', pg_temp.wid(7), 'dispatcher', true, null),
  ('ramanathapuram-city-center', pg_temp.wid(8), 'picker', true, null);
insert into zooget_private.staging_checkout_testers (user_id) values (pg_temp.wid(1));
update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values (pg_temp.wid(20), 'workspace-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled, requires_lot_dates)
values ('ramanathapuram-city-center', pg_temp.wid(20), 2500, 100, true, true);
insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by,
  expiry_kind, printed_expiry, sell_through_on, date_evidence_reference, date_verified_at, date_verified_by)
values (pg_temp.wid(21), 'ramanathapuram-city-center', pg_temp.wid(20), 'WORK-457',
  'Private supplier', 100, pg_temp.wid(6), 'expiry',
  to_char((statement_timestamp() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD'),
  (statement_timestamp() at time zone 'Asia/Kolkata')::date + 1, 'PRIVATE-LOT', now(), pg_temp.wid(6));

-- Genuine no-charge checkout, one Razorpay-test capture and the existing
-- picker, dispatcher and PIN workflows. No paid pilot intake is activated.
select pg_temp.sign_in(1);
do $$
declare
  v_label text;
  v_reservation uuid;
begin
  foreach v_label in array array['sandbox','test','other','held'] loop
    select reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
      jsonb_build_array(jsonb_build_object('product_id', pg_temp.wid(20), 'quantity', 1)), gen_random_uuid(),
      'Private customer home', 'Private landmark');
    if v_label = 'test' then
      perform 1 from public.staging_razorpay_checkout_attempt_v1(pg_temp.wid(1), v_reservation, true);
      perform 1 from public.bind_checkout_payment_v1(pg_temp.wid(1), v_reservation, 'order_Workspace', 2500, 'INR');
      insert into workspace_orders select v_label, order_id, reservation_id
        from public.record_staging_razorpay_capture_v1('order_Workspace','pay_Workspace',2500,'INR');
    else
      insert into workspace_orders select v_label, order_id, reservation_id
        from public.place_staging_test_order_v1(pg_temp.wid(1), v_reservation);
    end if;
  end loop;
end;
$$;

set local role authenticated;
select throws_ok($$select public.staging_delivery_workspace_v1()$$, 'P0001','forbidden','Customers cannot read rider data');
select pg_temp.sign_in(2);
select throws_ok($$select public.staging_delivery_workspace_v1()$$, 'P0001','forbidden','Dispatch is not a rider login');
do $$
declare v_label text;
begin
  foreach v_label in array array['sandbox','test','other','held'] loop
    perform pg_temp.advance(v_label, 'start_picking');
    perform public.confirm_picked_lot_v1(pg_temp.ord(v_label), pg_temp.wid(20), 'WORK-457');
    perform pg_temp.advance(v_label, 'pack');
    perform pg_temp.advance(v_label, 'assign_rider', case when v_label = 'other' then 4 else 3 end);
    if v_label in ('test','other') then perform pg_temp.advance(v_label, 'dispatch'); end if;
  end loop;
end;
$$;
select is(jsonb_array_length(public.staging_dispatch_workspace_v1()->'assignments'),4,'Dispatcher sees both staging rails');
select is(jsonb_array_length(public.staging_dispatch_workspace_v1()->'riders'),2,'Only active riders at the launch hub are listed');
select pg_temp.sign_in(5);
select throws_ok($$select public.staging_delivery_workspace_v1()$$,'P0001','forbidden','Inactive rider denied');
select pg_temp.sign_in(6);
select throws_ok($$select public.staging_dispatch_workspace_v1()$$,'P0001','forbidden','An admin alone is not a dispatcher');
select pg_temp.sign_in(7);
select throws_ok($$select public.staging_delivery_workspace_v1()$$,'P0001','forbidden','Other hub rider denied');
select throws_ok($$select public.staging_dispatch_workspace_v1()$$,'P0001','forbidden','Other hub dispatcher denied');
select pg_temp.sign_in(8);
select throws_ok($$select public.staging_dispatch_workspace_v1()$$,'P0001','forbidden','Picker cannot manage issues');
select pg_temp.sign_in(3,4);
select throws_ok($$select public.staging_delivery_workspace_v1()$$,'P0001','forbidden','A borrowed session id is insufficient');
select pg_temp.sign_in(3);
select throws_ok($$select public.staging_dispatch_workspace_v1()$$,'P0001','forbidden','Rider cannot access dispatcher workspace');
select is(jsonb_array_length(public.staging_delivery_workspace_v1()->'assignments'),3,'All and only own active assignments');
select is(pg_temp.row_for('other'),null,'Another rider’s order is absent');
select ok(public.staging_delivery_workspace_v1() @> '{"available":false,"availability_updated_at":null,"history":[]}',
  'No assumed availability or delivery history');
select is((select array_agg(k order by k) from jsonb_object_keys(pg_temp.row_for('sandbox')) k),
  array['issues','on_hold','order_id','picked_up_at','revision','status','updated_at'],
  'Active rider metadata omits customer, order contents, contact, destination, money, rider and PIN');
select ok(pg_temp.row_for('sandbox') @> '{"status":"packed","on_hold":false,"picked_up_at":null,"issues":[]}'
  and pg_temp.row_for('test') @> '{"status":"out_for_delivery","on_hold":false}'
  and pg_temp.rev('sandbox') ~ '^[0-9a-f]{32}$' and pg_temp.rev('sandbox') <> pg_temp.rev('test')
  and pg_temp.row_for('sandbox')->>'updated_at' like '%+00:00','Status and revision are scoped to a specific assignment in UTC');
select is((pg_temp.row_for('sandbox')->>'updated_at')::timestamptz,
  (select (item->>'updated_at')::timestamptz from jsonb_array_elements(
    public.hub_fulfillment_v1('ramanathapuram-city-center')->'orders') item where item->>'order_id'=pg_temp.ord('sandbox')::text),
  'Assignment timestamp matches the existing queue regardless of caller timezone');

reset role;
insert into workspace_facts values ('business', pg_temp.business_state());
set local role authenticated;
select throws_ok($$select public.staging_set_rider_availability_v1(null, gen_random_uuid())$$,
  'P0001','invalid_request','Explicit availability is required');
select is(public.staging_set_rider_availability_v1(true,pg_temp.wid(30)), '{"ok":true}'::jsonb,'A rider can signal availability');
insert into workspace_facts values ('available',public.staging_delivery_workspace_v1());
select is(public.staging_set_rider_availability_v1(true,pg_temp.wid(30)), '{"ok":true}'::jsonb,'Availability retries succeed');
select is(public.staging_delivery_workspace_v1(),pg_temp.fact('available'),'A retry cannot rewrite the timestamp');
select throws_ok($$select public.staging_set_rider_availability_v1(false,pg_temp.wid(30))$$,
  'P0001','request_conflict','Same request cannot change the intent');
select pg_temp.sign_in(2);
select ok(public.staging_dispatch_workspace_v1()->'riders' @> jsonb_build_array(jsonb_build_object(
  'rider_id',pg_temp.wid(3),'name','Alpha','available',true,'availability_updated_at',pg_temp.fact('available')->'availability_updated_at')),
  'Dispatcher receives the same signal and server timestamp');
select pg_temp.sign_in(3);
select public.staging_set_rider_availability_v1(false,pg_temp.wid(31));
select public.staging_set_rider_availability_v1(true,pg_temp.wid(30));
select ok(public.staging_delivery_workspace_v1() @> '{"available":false}' and pg_temp.row_for('test') is not null,
  'An old retry does not undo a newer decision or abandon a delivery');

insert into workspace_facts values ('packed',pg_temp.row_for('sandbox')),('out',pg_temp.row_for('test'));
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('other'),pg_temp.rev('sandbox'),gen_random_uuid())$$,
  'P0001','stale_transition','Foreign and missing orders cannot be acknowledged');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('test'),pg_temp.rev('sandbox'),gen_random_uuid())$$,
  'P0001','stale_transition','Revision cannot be reused on another assignment');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('test'),null,gen_random_uuid())$$,
  'P0001','invalid_request','No blind acknowledgement');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('test'),pg_temp.rev('test'),pg_temp.wid(30))$$,
  'P0001','request_conflict','Replay keys are shared across all workspace actions for that actor');
select is(public.staging_acknowledge_pickup_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),pg_temp.wid(32)),
  '{"ok":true}'::jsonb,'Packed assignment can be acknowledged before dispatch');
insert into workspace_facts values ('pickup',pg_temp.row_for('sandbox'));
select public.staging_acknowledge_pickup_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),pg_temp.wid(32));
select public.staging_acknowledge_pickup_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),gen_random_uuid());
select ok(pg_temp.row_for('sandbox')->>'picked_up_at' is not null and pg_temp.row_for('sandbox')=pg_temp.fact('pickup'),
  'Pickup time remains the original acknowledgement even after retries or a second tap');
select is(public.staging_acknowledge_pickup_v1(pg_temp.ord('test'),pg_temp.rev('test'),pg_temp.wid(33)),
  '{"ok":true}'::jsonb,'A rider can also acknowledge pickup after dispatch');
select throws_ok($$select public.staging_report_delivery_issue_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),
  'Address 9876543210',gen_random_uuid())$$,'P0001','invalid_request','No free text or customer data accepted');
select throws_ok($$select public.staging_report_delivery_issue_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),
  null,gen_random_uuid())$$,'P0001','invalid_request','Missing category denied');
select is(public.staging_report_delivery_issue_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),'pickup_delay',pg_temp.wid(34)),
  '{"ok":true}'::jsonb,'Category-only report accepted');
select public.staging_report_delivery_issue_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),'pickup_delay',pg_temp.wid(34));
select public.staging_report_delivery_issue_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),'pickup_delay',pg_temp.wid(35));
select throws_ok($$select public.staging_report_delivery_issue_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),
  'address_issue',pg_temp.wid(34))$$,'P0001','request_conflict','Report intent cannot change on replay');
select ok(jsonb_array_length(pg_temp.row_for('sandbox')->'issues')=1 and
  (select array_agg(k order by k) from jsonb_object_keys(pg_temp.row_for('sandbox')#>'{issues,0}') k)=array['category','reported_at'],
  'One open issue per category without the internal ticket id');
select pg_temp.sign_in(2);
insert into workspace_facts values ('dispatch',pg_temp.row_for('sandbox',true));
select ok(pg_temp.fact('dispatch')->>'rider_id'=pg_temp.wid(3)::text
  and pg_temp.fact('dispatch')->>'picked_up_at'=pg_temp.fact('pickup')->>'picked_up_at'
  and pg_temp.fact('dispatch')#>>'{issues,0,category}'='pickup_delay'
  and pg_temp.fact('dispatch')#>>'{issues,0,issue_id}' is not null,'Dispatcher sees pickup and an actionable issue');
reset role;
select ok(pg_temp.business_state()=pg_temp.fact('business'),'Availability, pickup and reports leave orders, dispatch, PIN, stock and captured payments unchanged');

create function pg_temp.close_issue(p_label text, p_revision text, p_request integer)
returns jsonb language sql as $$
  select public.staging_resolve_delivery_issue_v1((pg_temp.fact(p_label)#>>'{issues,0,issue_id}')::uuid,
    p_revision,pg_temp.wid(p_request));
$$;
set local role authenticated;
select pg_temp.sign_in(3);
select throws_ok($$select pg_temp.close_issue('dispatch',pg_temp.rev('sandbox'),36)$$,
  'P0001','forbidden','Riders cannot resolve dispatcher issues');
select pg_temp.sign_in(2);
select is(pg_temp.advance('sandbox','assign_rider',3),'packed','Existing dispatcher may re-select the current rider');
insert into workspace_facts values ('reselected',pg_temp.row_for('sandbox',true));
select ok(pg_temp.fact('reselected')->>'revision' <> pg_temp.fact('dispatch')->>'revision'
  and pg_temp.fact('reselected')->'picked_up_at'=pg_temp.fact('dispatch')->'picked_up_at'
  and pg_temp.fact('reselected')->'issues'=pg_temp.fact('dispatch')->'issues',
  'Re-selecting the same rider invalidates stale clients without losing active pickup or reports');
select is(pg_temp.advance('sandbox','dispatch'),'out_for_delivery','Only the explicit dispatcher transition dispatches the order');
insert into workspace_facts values ('dispatched',pg_temp.row_for('sandbox',true));
select ok(pg_temp.fact('dispatched')->>'revision' <> pg_temp.fact('reselected')->>'revision'
  and pg_temp.fact('dispatched')->'picked_up_at'=pg_temp.fact('dispatch')->'picked_up_at'
  and pg_temp.fact('dispatched')->'issues'=pg_temp.fact('dispatch')->'issues',
  'Ordinary dispatch changes the revision and preserves the current pickup and report');
select throws_ok($$select pg_temp.close_issue('dispatch',pg_temp.fact('dispatch')->>'revision',36)$$,
  'P0001','stale_transition','Dispatcher must refresh after a queue change');
select is(pg_temp.close_issue('dispatch',pg_temp.fact('dispatched')->>'revision',36),
  '{"ok":true}'::jsonb,'Dispatcher can close the current issue');
select is(pg_temp.close_issue('dispatch',pg_temp.fact('dispatched')->>'revision',36),
  '{"ok":true}'::jsonb,'Lost response can safely retry the same closure');
select throws_ok($$select pg_temp.close_issue('dispatch',pg_temp.fact('dispatched')->>'revision',37)$$,
  'P0001','stale_transition','Closed issue cannot be resolved a second time');
select pg_temp.sign_in(3);
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('sandbox'),
  pg_temp.fact('packed')->>'revision',pg_temp.wid(32))$$,'P0001','stale_transition','Rider cannot reuse a stale packed snapshot');
select is(pg_temp.row_for('sandbox')->'issues','[]'::jsonb,'Resolved report disappears for rider');
select public.staging_report_delivery_issue_v1(pg_temp.ord('sandbox'),pg_temp.rev('sandbox'),'pickup_delay',pg_temp.wid(38));
select pg_temp.sign_in(2);
select pg_temp.close_issue('dispatch',pg_temp.fact('dispatched')->>'revision',36);
insert into workspace_facts values ('reopened',pg_temp.row_for('sandbox',true));
select isnt(pg_temp.fact('reopened')#>>'{issues,0,issue_id}',pg_temp.fact('dispatch')#>>'{issues,0,issue_id}',
  'A subsequent incident gets its own id, unaffected by a retry for the old issue');
select throws_ok($$select pg_temp.close_issue('reopened',pg_temp.fact('dispatched')->>'revision',36)$$,
  'P0001','request_conflict','Closure key cannot resolve a different report');
select public.reassign_staging_delivery_v1(pg_temp.ord('sandbox'),pg_temp.wid(3),pg_temp.wid(4),gen_random_uuid(),'Test reassignment');
select pg_temp.sign_in(3);
select is(pg_temp.row_for('sandbox'),null,'Reassignment immediately removes the former rider’s order');
select throws_ok($$select public.staging_report_delivery_issue_v1(pg_temp.ord('sandbox'),
  pg_temp.fact('dispatched')->>'revision','pickup_delay',pg_temp.wid(38))$$,'P0001','stale_transition',
  'Even an exact report replay is refused after rider loss');
select pg_temp.sign_in(4);
select ok(pg_temp.row_for('sandbox') @> '{"picked_up_at":null,"issues":[]}',
  'Replacement rider never inherits prior pickup or incident data');
select pg_temp.sign_in(2);
select public.reassign_staging_delivery_v1(pg_temp.ord('sandbox'),pg_temp.wid(4),pg_temp.wid(3),gen_random_uuid(),'Test restore');
select throws_ok($$select pg_temp.close_issue('reopened',pg_temp.row_for('sandbox',true)->>'revision',39)$$,
  'P0001','stale_transition','Even a current revision cannot close an issue from an old assignment');
select pg_temp.sign_in(3);
select ok(pg_temp.row_for('sandbox') @> '{"picked_up_at":null,"issues":[]}'
  and pg_temp.rev('sandbox') <> pg_temp.fact('dispatched')->>'revision','A to B to A does not resurrect old state');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('sandbox'),
  pg_temp.fact('dispatched')->>'revision',gen_random_uuid())$$,'P0001','stale_transition',
  'Delayed retry after reassignment to the original rider cannot acknowledge the new pickup');

-- Safety holds do not suppress reporting, clear an existing hold or consume a PIN.
reset role;
savepoint expiry;
update zooget_private.inventory_lots set sell_through_on=(clock_timestamp() at time zone 'Asia/Kolkata')::date-1
where lot_id=pg_temp.wid(21);
set local role authenticated;
select is(pg_temp.row_for('held')->>'on_hold','true','Dated lot past cutoff is held');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('held'),pg_temp.rev('held'),pg_temp.wid(40))$$,
  'P0001','delivery_hold','Expired lot blocks pickup');
select is(public.staging_report_delivery_issue_v1(pg_temp.ord('held'),pg_temp.rev('held'),'safety_concern',pg_temp.wid(41)),
  '{"ok":true}'::jsonb,'A held rider can still flag a safety concern');
select is(pg_temp.row_for('held')->>'on_hold','true','Reports do not clear the safety gate');
rollback to expiry;
savepoint recall;
insert into zooget_private.product_recalls (lot_id, reason, opened_by, quarantined_units)
values (pg_temp.wid(21), 'Test recall', pg_temp.wid(6), 1);
set local role authenticated;
select is(pg_temp.row_for('held')->>'on_hold','true','A recall shows as a hold');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('held'),pg_temp.rev('held'),pg_temp.wid(42))$$,
  'P0001','delivery_hold','Recalled lot blocks pickup');
rollback to recall;
savepoint shortage;
insert into zooget_private.stock_discrepancies (
  order_id, product_id, name_en, name_ta, missing_units, reported_by, request_id
) values (pg_temp.ord('held'),pg_temp.wid(20),'Rice','அரிசி',1,pg_temp.wid(2),gen_random_uuid());
set local role authenticated;
select is(pg_temp.row_for('held')->>'on_hold','true','Unresolved shortage shows as a hold');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('held'),pg_temp.rev('held'),pg_temp.wid(43))$$,
  'P0001','delivery_hold','Shortage blocks pickup');
rollback to shortage;

-- Only the actor who actually completed the existing PIN handoff gets a
-- short delivery reference. No extra PIN path or customer data is returned.
set local role authenticated;
select pg_temp.sign_in(1);
insert into workspace_facts values ('pin',to_jsonb(public.get_order_delivery_pin_v1(pg_temp.ord('test'))));
select pg_temp.sign_in(3);
select is(pg_temp.advance('test','deliver',null,'invalid'),'pin_invalid','Existing PIN remains mandatory');
select is(public.staging_delivery_workspace_v1()->'history','[]'::jsonb,'Failed PIN is not a completed delivery');
select is(pg_temp.advance('test','deliver',null,pg_temp.fact('pin')#>>'{}'),'delivered','Verified PIN completes existing handoff');
select is(pg_temp.row_for('test'),null,'Delivered assignments leave active work');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('test'),
  pg_temp.fact('out')->>'revision',pg_temp.wid(33))$$,'P0001','stale_transition','Late pickup retries cannot change a delivery');
select ok(jsonb_array_length(public.staging_delivery_workspace_v1()->'history')=1
  and public.staging_delivery_workspace_v1()#>>'{history,0,order_reference}'=upper(left(pg_temp.ord('test')::text,8))
  and public.staging_delivery_workspace_v1()#>>'{history,0,delivered_at}' like '%+00:00'
  and (select array_agg(k order by k) from jsonb_object_keys(public.staging_delivery_workspace_v1()#>'{history,0}') k)
    = array['delivered_at','order_reference'],'History returns only a short reference and server delivery time');
select pg_temp.sign_in(4);
select is(public.staging_delivery_workspace_v1()->'history','[]'::jsonb,'No cross-rider history');
select pg_temp.sign_in(3);
reset role;
savepoint unverifiable;
update zooget_private.order_fulfillment_requests set actor_id=pg_temp.wid(4)
where order_id=pg_temp.ord('test') and action='deliver' and error_code is null;
select is(public.staging_delivery_workspace_v1()->'history','[]'::jsonb,'Assignment without matching successful handoff is not evidence');
rollback to unverifiable;
savepoint wrong_rail;
update zooget_private.checkout_payments set razorpay_test=false, provider_order_id='order_LiveLike'||replace(reservation_id::text,'-','')
where reservation_id in (select reservation_id from workspace_orders where label in ('test','held'));
select ok(public.staging_delivery_workspace_v1()->'history'='[]'::jsonb and pg_temp.row_for('held') is null,
  'Live-like unflagged payments are absent from assignment and history');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('held'),repeat('a',32),pg_temp.wid(40))$$,
  'P0001','stale_transition','Live-like order cannot be acknowledged');
rollback to wrong_rail;
savepoint unconfirmed;
update zooget_private.checkout_captures set disposition='refund_required'
where reservation_id=(select reservation_id from workspace_orders where label='held');
select is(pg_temp.row_for('held'),null,'Contradictory capture cannot support a test assignment');
rollback to unconfirmed;

select public.staging_set_rider_availability_v1(true,pg_temp.wid(44));
savepoint revoked;
update zooget_private.hub_staff_memberships set active=false where user_id=pg_temp.wid(3);
select throws_ok($$select public.staging_set_rider_availability_v1(true,pg_temp.wid(44))$$,
  'P0001','forbidden','Membership withdrawal blocks even a committed retry');
select throws_ok($$select public.staging_delivery_workspace_v1()$$,'P0001','forbidden','Revoked rider cannot access their prior history');
rollback to revoked;
savepoint expired;
update auth.sessions set not_after=now() where user_id=pg_temp.wid(3);
select throws_ok($$select public.staging_set_rider_availability_v1(true,pg_temp.wid(44))$$,
  'P0001','forbidden','Session expiry blocks replay');
select pg_temp.sign_in(2);
select ok(public.staging_dispatch_workspace_v1()->'riders' @> jsonb_build_array(jsonb_build_object(
  'rider_id',pg_temp.wid(3),'available',false,'availability_updated_at',null)),
  'Expired declarations stop showing available and do not resurrect an older declaration');
rollback to expired;
savepoint banned;
update auth.users set banned_until=now()+interval '1 day' where id=pg_temp.wid(3);
select throws_ok($$select public.staging_delivery_workspace_v1()$$,'P0001','forbidden','Banned account denied');
rollback to banned;
savepoint signed_out;
delete from auth.sessions where user_id=pg_temp.wid(3);
select throws_ok($$select public.staging_delivery_workspace_v1()$$,'P0001','forbidden','Access token alone cannot outlive logout');
rollback to signed_out;
savepoint designated;
insert into zooget_private.production_pilot_deployment default values;
set local role authenticated;
select throws_ok($$select public.staging_delivery_workspace_v1()$$,'P0001','fulfillment_disabled','Designation disables rider reads');
select throws_ok($$select public.staging_set_rider_availability_v1(true,pg_temp.wid(44))$$,
  'P0001','fulfillment_disabled','Designation disables committed availability replays');
select throws_ok($$select public.staging_acknowledge_pickup_v1(pg_temp.ord('held'),repeat('a',32),gen_random_uuid())$$,
  'P0001','fulfillment_disabled','Designation disables pickup');
select throws_ok($$select public.staging_report_delivery_issue_v1(pg_temp.ord('held'),repeat('a',32),'address_issue',gen_random_uuid())$$,
  'P0001','fulfillment_disabled','Designation disables issue intake');
select pg_temp.sign_in(2);
select throws_ok($$select public.staging_dispatch_workspace_v1()$$,'P0001','fulfillment_disabled','Designation disables dispatcher reads');
select throws_ok($$select pg_temp.close_issue('dispatch',pg_temp.fact('dispatched')->>'revision',36)$$,
  'P0001','fulfillment_disabled','Designation disables resolution');
rollback to designated;

-- Exercise the bounded history with 26 actual simulated handoffs. The first
-- one must fall off the end, leaving only the latest 25 in reverse time order.
do $$
declare
  v_label text;
  v_reservation uuid;
  v_pin text;
begin
  for n in 1..25 loop
    v_label := 'completed-' || n;
    perform pg_temp.sign_in(1);
    select reservation_id into strict v_reservation from public.reserve_checkout_v2(9.5, 78.5,
      jsonb_build_array(jsonb_build_object('product_id', pg_temp.wid(20), 'quantity', 1)), gen_random_uuid(),
      'Private customer home', 'Private landmark');
    insert into workspace_orders select v_label, order_id, reservation_id
      from public.place_staging_test_order_v1(pg_temp.wid(1), v_reservation);
    perform pg_temp.sign_in(2);
    perform pg_temp.advance(v_label, 'start_picking');
    perform public.confirm_picked_lot_v1(pg_temp.ord(v_label), pg_temp.wid(20), 'WORK-457');
    perform pg_temp.advance(v_label, 'pack');
    perform pg_temp.advance(v_label, 'assign_rider', 3);
    perform pg_temp.advance(v_label, 'dispatch');
    perform pg_temp.sign_in(1);
    v_pin := public.get_order_delivery_pin_v1(pg_temp.ord(v_label));
    perform pg_temp.sign_in(3);
    if pg_temp.advance(v_label, 'deliver', null, v_pin) is distinct from 'delivered' then
      raise exception 'fixture handoff failed';
    end if;
  end loop;
end;
$$;
set local role authenticated;
insert into workspace_facts values ('recent',public.staging_delivery_workspace_v1()->'history');
select is(jsonb_array_length(pg_temp.fact('recent')),25,'Delivery history is bounded to 25 successful handoffs');
select ok(pg_temp.fact('recent')#>>'{0,order_reference}'=upper(left(pg_temp.ord('completed-25')::text,8))
  and pg_temp.fact('recent')#>>'{24,order_reference}'=upper(left(pg_temp.ord('completed-1')::text,8)),
  'Newest first, dropping the first test delivery');
select ok(public.staging_delivery_workspace_v1()::text !~* 'Private customer|Private landmark|PRIVATE-LOT|pay_Workspace|latitude|longitude|delivery_pin',
  'Recent activity retains no customer address, geo, challenge, trace details or payment id');

select * from finish();
rollback;
