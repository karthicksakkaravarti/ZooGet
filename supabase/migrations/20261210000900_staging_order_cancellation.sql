alter table zooget_private.checkout_orders
  drop constraint checkout_order_fulfillment_status,
  add constraint checkout_order_fulfillment_status check (
    status in ('confirmed', 'picking', 'packed', 'out_for_delivery', 'delivered', 'cancelled')
  );

create table zooget_private.checkout_order_cancellations (
  order_id uuid primary key references zooget_private.checkout_orders (id),
  cancelled_at timestamptz not null,
  refund_status text not null check (refund_status in ('not_required', 'pending', 'processed', 'failed')),
  refund_amount_paise bigint not null,
  provider_payment_id text unique references zooget_private.checkout_captures (provider_payment_id),
  provider_refund_id text unique check (provider_refund_id ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  refund_receipt text unique,
  check (
    (refund_status = 'not_required' and refund_amount_paise = 0
      and provider_payment_id is null and provider_refund_id is null and refund_receipt is null)
    or
    (refund_status <> 'not_required' and refund_amount_paise >= 100
      and provider_payment_id is not null and refund_receipt is not null
      and (refund_status = 'pending' or provider_refund_id is not null))
  )
);

alter table zooget_private.checkout_order_cancellations enable row level security;
revoke all on zooget_private.checkout_order_cancellations from public, anon, authenticated, service_role;

create function zooget_private.staging_order_cancel_method(p_reservation_id uuid, p_total_paise bigint)
returns table (is_simulated boolean, provider_payment_id text, refund_amount_paise bigint)
language sql
stable
set search_path = ''
as $$
  select not p.razorpay_test,
    case when p.razorpay_test then c.provider_payment_id end,
    case when p.razorpay_test then c.amount_paise else 0 end
  from zooget_private.checkout_payments as p
  join zooget_private.checkout_captures as c on c.reservation_id = p.reservation_id
  where p.reservation_id = p_reservation_id and c.disposition = 'confirmed'
    and p.amount_paise = p_total_paise and c.amount_paise = p_total_paise and p.currency = c.currency
    and (
      (p.razorpay_test and p.provider_order_id ~ '^order_[A-Za-z0-9]{1,64}$'
        and c.provider_payment_id ~ '^pay_[A-Za-z0-9]{1,64}$')
      or
      (not p.razorpay_test and p.provider_order_id = 'sandbox_order_' || replace(p.reservation_id::text, '-', '')
        and c.provider_payment_id = 'sandbox_payment_' || replace(p.reservation_id::text, '-', ''))
    );
$$;

revoke all on function zooget_private.staging_order_cancel_method(uuid, bigint)
  from public, anon, authenticated, service_role;

create function public.staging_order_cancellation_v1(p_user_id uuid, p_order_id uuid, p_cancel boolean)
returns table (
  order_id uuid, refund_status text, refund_amount_paise bigint, provider_payment_id text,
  provider_refund_id text, refund_receipt text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order zooget_private.checkout_orders%rowtype;
  v_cancel zooget_private.checkout_order_cancellations%rowtype;
  v_payment record;
  v_locked_count integer;
  v_now timestamptz;
begin
  if p_user_id is null or p_order_id is null or p_cancel is null then
    raise exception 'invalid_request';
  end if;

  -- Picking takes the same order row lock. Only the first transition can win.
  select o.* into v_order
  from zooget_private.checkout_orders as o
  join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  where o.id = p_order_id and r.user_id = p_user_id and o.hub_slug = 'ramanathapuram-city-center'
  for update of o;
  if not found then
    return;
  end if;

  select c.* into v_cancel
  from zooget_private.checkout_order_cancellations as c
  where c.order_id = p_order_id;

  if not found then
    if not p_cancel then
      raise exception 'not_cancelled';
    end if;
    -- Revocation prevents new cancellations while preserving recovery for an existing refund.
    perform 1 from zooget_private.staging_checkout_testers as t where t.user_id = p_user_id for share;
    if not found then
      raise exception 'forbidden';
    end if;
    if v_order.status <> 'confirmed' then
      raise exception 'not_cancellable';
    end if;
    select m.* into v_payment
    from zooget_private.staging_order_cancel_method(v_order.reservation_id, v_order.subtotal_paise) as m;
    if not found then
      raise exception 'not_cancellable';
    end if;

    perform c.product_id
    from zooget_private.checkout_reservation_items as i
    join zooget_private.hub_catalog as c on c.hub_slug = v_order.hub_slug and c.product_id = i.product_id
    where i.reservation_id = v_order.reservation_id
    order by c.product_id
    for update of c;
    get diagnostics v_locked_count = row_count;
    if v_locked_count = 0 or v_locked_count <> jsonb_array_length(v_order.items) then
      raise exception 'stock_unavailable';
    end if;

    update zooget_private.hub_catalog as c
    set available_units = c.available_units + i.quantity
    from zooget_private.checkout_reservation_items as i
    where i.reservation_id = v_order.reservation_id and c.hub_slug = v_order.hub_slug and c.product_id = i.product_id;

    v_now := clock_timestamp();
    insert into zooget_private.checkout_order_cancellations (
      order_id, cancelled_at, refund_status, refund_amount_paise, provider_payment_id, refund_receipt
    ) values (
      p_order_id, v_now, case when v_payment.is_simulated then 'not_required' else 'pending' end,
      v_payment.refund_amount_paise, v_payment.provider_payment_id,
      case when not v_payment.is_simulated then 'ZG-C-' || replace(p_order_id::text, '-', '') end
    )
    returning * into v_cancel;

    update zooget_private.checkout_orders as o
    set status = 'cancelled', fulfillment_updated_at = v_now
    where o.id = p_order_id;
  end if;

  return query select v_cancel.order_id, v_cancel.refund_status, v_cancel.refund_amount_paise,
    v_cancel.provider_payment_id, v_cancel.provider_refund_id, v_cancel.refund_receipt;
end;
$$;

create function public.record_staging_order_refund_v1(
  p_order_id uuid, p_provider_payment_id text, p_provider_refund_id text,
  p_refund_amount_paise bigint, p_refund_status text
)
returns table (
  order_id uuid, refund_status text, refund_amount_paise bigint, provider_payment_id text,
  provider_refund_id text, refund_receipt text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cancel zooget_private.checkout_order_cancellations%rowtype;
begin
  if (p_refund_status in ('pending', 'processed', 'failed')) is not true
    or (p_provider_refund_id ~ '^rfnd_[A-Za-z0-9]{1,64}$') is not true
    or (p_provider_payment_id ~ '^pay_[A-Za-z0-9]{1,64}$') is not true then
    raise exception 'refund_mismatch';
  end if;

  select c.* into v_cancel from zooget_private.checkout_order_cancellations as c
  where c.order_id = p_order_id for update;
  if not found or v_cancel.refund_status = 'not_required'
    or v_cancel.provider_payment_id is distinct from p_provider_payment_id
    or v_cancel.refund_amount_paise is distinct from p_refund_amount_paise
    or (v_cancel.provider_refund_id is not null and v_cancel.provider_refund_id <> p_provider_refund_id) then
    raise exception 'refund_mismatch';
  end if;

  if v_cancel.refund_status = 'pending' then
    update zooget_private.checkout_order_cancellations as c
    set refund_status = p_refund_status, provider_refund_id = p_provider_refund_id
    where c.order_id = p_order_id
    returning c.* into v_cancel;
  end if;

  return query select v_cancel.order_id, v_cancel.refund_status, v_cancel.refund_amount_paise,
    v_cancel.provider_payment_id, v_cancel.provider_refund_id, v_cancel.refund_receipt;
end;
$$;

-- Legacy readers cannot decode the cancelled status.
create or replace function public.customer_orders_v1()
returns table (
  order_id uuid, reservation_id uuid, status text, subtotal_paise bigint, created_at timestamptz, items jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  select o.id, o.reservation_id, 'confirmed'::text, o.subtotal_paise, o.created_at, o.items
  from zooget_private.checkout_orders as o
  join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  where r.user_id = auth.uid() and o.status <> 'cancelled'
  order by o.created_at desc, o.id desc
  limit 25;
$$;

create or replace function public.customer_orders_v2()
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
  where r.user_id = auth.uid() and o.status <> 'cancelled'
  order by o.created_at desc, o.id desc
  limit 25;
$$;

create function public.customer_orders_v4()
returns table (
  order_id uuid, reservation_id uuid, status text, subtotal_paise bigint, created_at timestamptz, items jsonb,
  delivery_address jsonb, can_cancel boolean, refund_status text, refund_amount_paise bigint
)
language sql
stable
security definer
set search_path = ''
as $$
  select o.id, o.reservation_id, o.status, o.subtotal_paise, o.created_at, o.items,
    case when a.reservation_id is not null then jsonb_build_object('address_line', a.address_line, 'landmark', a.landmark) end,
    o.hub_slug = 'ramanathapuram-city-center' and o.status = 'confirmed' and t.user_id is not null
      and exists (select 1 from zooget_private.staging_order_cancel_method(o.reservation_id, o.subtotal_paise)),
    c.refund_status, c.refund_amount_paise
  from zooget_private.checkout_orders as o
  join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  left join zooget_private.checkout_delivery_addresses as a on a.reservation_id = o.reservation_id
  left join zooget_private.checkout_order_cancellations as c on c.order_id = o.id
  left join zooget_private.staging_checkout_testers as t on t.user_id = r.user_id
  where r.user_id = auth.uid()
  order by o.created_at desc, o.id desc
  limit 25;
$$;

create function public.hub_cancellation_refunds_v1(p_hub_slug text)
returns table (order_id uuid, cancelled_at timestamptz, refund_status text, refund_amount_paise bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.admin_hub_access_v1(p_hub_slug) then
    raise exception 'forbidden';
  end if;

  return query
  select c.order_id, c.cancelled_at, c.refund_status, c.refund_amount_paise
  from zooget_private.checkout_order_cancellations as c
  join zooget_private.checkout_orders as o on o.id = c.order_id
  where o.hub_slug = p_hub_slug
  order by c.cancelled_at desc, c.order_id desc
  limit 25;
end;
$$;

revoke all on function public.staging_order_cancellation_v1(uuid, uuid, boolean),
  public.record_staging_order_refund_v1(uuid, text, text, bigint, text),
  public.customer_orders_v4(), public.hub_cancellation_refunds_v1(text)
  from public, anon, authenticated, service_role;
grant execute on function public.staging_order_cancellation_v1(uuid, uuid, boolean),
  public.record_staging_order_refund_v1(uuid, text, text, bigint, text) to service_role;
grant execute on function public.customer_orders_v4(), public.hub_cancellation_refunds_v1(text) to authenticated;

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
  where o.hub_slug = p_hub_slug and o.status not in ('delivered', 'cancelled')
    and (v_picker or v_dispatcher or (v_rider and o.rider_id = v_actor_id));

  return jsonb_build_object('roles', v_roles, 'riders', v_riders, 'orders', v_orders);
end;
$$;
