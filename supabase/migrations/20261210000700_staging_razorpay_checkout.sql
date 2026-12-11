alter table zooget_private.checkout_payments
  add column razorpay_test boolean not null default false;

create function public.staging_razorpay_checkout_attempt_v1(
  p_user_id uuid, p_reservation_id uuid, p_prepare boolean
)
returns table (
  reservation_id uuid, receipt text, amount_paise bigint, provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub_slug constant text := 'ramanathapuram-city-center';
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_razorpay_test boolean;
begin
  perform 1 from zooget_private.staging_checkout_testers as t
  where t.user_id = p_user_id
  for share;
  if not found then
    raise exception 'forbidden';
  end if;
  if p_prepare is null then
    raise exception 'invalid_request';
  end if;

  -- Serialize gateway preparation with simulated checkout, release, and capture.
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));

  select r.* into v_reservation
  from zooget_private.checkout_reservations as r
  where r.id = p_reservation_id and r.user_id = p_user_id and r.hub_slug = v_hub_slug
  for update;
  if not found then
    return;
  end if;

  select p.razorpay_test into v_razorpay_test
  from zooget_private.checkout_payments as p
  where p.reservation_id = p_reservation_id;
  if not p_prepare then
    return query select * from zooget_private.checkout_payment_result(p_reservation_id) where v_razorpay_test;
    return;
  end if;
  if v_razorpay_test is false then
    raise exception 'payment_conflict';
  end if;
  if v_razorpay_test and exists (
    select 1 from zooget_private.checkout_payment_result(p_reservation_id) as p where p.status <> 'pending'
  ) then
    -- Retry a settled attempt even if ordering has since closed.
    return query select * from zooget_private.checkout_payment_result(p_reservation_id);
    return;
  end if;

  if v_reservation.released_at is not null or v_reservation.expires_at <= clock_timestamp() then
    raise exception 'reservation_expired';
  end if;
  perform 1 from zooget_private.hubs as h
  where h.slug = v_hub_slug and h.enabled and h.checkout_enabled
  for share;
  if not found then
    raise exception 'checkout_closed';
  end if;
  perform 1 from zooget_private.service_zones as z
  where z.hub_slug = v_hub_slug and z.enabled
    and extensions.st_covers(z.area, extensions.st_setsrid(
      extensions.st_makepoint(v_reservation.longitude, v_reservation.latitude), 4326
    ))
  order by z.id
  limit 1
  for share;
  if not found then
    raise exception 'outside_zone';
  end if;

  perform * from public.prepare_checkout_payment_v1(p_user_id, p_reservation_id);
  if v_razorpay_test is null then
    update zooget_private.checkout_payments as p set razorpay_test = true where p.reservation_id = p_reservation_id;
  end if;
  return query select * from zooget_private.checkout_payment_result(p_reservation_id);
end;
$$;

create function public.record_staging_razorpay_capture_v1(
  p_provider_order_id text, p_provider_payment_id text, p_amount_paise bigint, p_currency text
)
returns table (
  reservation_id uuid, receipt text, amount_paise bigint, provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Captures already made by Razorpay still need reconciliation after tester access is revoked.
  perform 1 from zooget_private.checkout_payments as p
  where p.provider_order_id = p_provider_order_id and p.razorpay_test;
  if not found then
    return;
  end if;
  return query select * from public.record_checkout_capture_v1(
    p_provider_order_id, p_provider_payment_id, p_amount_paise, p_currency
  );
end;
$$;

revoke all on function public.staging_razorpay_checkout_attempt_v1(uuid, uuid, boolean),
  public.record_staging_razorpay_capture_v1(text, text, bigint, text) from public, anon, authenticated, service_role;
grant execute on function public.staging_razorpay_checkout_attempt_v1(uuid, uuid, boolean),
  public.record_staging_razorpay_capture_v1(text, text, bigint, text) to service_role;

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
  left join zooget_private.hub_staff_memberships as assigned
    on assigned.hub_slug = o.hub_slug and assigned.user_id = o.rider_id and assigned.role = 'rider'
  where o.hub_slug = p_hub_slug and o.status <> 'delivered'
    and (v_picker or v_dispatcher or (v_rider and o.rider_id = v_actor_id));

  return jsonb_build_object('roles', v_roles, 'riders', v_riders, 'orders', v_orders);
end;
$$;
