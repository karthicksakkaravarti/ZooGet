-- Rehearsal-only coordination. Never change fulfillment, a delivery challenge,
-- the pickup/lot trace, stock, a payout, or the authority to dispatch.
create table zooget_private.staging_delivery_events (
  event_no bigint generated always as identity,
  actor_id uuid not null,
  request_id uuid not null,
  action text not null check (action in ('availability', 'pickup', 'report', 'resolve')),
  recorded_at timestamptz not null default clock_timestamp(),
  available boolean,
  session_hash bytea,
  order_id uuid references zooget_private.checkout_orders (id),
  assigned_at timestamptz,
  revision text check (revision collate "C" ~ '^[0-9a-f]{32}$'),
  category text check (category in ('pickup_delay', 'address_issue', 'customer_unreachable', 'vehicle_issue', 'safety_concern')),
  issue_id uuid,
  primary key (actor_id, request_id),
  check ((action = 'availability') = (available is not null)
    and (action = 'availability') = (session_hash is not null)
    and (action = 'availability') = (order_id is null)
    and (action = 'availability') = (assigned_at is null)
    and (action = 'availability') = (revision is null)
    and (action = 'report') = (category is not null)
    and (action in ('report', 'resolve')) = (issue_id is not null))
);
create index staging_delivery_availability_idx on zooget_private.staging_delivery_events (actor_id, event_no desc)
  where action = 'availability';
create index staging_delivery_assignment_idx on zooget_private.staging_delivery_events (order_id, actor_id, assigned_at);
create index staging_delivery_issue_idx on zooget_private.staging_delivery_events (issue_id) where action = 'report';
create unique index staging_delivery_resolution_idx on zooget_private.staging_delivery_events (issue_id) where action = 'resolve';

alter table zooget_private.staging_delivery_events enable row level security;
revoke all on zooget_private.staging_delivery_events from public, anon, authenticated, service_role;
revoke all on sequence zooget_private.staging_delivery_events_event_no_seq from public, anon, authenticated, service_role;

-- Never trust a user id, hub or role supplied by a client. The same guard
-- executes before every retry, even for a previously successful request.
create function zooget_private.staging_workspace_actor(p_role text)
returns uuid language plpgsql stable set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
begin
  if zooget_private.production_pilot_is_designated() then raise exception 'fulfillment_disabled'; end if;
  if v_actor is null or auth.jwt()->>'sub' is distinct from v_actor::text or not exists (
    select 1 from zooget_private.hub_staff_memberships m
    join auth.users u on u.id = m.user_id
    join auth.sessions s on s.user_id = u.id and s.id::text = auth.jwt()->>'session_id'
    where m.hub_slug = 'ramanathapuram-city-center' and m.user_id = v_actor and m.active and m.role = p_role
      and u.deleted_at is null and not u.is_anonymous and (u.banned_until is null or u.banned_until <= statement_timestamp())
      and s.created_at <= statement_timestamp() and (s.not_after is null or s.not_after > statement_timestamp())
  ) then raise exception 'forbidden'; end if;
  return v_actor;
end;
$$;

-- A declaration is advisory, not a shift, dispatch permission or evidence
-- of attendance. Invalidate a revoked session without reviving an older one.
create view zooget_private.staging_rider_signals as
  select m.user_id as rider_id, m.display_name as name, coalesce(e.available, false) as available,
    e.recorded_at as availability_updated_at
  from zooget_private.hub_staff_memberships m
  left join lateral (
    select a.available, a.recorded_at, a.session_hash
    from zooget_private.staging_delivery_events a
    where a.actor_id = m.user_id and a.action = 'availability'
    order by a.event_no desc limit 1
  ) e on exists (
    select 1 from auth.sessions s join auth.users u on u.id = s.user_id
    where s.user_id = m.user_id and sha256(uuid_send(s.id)) = e.session_hash
      and s.created_at <= e.recorded_at and (s.not_after is null or s.not_after > statement_timestamp())
      and u.deleted_at is null and not u.is_anonymous and (u.banned_until is null or u.banned_until <= statement_timestamp())
  )
  where m.hub_slug = 'ramanathapuram-city-center' and m.role = 'rider' and m.active;

-- Only the exact confirmed sandbox / Razorpay-test capture accepted for this
-- hub. The generic queue's is_test_order flag alone is not authorization.
create view zooget_private.staging_workspace_orders as
  select o.id as order_id, o.rider_id, o.status, o.created_at, o.fulfillment_updated_at as updated_at
  from zooget_private.checkout_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
    and r.items = o.items and r.subtotal_paise = o.subtotal_paise
  join zooget_private.checkout_payments p on p.reservation_id = r.id and p.hub_slug = r.hub_slug
  join zooget_private.staging_receipt_orders a on a.order_id = o.id and a.reservation_id = r.id
  where o.hub_slug = 'ramanathapuram-city-center' and o.rider_id is not null
    and p.pilot_quote_id is null and a.kind in ('sandbox', 'razorpay_test')
    and isfinite(o.created_at) and o.fulfillment_updated_at between o.created_at and statement_timestamp()
    and not exists (select 1 from zooget_private.checkout_order_cancellations c where c.order_id = o.id)
    and not exists (select 1 from zooget_private.pilot_order_cancellations c where c.order_id = o.id)
    and not exists (select 1 from zooget_private.checkout_capture_refunds c where c.case_id = a.case_id);

-- The assignment starts with the first event after a DIFFERENT rider last
-- held the order. Re-selecting the same rider or dispatching changes the
-- queue revision, but keeps the pickup and reports. A -> B -> A starts over.
create view zooget_private.staging_workspace_assignments as
  select o.order_id, o.rider_id, o.status, o.updated_at, a.assigned_at,
    md5(concat_ws(':', o.order_id, o.rider_id, o.status, extract(epoch from o.updated_at),
      extract(epoch from a.assigned_at))) as revision
  from zooget_private.staging_workspace_orders o
  join zooget_private.hub_staff_memberships m on m.hub_slug = 'ramanathapuram-city-center'
    and m.user_id = o.rider_id and m.role = 'rider' and m.active
  cross join lateral (
    with changes as (
      select f.result_updated_at as changed_at, f.result_rider_id as rider_id
      from zooget_private.order_fulfillment_requests f
      where f.order_id = o.order_id and f.action = 'assign_rider' and f.error_code is null
        and f.result_status = 'packed' and f.result_rider_id = f.requested_rider_id
      union all
      select d.reassigned_at, d.new_rider_id from zooget_private.delivery_reassignment_requests d
      where d.order_id = o.order_id
    )
    select min(changed_at) as assigned_at, max(changed_at) as latest_at
    from changes where rider_id = o.rider_id and changed_at > coalesce(
      (select max(changed_at) from changes where rider_id is distinct from o.rider_id), '-infinity'::timestamptz)
  ) a
  where o.status in ('packed', 'out_for_delivery')
    and a.assigned_at >= o.created_at and a.latest_at <= o.updated_at
    and (a.latest_at = o.updated_at or (o.status = 'out_for_delivery' and exists (
      select 1 from zooget_private.order_fulfillment_requests f
      where f.order_id = o.order_id and f.action = 'dispatch' and f.result_rider_id = o.rider_id
        and f.result_status = o.status and f.result_updated_at = o.updated_at and f.error_code is null
    )))
    and (o.status = 'out_for_delivery') = exists (
      select 1 from zooget_private.order_delivery_challenges c where c.order_id = o.order_id
    )
    and not exists (select 1 from zooget_private.order_fulfillment_requests f
      where f.order_id = o.order_id and f.action = 'deliver' and f.result_status = 'delivered' and f.error_code is null)
    and not exists (select 1 from zooget_private.checkout_order_item_refunds r where r.order_id = o.order_id);

create function zooget_private.staging_delivery_held(p_order_id uuid, p_at timestamptz)
returns boolean language sql stable set search_path = '' as $$
  select zooget_private.order_lot_date_held(p_order_id, 'ramanathapuram-city-center', p_at)
    or exists (select 1 from zooget_private.order_inventory_lots t
      left join zooget_private.product_recalls r using (lot_id)
      where t.order_id = p_order_id and (r.lot_id is not null or t.picked_at is null))
    or exists (select 1 from zooget_private.stock_discrepancies d where d.order_id = p_order_id and d.resolved_at is null);
$$;

-- Duplicate reports share one issue id until the dispatcher closes it.
-- A subsequent incident receives its own id and cannot be closed by an old retry.
create view zooget_private.staging_open_delivery_issues as
  select e.order_id, e.actor_id as rider_id, e.assigned_at, e.issue_id, e.category, min(e.recorded_at) as reported_at
  from zooget_private.staging_delivery_events e
  where e.action = 'report' and not exists (
    select 1 from zooget_private.staging_delivery_events r where r.action = 'resolve' and r.issue_id = e.issue_id
  )
  group by e.order_id, e.actor_id, e.assigned_at, e.issue_id, e.category;

revoke all on zooget_private.staging_rider_signals, zooget_private.staging_workspace_orders,
  zooget_private.staging_workspace_assignments, zooget_private.staging_open_delivery_issues
from public, anon, authenticated, service_role;

create function zooget_private.staging_workspace_snapshot(p_dispatch boolean)
returns jsonb language plpgsql stable set search_path = '' set timezone = 'UTC' as $$
declare
  v_actor uuid := zooget_private.staging_workspace_actor(case when p_dispatch then 'dispatcher' else 'rider' end);
  v_assignments jsonb;
  v_history jsonb;
  v_result jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
    'order_id', a.order_id, 'status', a.status, 'updated_at', a.updated_at, 'revision', a.revision,
    'on_hold', zooget_private.staging_delivery_held(a.order_id, statement_timestamp()),
    'picked_up_at', (select min(e.recorded_at) from zooget_private.staging_delivery_events e
      where e.action = 'pickup' and e.order_id = a.order_id and e.actor_id = a.rider_id and e.assigned_at = a.assigned_at),
    'issues', (select coalesce(jsonb_agg(jsonb_build_object('category', i.category, 'reported_at', i.reported_at)
      || case when p_dispatch then jsonb_build_object('issue_id', i.issue_id) else '{}'::jsonb end
      order by i.reported_at, i.issue_id), '[]'::jsonb)
      from zooget_private.staging_open_delivery_issues i where i.order_id = a.order_id
        and i.rider_id = a.rider_id and i.assigned_at = a.assigned_at))
    || case when p_dispatch then jsonb_build_object('rider_id', a.rider_id) else '{}'::jsonb end
    order by a.updated_at, a.order_id), '[]'::jsonb)
  into v_assignments from zooget_private.staging_workspace_assignments a
  where p_dispatch or a.rider_id = v_actor;

  if p_dispatch then
    select jsonb_build_object('riders', coalesce(jsonb_agg(to_jsonb(s) order by s.name, s.rider_id), '[]'::jsonb))
    into v_result from zooget_private.staging_rider_signals s;
  else
    -- A successful handoff by THIS actor, not merely whoever was last assigned.
    select coalesce(jsonb_agg(jsonb_build_object('order_reference', upper(left(h.order_id::text, 8)),
      'delivered_at', h.updated_at) order by h.updated_at desc, h.order_id), '[]'::jsonb)
    into v_history from (
      select o.order_id, o.updated_at from zooget_private.staging_workspace_orders o
      where o.rider_id = v_actor and o.status = 'delivered' and exists (
        select 1 from zooget_private.order_fulfillment_requests f
        where f.order_id = o.order_id and f.action = 'deliver' and f.actor_id = v_actor and f.result_rider_id = v_actor
          and f.result_status = 'delivered' and f.result_updated_at = o.updated_at and f.error_code is null
          and f.recorded_at between o.updated_at and statement_timestamp()
      ) order by o.updated_at desc, o.order_id limit 25
    ) h;
    select jsonb_build_object('available', s.available, 'availability_updated_at', s.availability_updated_at,
      'history', v_history) into v_result from zooget_private.staging_rider_signals s where s.rider_id = v_actor;
  end if;
  return v_result || jsonb_build_object('assignments', v_assignments);
end;
$$;

create function zooget_private.record_staging_delivery_event(
  p_action text, p_request_id uuid, p_order_id uuid default null, p_revision text default null,
  p_category text default null, p_issue_id uuid default null, p_available boolean default null
)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_role text := case when p_action = 'resolve' then 'dispatcher' else 'rider' end;
  v_actor uuid := zooget_private.staging_workspace_actor(v_role);
  v_order_id uuid := p_order_id;
  v_issue_id uuid := p_issue_id;
  v_session uuid;
  v_assignment zooget_private.staging_workspace_assignments%rowtype;
  v_previous zooget_private.staging_delivery_events%rowtype;
begin
  if p_request_id is null or (p_action = 'availability' and p_available is null)
    or (p_action <> 'availability' and (p_revision collate "C" ~ '^[0-9a-f]{32}$') is not true)
    or (p_action in ('pickup', 'report') and p_order_id is null)
    or (p_action = 'resolve' and p_issue_id is null)
    or (p_action = 'report' and (p_category in
      ('pickup_delay', 'address_issue', 'customer_unreachable', 'vehicle_issue', 'safety_concern')) is not true)
  then raise exception 'invalid_request'; end if;

  -- Serialize retries across actions and orders for one actor. Coordinate with
  -- deployment designation, then the existing assignment and handoff locks.
  perform pg_advisory_xact_lock(hashtextextended(v_actor::text, 4570));
  perform 1 from zooget_private.hubs h where h.slug = 'ramanathapuram-city-center' for share;
  if not found or zooget_private.production_pilot_is_designated() then raise exception 'fulfillment_disabled'; end if;
  if p_action = 'resolve' then
    select e.order_id into v_order_id from zooget_private.staging_delivery_events e
    where e.issue_id = p_issue_id and e.action = 'report' limit 1;
    if not found then raise exception 'stale_transition'; end if;
  end if;
  if v_order_id is not null then
    perform 1 from zooget_private.checkout_orders o
    join zooget_private.hub_staff_memberships m on m.user_id = o.rider_id and m.hub_slug = o.hub_slug
      and m.active and m.role = 'rider'
    where o.id = v_order_id and o.hub_slug = 'ramanathapuram-city-center'
      and (v_role = 'dispatcher' or o.rider_id = v_actor)
    for update of o for share of m;
    if not found then raise exception 'stale_transition'; end if;
    select a.* into v_assignment from zooget_private.staging_workspace_assignments a
    where a.order_id = v_order_id and a.revision = p_revision and (v_role = 'dispatcher' or a.rider_id = v_actor);
    if not found then raise exception 'stale_transition'; end if;
    if p_action = 'pickup' then
      perform zooget_private.lock_traced_order_catalog(v_order_id, 'ramanathapuram-city-center');
    end if;
  end if;

  -- Revalidate after waiting on order/catalog locks. Never apply a pending
  -- retry as a different actor, after logout or after membership withdrawal.
  select s.id into v_session from zooget_private.hub_staff_memberships m
  join auth.users u on u.id = m.user_id
  join auth.sessions s on s.user_id = u.id and s.id::text = auth.jwt()->>'session_id'
  where m.hub_slug = 'ramanathapuram-city-center' and m.user_id = v_actor and m.active and m.role = v_role
    and u.deleted_at is null and not u.is_anonymous and (u.banned_until is null or u.banned_until <= clock_timestamp())
    and s.created_at <= clock_timestamp() and (s.not_after is null or s.not_after > clock_timestamp())
  for share of m, u, s;
  if not found then raise exception 'forbidden'; end if;

  select * into v_previous from zooget_private.staging_delivery_events e
  where e.actor_id = v_actor and e.request_id = p_request_id;
  if found then
    if (v_previous.action, v_previous.order_id, v_previous.revision, v_previous.category, v_previous.available)
        is distinct from (p_action, v_order_id, p_revision, p_category, p_available)
      or (p_action = 'resolve' and v_previous.issue_id <> p_issue_id)
    then raise exception 'request_conflict'; end if;
    return '{"ok":true}'::jsonb;
  end if;

  if p_action = 'pickup' and zooget_private.staging_delivery_held(v_order_id, clock_timestamp()) then
    raise exception 'delivery_hold';
  elsif p_action = 'report' then
    select i.issue_id into v_issue_id from zooget_private.staging_open_delivery_issues i
    where i.order_id = v_order_id and i.assigned_at = v_assignment.assigned_at
      and i.rider_id = v_actor and i.category = p_category;
    if not found then v_issue_id := gen_random_uuid(); end if;
  elsif p_action = 'resolve' and not exists (
    select 1 from zooget_private.staging_open_delivery_issues i where i.issue_id = p_issue_id
      and i.order_id = v_order_id and i.rider_id = v_assignment.rider_id and i.assigned_at = v_assignment.assigned_at
  ) then raise exception 'stale_transition'; end if;

  insert into zooget_private.staging_delivery_events (
    actor_id, request_id, action, available, session_hash, order_id, assigned_at, revision, category, issue_id
  ) values (
    v_actor, p_request_id, p_action, p_available, case when p_action = 'availability' then sha256(uuid_send(v_session)) end,
    v_order_id, v_assignment.assigned_at, p_revision, p_category, v_issue_id
  );
  return '{"ok":true}'::jsonb;
end;
$$;

create function public.staging_delivery_workspace_v1()
returns jsonb language sql stable security definer set search_path = '' as $$
  select zooget_private.staging_workspace_snapshot(false);
$$;
create function public.staging_dispatch_workspace_v1()
returns jsonb language sql stable security definer set search_path = '' as $$
  select zooget_private.staging_workspace_snapshot(true);
$$;
create function public.staging_set_rider_availability_v1(p_available boolean, p_request_id uuid)
returns jsonb language sql security definer set search_path = '' as $$
  select zooget_private.record_staging_delivery_event('availability', p_request_id, p_available => p_available);
$$;
create function public.staging_acknowledge_pickup_v1(p_order_id uuid, p_revision text, p_request_id uuid)
returns jsonb language sql security definer set search_path = '' as $$
  select zooget_private.record_staging_delivery_event('pickup', p_request_id, p_order_id, p_revision);
$$;
create function public.staging_report_delivery_issue_v1(p_order_id uuid, p_revision text, p_category text, p_request_id uuid)
returns jsonb language sql security definer set search_path = '' as $$
  select zooget_private.record_staging_delivery_event('report', p_request_id, p_order_id, p_revision, p_category);
$$;
create function public.staging_resolve_delivery_issue_v1(p_issue_id uuid, p_revision text, p_request_id uuid)
returns jsonb language sql security definer set search_path = '' as $$
  select zooget_private.record_staging_delivery_event('resolve', p_request_id, p_revision => p_revision, p_issue_id => p_issue_id);
$$;

revoke all on function zooget_private.staging_workspace_actor(text),
  zooget_private.staging_delivery_held(uuid, timestamptz), zooget_private.staging_workspace_snapshot(boolean),
  zooget_private.record_staging_delivery_event(text, uuid, uuid, text, text, uuid, boolean),
  public.staging_delivery_workspace_v1(), public.staging_dispatch_workspace_v1(),
  public.staging_set_rider_availability_v1(boolean, uuid), public.staging_acknowledge_pickup_v1(uuid, text, uuid),
  public.staging_report_delivery_issue_v1(uuid, text, text, uuid), public.staging_resolve_delivery_issue_v1(uuid, text, uuid)
from public, anon, authenticated, service_role;
grant execute on function public.staging_delivery_workspace_v1(), public.staging_dispatch_workspace_v1(),
  public.staging_set_rider_availability_v1(boolean, uuid), public.staging_acknowledge_pickup_v1(uuid, text, uuid),
  public.staging_report_delivery_issue_v1(uuid, text, text, uuid), public.staging_resolve_delivery_issue_v1(uuid, text, uuid)
to authenticated;
