create table zooget_private.checkout_delivery_addresses (
  reservation_id uuid primary key references zooget_private.checkout_reservations (id) on delete cascade,
  address_line text not null check (char_length(address_line) between 1 and 160),
  landmark text not null check (char_length(landmark) between 1 and 120)
);

alter table zooget_private.checkout_delivery_addresses enable row level security;
revoke all on zooget_private.checkout_delivery_addresses from public, anon, authenticated, service_role;

create function public.reserve_checkout_v2(
  p_latitude double precision,
  p_longitude double precision,
  p_items jsonb,
  p_request_id uuid,
  p_address_line text,
  p_landmark text
)
returns table (
  reservation_id uuid, expires_at timestamptz, subtotal_paise bigint, items jsonb, delivery_address jsonb
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_trim_spaces constant text := U&' \00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\202F\205F\3000';
  v_address_line text := btrim(p_address_line, v_trim_spaces);
  v_landmark text := btrim(p_landmark, v_trim_spaces);
  v_existing_id uuid;
  v_reservation record;
begin
  if v_user_id is null then
    raise insufficient_privilege using message = 'Authentication required';
  end if;

  if (char_length(v_address_line) between 1 and 160 and char_length(v_landmark) between 1 and 120) is not true
    or p_address_line ~ U&'[\0001-\001F\007F-\009F\2028\2029]'
    or p_landmark ~ U&'[\0001-\001F\007F-\009F\2028\2029]' then
    raise exception 'invalid_delivery_address';
  end if;

  -- Use the same lock as v1 so checking for a prior request and storing a new snapshot is atomic.
  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 912610));

  select r.id into v_existing_id
  from zooget_private.checkout_reservations as r
  where r.user_id = v_user_id and r.request_id = p_request_id;

  if v_existing_id is not null and not exists (
    select 1 from zooget_private.checkout_delivery_addresses as a
    where a.reservation_id = v_existing_id
      and a.address_line = v_address_line and a.landmark = v_landmark
  ) then
    raise exception 'request_conflict';
  end if;

  select r.* into strict v_reservation
  from public.reserve_checkout_v1(p_latitude, p_longitude, p_items, p_request_id) as r;

  if v_existing_id is null then
    insert into zooget_private.checkout_delivery_addresses (reservation_id, address_line, landmark)
    values (v_reservation.reservation_id, v_address_line, v_landmark);
  end if;

  return query select v_reservation.reservation_id, v_reservation.expires_at,
    v_reservation.subtotal_paise, v_reservation.items,
    jsonb_build_object('address_line', v_address_line, 'landmark', v_landmark);
end;
$$;

create function public.customer_orders_v3()
returns table (
  order_id uuid, reservation_id uuid, status text, subtotal_paise bigint, created_at timestamptz, items jsonb,
  delivery_address jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  select o.order_id, o.reservation_id, o.status, o.subtotal_paise, o.created_at, o.items,
    case when a.reservation_id is not null then jsonb_build_object('address_line', a.address_line, 'landmark', a.landmark) end
  from public.customer_orders_v2() as o
  left join zooget_private.checkout_delivery_addresses as a on a.reservation_id = o.reservation_id
  order by o.created_at desc, o.order_id desc;
$$;

revoke all on function public.reserve_checkout_v2(double precision, double precision, jsonb, uuid, text, text)
  from public, anon, authenticated, service_role;
revoke all on function public.customer_orders_v3() from public, anon, authenticated, service_role;
grant execute on function public.reserve_checkout_v2(double precision, double precision, jsonb, uuid, text, text)
  to authenticated;
grant execute on function public.customer_orders_v3() to authenticated;

create or replace function public.hub_fulfillment_v1(p_hub_slug text)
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
  where m.hub_slug = p_hub_slug and m.user_id = v_actor_id and m.active
    and m.role in ('picker', 'dispatcher', 'rider');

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
    'rider_name', case when v_dispatcher or (v_rider and o.rider_id = v_actor_id) then assigned.display_name end,
    'is_test_order', p.razorpay_test or coalesce(p.provider_order_id =
      'sandbox_order_' || replace(o.reservation_id::text, '-', ''), false),
    'latitude', case when v_dispatcher or (v_rider and o.rider_id = v_actor_id) then r.latitude end,
    'longitude', case when v_dispatcher or (v_rider and o.rider_id = v_actor_id) then r.longitude end,
    'delivery_address', case when a.reservation_id is not null
      and (v_dispatcher or (v_rider and o.rider_id = v_actor_id and assigned.active))
      then jsonb_build_object('address_line', a.address_line, 'landmark', a.landmark) end,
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
  join zooget_private.checkout_payments as p on p.reservation_id = o.reservation_id
  left join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  left join zooget_private.checkout_delivery_addresses as a on a.reservation_id = o.reservation_id
  left join zooget_private.hub_staff_memberships as assigned
    on assigned.hub_slug = o.hub_slug and assigned.user_id = o.rider_id and assigned.role = 'rider'
  where o.hub_slug = p_hub_slug and o.status <> 'delivered'
    and (v_picker or v_dispatcher or (v_rider and o.rider_id = v_actor_id));

  return jsonb_build_object('roles', v_roles, 'riders', v_riders, 'orders', v_orders);
end;
$$;
