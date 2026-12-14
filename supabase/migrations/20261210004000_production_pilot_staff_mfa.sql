-- Only trust the signed Auth session claim. An undesignated database retains
-- its existing rehearsal access, while a paused pilot still requires MFA.
create function zooget_private.pilot_staff_mfa_satisfied()
returns boolean
language sql
stable
set search_path = ''
as $$
  select not zooget_private.production_pilot_is_designated()
    or coalesce(auth.jwt()->>'aal' = 'aal2', false);
$$;

create function zooget_private.require_pilot_staff_mfa()
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if not zooget_private.pilot_staff_mfa_satisfied() then
    raise insufficient_privilege using message = 'mfa_required';
  end if;
end;
$$;

create function public.pilot_staff_mfa_status_v1(p_hub_slug text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
begin
  if v_actor_id is null or p_hub_slug is distinct from 'ramanathapuram-city-center' then
    raise insufficient_privilege using message = 'forbidden';
  end if;
  if not zooget_private.production_pilot_is_designated() then
    return 'not_required';
  end if;
  if not exists (
    select 1 from zooget_private.hub_staff_memberships m
    where m.hub_slug = p_hub_slug and m.user_id = v_actor_id and m.active
      and m.role in ('admin', 'picker', 'dispatcher')
  ) then
    raise insufficient_privilege using message = 'forbidden';
  end if;
  return case when zooget_private.pilot_staff_mfa_satisfied() then 'verified' else 'mfa_required' end;
end;
$$;

create or replace function public.admin_hub_access_v1(p_hub_slug text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_hub_slug is not distinct from 'ramanathapuram-city-center'
    and zooget_private.pilot_staff_mfa_satisfied()
    and exists (
      select 1 from zooget_private.hub_staff_memberships m
      where m.hub_slug = p_hub_slug and m.user_id = auth.uid() and m.role = 'admin' and m.active
    );
$$;

create or replace function zooget_private.lock_admin_membership(p_hub_slug text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_hub_slug is distinct from 'ramanathapuram-city-center' then
    raise exception 'forbidden';
  end if;
  perform 1 from zooget_private.hub_staff_memberships m
  where m.hub_slug = p_hub_slug and m.user_id = auth.uid() and m.role = 'admin' and m.active
  for share;
  if not found then
    raise exception 'forbidden';
  end if;
  perform zooget_private.require_pilot_staff_mfa();
end;
$$;

-- Paid lot operations share this environment check. Existing lot and
-- membership locks still control both picker and admin mutations.
create or replace function zooget_private.require_lot_environment(
  p_pilot boolean, p_hub_slug text default 'ramanathapuram-city-center'
)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'wrong_environment';
  end if;
  if p_hub_slug is distinct from 'ramanathapuram-city-center' then
    raise exception 'forbidden';
  end if;
  perform zooget_private.require_pilot_staff_mfa();
end;
$$;

create or replace function public.hub_pilot_stock_discrepancies_v1(p_hub_slug text)
returns setof zooget_private.stock_discrepancy_summary
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_pilot_staff_mfa();
  return query select * from zooget_private.hub_stock_discrepancies(p_hub_slug, true);
end;
$$;

create or replace function public.report_pilot_stock_discrepancy_v1(
  p_order_id uuid, p_product_id uuid, p_missing_units integer, p_request_id uuid
)
returns setof zooget_private.stock_discrepancy_summary
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_pilot_staff_mfa();
  return query select * from zooget_private.report_stock_discrepancy(
    p_order_id, p_product_id, p_missing_units, p_request_id, true
  );
end;
$$;

create or replace function public.reassign_pilot_delivery_v1(
  p_order_id uuid, p_expected_rider_id uuid, p_new_rider_id uuid, p_request_id uuid, p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_pilot_staff_mfa();
  return zooget_private.reassign_delivery(
    p_order_id, p_expected_rider_id, p_new_rider_id, p_request_id, p_reason, true
  );
end;
$$;

-- The mixed transition route is shared by both delivery apps. Require MFA
-- before an operator action reaches its lock or replay, and keep the existing
-- assigned-rider and PIN checks on handoff.
alter function public.advance_order_fulfillment_v1(uuid, text, uuid, uuid, text) set schema zooget_private;

create function public.advance_order_fulfillment_v1(
  p_order_id uuid, p_action text, p_request_id uuid,
  p_rider_id uuid default null, p_delivery_pin text default null
)
returns table (order_id uuid, status text, updated_at timestamptz, rider_id uuid, error_code text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_action in ('start_picking', 'pack', 'assign_rider', 'dispatch') then
    perform zooget_private.require_pilot_staff_mfa();
  end if;
  return query select * from zooget_private.advance_order_fulfillment_v1(
    p_order_id, p_action, p_request_id, p_rider_id, p_delivery_pin
  );
end;
$$;

-- Filter elevated roles before building the queue and rider roster. A rider
-- with another staff membership can still see only their assigned deliveries
-- from a single-factor session in the paid pilot.
create or replace function public.hub_fulfillment_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_can_operate boolean := zooget_private.pilot_staff_mfa_satisfied();
  v_has_role boolean;
  v_roles text[];
  v_picker boolean;
  v_dispatcher boolean;
  v_rider boolean;
  v_riders jsonb := '[]'::jsonb;
  v_orders jsonb;
begin
  select array_agg(m.role order by m.role) filter (where v_can_operate or m.role = 'rider'),
    count(*) > 0
  into v_roles, v_has_role
  from zooget_private.hub_staff_memberships as m
  where m.hub_slug = p_hub_slug and m.user_id = v_actor_id and m.active
    and m.role in ('picker', 'dispatcher', 'rider');

  if v_roles is null then
    if v_has_role then
      perform zooget_private.require_pilot_staff_mfa();
    end if;
    raise exception 'forbidden';
  end if;

  v_picker := 'picker' = any(v_roles);
  v_dispatcher := 'dispatcher' = any(v_roles);
  v_rider := 'rider' = any(v_roles);

  if v_dispatcher then
    select coalesce(jsonb_agg(jsonb_build_object('rider_id', m.user_id, 'name', m.display_name)
      order by m.display_name, m.user_id), '[]'::jsonb)
    into v_riders
    from zooget_private.hub_staff_memberships as m
    where m.hub_slug = p_hub_slug and m.role = 'rider' and m.active;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'order_id', o.id,
    'status', o.status,
    'created_at', o.created_at,
    'updated_at', coalesce(o.fulfillment_updated_at, o.created_at),
    'subtotal_paise', o.subtotal_paise,
    'items', o.items,
    'rider_id', o.rider_id,
    'rider_name', case when v_dispatcher or (v_rider and o.rider_id = v_actor_id) then assigned.display_name end,
    'is_test_order', p.razorpay_test or coalesce(p.provider_order_id =
      'sandbox_order_' || replace(o.reservation_id::text, '-', ''), false),
    'latitude', case when v_dispatcher or (v_rider and o.rider_id = v_actor_id) then r.latitude end,
    'longitude', case when v_dispatcher or (v_rider and o.rider_id = v_actor_id) then r.longitude end,
    'delivery_address', case when a.reservation_id is not null
      and (v_dispatcher or (v_rider and o.rider_id = v_actor_id and assigned.active))
      then jsonb_build_object('address_line', a.address_line, 'landmark', a.landmark) end,
    'recall_hold', trace.is_recalled,
    'trace_lots', case when v_picker then trace.lines else '[]'::jsonb end,
    'stock_discrepancy', stock.is_held,
    'can_report_stock_discrepancy', v_picker and o.status = 'picking'
      and o.hub_slug = 'ramanathapuram-city-center' and not trace.is_recalled
      and exists (select 1 from zooget_private.staging_order_cancel_method(o.reservation_id, o.subtotal_paise)),
    'allowed_actions', array_remove(array[
      case when o.status = 'confirmed' and v_picker and not trace.is_recalled then 'start_picking' end,
      case when o.status = 'picking' and v_picker and not stock.is_held and not trace.unverified
        and not trace.is_recalled then 'pack' end,
      case when o.status = 'packed' and v_dispatcher and jsonb_array_length(v_riders) > 0
        and not trace.is_recalled then 'assign_rider' end,
      case when o.status = 'packed' and v_dispatcher and assigned.active and not trace.is_recalled then 'dispatch' end,
      case when o.status = 'out_for_delivery' and v_rider and o.rider_id = v_actor_id
        and not trace.is_recalled then 'deliver' end
    ], null)
  ) order by o.created_at, o.id), '[]'::jsonb)
  into v_orders
  from zooget_private.checkout_orders as o
  join zooget_private.checkout_payments as p on p.reservation_id = o.reservation_id
  left join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  left join zooget_private.checkout_delivery_addresses as a on a.reservation_id = o.reservation_id
  left join zooget_private.hub_staff_memberships as assigned
    on assigned.hub_slug = o.hub_slug and assigned.user_id = o.rider_id and assigned.role = 'rider'
  cross join lateral (
    select exists(
      select 1 from zooget_private.stock_discrepancies d where d.order_id = o.id and d.resolved_at is null
    ) as is_held
  ) stock
  cross join lateral (
    select coalesce(bool_or(r.lot_id is not null), false) as is_recalled,
      coalesce(bool_or(t.picked_at is null), false) as unverified,
      coalesce(jsonb_agg(jsonb_build_object('product_id', t.product_id, 'lot_code', l.lot_code,
        'quantity', t.quantity, 'pick_verified', t.picked_at is not null) order by t.product_id), '[]'::jsonb) as lines
    from zooget_private.order_inventory_lots t
    join zooget_private.inventory_lots l using (lot_id, product_id)
    left join zooget_private.product_recalls r using (lot_id)
    where t.order_id = o.id
  ) trace
  where o.hub_slug = p_hub_slug and o.status not in ('delivered', 'cancelled')
    and (v_picker or v_dispatcher or (v_rider and o.rider_id = v_actor_id));

  return jsonb_build_object('roles', v_roles, 'riders', v_riders, 'orders', v_orders);
end;
$$;

revoke all on function zooget_private.pilot_staff_mfa_satisfied(),
  zooget_private.require_pilot_staff_mfa(),
  zooget_private.advance_order_fulfillment_v1(uuid, text, uuid, uuid, text),
  public.advance_order_fulfillment_v1(uuid, text, uuid, uuid, text),
  public.pilot_staff_mfa_status_v1(text)
from public, anon, authenticated, service_role;

grant execute on function public.advance_order_fulfillment_v1(uuid, text, uuid, uuid, text),
  public.pilot_staff_mfa_status_v1(text) to authenticated;
