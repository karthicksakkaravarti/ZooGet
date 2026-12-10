alter table zooget_private.checkout_orders
  add column status text not null default 'confirmed',
  add column fulfillment_updated_at timestamptz,
  add column rider_id uuid,
  add constraint checkout_order_fulfillment_status check (
    status in ('confirmed', 'picking', 'packed', 'out_for_delivery', 'delivered')
  ),
  add constraint checkout_order_rider_required check (status not in ('out_for_delivery', 'delivered') or rider_id is not null);

create index checkout_orders_active_hub_idx
  on zooget_private.checkout_orders (hub_slug, created_at, id) where status <> 'delivered';

create table zooget_private.hub_staff_memberships (
  hub_slug text not null references zooget_private.hubs (slug),
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null check (role in ('picker', 'dispatcher', 'rider')),
  active boolean not null default false,
  display_name text,
  primary key (hub_slug, user_id, role),
  check (not active or role <> 'rider' or nullif(btrim(display_name), '') is not null)
);

-- The PIN must be retrievable by the customer; it is only held in this private table until delivery.
create table zooget_private.order_delivery_challenges (
  order_id uuid primary key references zooget_private.checkout_orders (id) on delete cascade,
  pin text not null check (pin ~ '^[0-9]{6}$'),
  failed_attempts integer not null default 0 check (failed_attempts between 0 and 5),
  window_started_at timestamptz
);

create table zooget_private.order_fulfillment_requests (
  order_id uuid not null references zooget_private.checkout_orders (id),
  actor_id uuid not null,
  request_id uuid not null,
  action text not null,
  requested_rider_id uuid,
  result_status text not null,
  result_updated_at timestamptz not null,
  result_rider_id uuid,
  error_code text,
  recorded_at timestamptz not null default clock_timestamp(),
  primary key (order_id, actor_id, request_id)
);

alter table zooget_private.hub_staff_memberships enable row level security;
alter table zooget_private.order_delivery_challenges enable row level security;
alter table zooget_private.order_fulfillment_requests enable row level security;
revoke all on zooget_private.hub_staff_memberships, zooget_private.order_delivery_challenges,
  zooget_private.order_fulfillment_requests from public, anon, authenticated, service_role;

create function public.customer_orders_v2()
returns table (
  order_id uuid, reservation_id uuid, status text, subtotal_paise bigint, created_at timestamptz, items jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  select o.id, o.reservation_id, o.status, o.subtotal_paise, o.created_at, o.items
  from zooget_private.checkout_orders as o
  join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  where r.user_id = auth.uid()
  order by o.created_at desc, o.id desc
  limit 25;
$$;

create function public.hub_fulfillment_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_roles text[];
  v_picker boolean;
  v_dispatcher boolean;
  v_rider boolean;
  v_riders jsonb := '[]'::jsonb;
  v_orders jsonb;
begin
  select array_agg(m.role order by m.role) into v_roles
  from zooget_private.hub_staff_memberships as m
  where m.hub_slug = p_hub_slug and m.user_id = v_actor_id and m.active;

  if v_roles is null then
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
    'latitude', case when v_dispatcher or (v_rider and o.rider_id = v_actor_id) then r.latitude end,
    'longitude', case when v_dispatcher or (v_rider and o.rider_id = v_actor_id) then r.longitude end,
    'allowed_actions', array_remove(array[
      case when o.status = 'confirmed' and v_picker then 'start_picking' end,
      case when o.status = 'picking' and v_picker then 'pack' end,
      case when o.status = 'packed' and v_dispatcher and jsonb_array_length(v_riders) > 0 then 'assign_rider' end,
      case when o.status = 'packed' and v_dispatcher and assigned.active then 'dispatch' end,
      case when o.status = 'out_for_delivery' and v_rider and o.rider_id = v_actor_id then 'deliver' end
    ], null)
  ) order by o.created_at, o.id), '[]'::jsonb)
  into v_orders
  from zooget_private.checkout_orders as o
  left join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  left join zooget_private.hub_staff_memberships as assigned
    on assigned.hub_slug = o.hub_slug and assigned.user_id = o.rider_id and assigned.role = 'rider'
  where o.hub_slug = p_hub_slug and o.status <> 'delivered'
    and (v_picker or v_dispatcher or (v_rider and o.rider_id = v_actor_id));

  return jsonb_build_object('roles', v_roles, 'riders', v_riders, 'orders', v_orders);
end;
$$;

create function public.advance_order_fulfillment_v1(
  p_order_id uuid, p_action text, p_request_id uuid,
  p_rider_id uuid default null, p_delivery_pin text default null
)
returns table (order_id uuid, status text, updated_at timestamptz, rider_id uuid, error_code text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_order zooget_private.checkout_orders%rowtype;
  v_previous zooget_private.order_fulfillment_requests%rowtype;
  v_challenge zooget_private.order_delivery_challenges%rowtype;
  v_required_role text;
  v_expected_status text;
  v_next_status text;
  v_rider_id uuid;
  v_now timestamptz;
  v_error text;
  v_random_bytes bytea;
  v_random_number integer;
begin
  if v_actor_id is null then
    raise exception 'forbidden';
  end if;
  if p_order_id is null or p_request_id is null then
    raise exception 'invalid_request';
  end if;

  case p_action
    when 'start_picking' then
      v_required_role := 'picker';
      v_expected_status := 'confirmed';
      v_next_status := 'picking';
    when 'pack' then
      v_required_role := 'picker';
      v_expected_status := 'picking';
      v_next_status := 'packed';
    when 'assign_rider' then
      v_required_role := 'dispatcher';
      v_expected_status := 'packed';
      v_next_status := 'packed';
    when 'dispatch' then
      v_required_role := 'dispatcher';
      v_expected_status := 'packed';
      v_next_status := 'out_for_delivery';
    when 'deliver' then
      v_required_role := 'rider';
      v_expected_status := 'out_for_delivery';
      v_next_status := 'delivered';
    else
      raise exception 'invalid_action';
  end case;

  if (p_rider_id is not null and p_action <> 'assign_rider')
    or (p_delivery_pin is not null and p_action <> 'deliver') then
    raise exception 'invalid_request';
  end if;

  select o.* into v_order
  from zooget_private.checkout_orders as o
  join zooget_private.hub_staff_memberships as m on m.hub_slug = o.hub_slug
    and m.user_id = v_actor_id and m.role = v_required_role and m.active
  where o.id = p_order_id and (p_action <> 'deliver' or o.rider_id = v_actor_id)
  for update of o for share of m;

  if not found then
    raise exception 'forbidden';
  end if;

  select f.* into v_previous from zooget_private.order_fulfillment_requests as f
  where f.order_id = p_order_id and f.actor_id = v_actor_id and f.request_id = p_request_id;

  if found then
    if v_previous.action <> p_action or v_previous.requested_rider_id is distinct from p_rider_id then
      raise exception 'request_conflict';
    end if;

    -- Replay even failed PIN attempts. The submitted PIN is never retained in the request log.
    return query select v_previous.order_id, v_previous.result_status, v_previous.result_updated_at,
      v_previous.result_rider_id, v_previous.error_code;
    return;
  end if;

  if v_order.status <> v_expected_status then
    raise exception 'stale_transition';
  end if;

  v_rider_id := case when p_action = 'assign_rider' then p_rider_id else v_order.rider_id end;
  if p_action in ('assign_rider', 'dispatch') then
    perform 1 from zooget_private.hub_staff_memberships as m
    where m.hub_slug = v_order.hub_slug and m.user_id = v_rider_id and m.role = 'rider' and m.active
    for share;

    if not found then
      raise exception 'invalid_rider';
    end if;
  end if;

  v_now := clock_timestamp();
  if p_action = 'dispatch' then
    -- UUID v4 provides random bytes. Rejection sampling keeps all six-digit values equally likely.
    loop
      v_random_bytes := uuid_send(gen_random_uuid());
      v_random_number := get_byte(v_random_bytes, 0) * 65536
        + get_byte(v_random_bytes, 1) * 256 + get_byte(v_random_bytes, 2);
      exit when v_random_number < 16000000;
    end loop;

    insert into zooget_private.order_delivery_challenges (order_id, pin)
    values (p_order_id, lpad((v_random_number % 1000000)::text, 6, '0'));
  elsif p_action = 'deliver' then
    select c.* into v_challenge from zooget_private.order_delivery_challenges as c
    where c.order_id = p_order_id;

    if not found then
      raise exception 'stale_transition';
    end if;

    if v_challenge.window_started_at is null or v_challenge.window_started_at <= v_now - interval '15 minutes' then
      v_challenge.window_started_at := v_now;
      v_challenge.failed_attempts := 0;
    end if;

    if v_challenge.failed_attempts >= 5 then
      v_error := 'pin_locked';
    elsif v_challenge.pin is distinct from p_delivery_pin then
      v_challenge.failed_attempts := v_challenge.failed_attempts + 1;
      update zooget_private.order_delivery_challenges as c
      set failed_attempts = v_challenge.failed_attempts, window_started_at = v_challenge.window_started_at
      where c.order_id = p_order_id;
      v_error := case when v_challenge.failed_attempts >= 5 then 'pin_locked' else 'pin_invalid' end;
    else
      delete from zooget_private.order_delivery_challenges as c where c.order_id = p_order_id;
    end if;
  end if;

  if v_error is null then
    update zooget_private.checkout_orders as o
    set status = v_next_status, rider_id = v_rider_id, fulfillment_updated_at = v_now
    where o.id = p_order_id
    returning * into v_order;
  end if;

  insert into zooget_private.order_fulfillment_requests (
    order_id, actor_id, request_id, action, requested_rider_id, result_status, result_updated_at, result_rider_id, error_code
  ) values (
    p_order_id, v_actor_id, p_request_id, p_action, p_rider_id, v_order.status,
    coalesce(v_order.fulfillment_updated_at, v_order.created_at), v_order.rider_id, v_error
  );

  return query select v_order.id, v_order.status, coalesce(v_order.fulfillment_updated_at, v_order.created_at),
    v_order.rider_id, v_error;
end;
$$;

create function public.get_order_delivery_pin_v1(p_order_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select c.pin
  from zooget_private.order_delivery_challenges as c
  join zooget_private.checkout_orders as o on o.id = c.order_id
  join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  where c.order_id = p_order_id and o.status = 'out_for_delivery' and r.user_id = auth.uid();
$$;

revoke all on function public.hub_fulfillment_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.advance_order_fulfillment_v1(uuid, text, uuid, uuid, text)
  from public, anon, authenticated, service_role;
revoke all on function public.get_order_delivery_pin_v1(uuid) from public, anon, authenticated, service_role;
revoke all on function public.customer_orders_v2() from public, anon, authenticated, service_role;
grant execute on function public.hub_fulfillment_v1(text) to authenticated;
grant execute on function public.advance_order_fulfillment_v1(uuid, text, uuid, uuid, text) to authenticated;
grant execute on function public.get_order_delivery_pin_v1(uuid) to authenticated;
grant execute on function public.customer_orders_v2() to authenticated;
