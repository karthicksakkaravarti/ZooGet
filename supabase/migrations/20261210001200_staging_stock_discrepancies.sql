create table zooget_private.stock_discrepancies (
  case_id uuid primary key default gen_random_uuid(),
  order_id uuid not null references zooget_private.checkout_orders (id),
  product_id uuid not null,
  name_en text not null,
  name_ta text not null,
  missing_units integer not null check (missing_units > 0),
  reported_by uuid not null,
  request_id uuid not null,
  reported_at timestamptz not null default clock_timestamp(),
  resolved_at timestamptz,
  resolved_by uuid,
  stock_before_units integer,
  stock_after_units integer,
  unique (order_id, product_id),
  unique (order_id, reported_by, request_id),
  check (
    (resolved_at is null and resolved_by is null and stock_before_units is null and stock_after_units is null)
    or (resolved_at is not null and resolved_by is not null
      and stock_before_units is not null and stock_after_units is not null
      and stock_after_units >= 0 and stock_before_units - stock_after_units = missing_units)
  )
);

create index stock_discrepancies_open_order_idx
  on zooget_private.stock_discrepancies (order_id) where resolved_at is null;

alter table zooget_private.stock_discrepancies enable row level security;
revoke all on zooget_private.stock_discrepancies from public, anon, authenticated, service_role;

create view zooget_private.stock_discrepancy_summary as
  select d.case_id, d.order_id, d.product_id, d.name_en, d.name_ta, d.missing_units,
    case when d.resolved_at is null then 'open' else 'resolved' end as status,
    d.reported_at, d.resolved_at, d.stock_before_units, d.stock_after_units
  from zooget_private.stock_discrepancies as d;

revoke all on zooget_private.stock_discrepancy_summary from public, anon, authenticated, service_role;

create function zooget_private.block_fulfillment_during_stock_review()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from zooget_private.stock_discrepancies d where d.order_id = old.id and d.resolved_at is null) then
    raise exception 'stock_discrepancy_open';
  end if;
  return new;
end;
$$;

create trigger block_fulfillment_during_stock_review before update of status on zooget_private.checkout_orders
  for each row when (old.status is distinct from new.status)
  execute function zooget_private.block_fulfillment_during_stock_review();

revoke all on function zooget_private.block_fulfillment_during_stock_review() from public, anon, authenticated, service_role;

create function public.hub_stock_discrepancies_v1(p_hub_slug text)
returns table (case_id uuid, order_id uuid, product_id uuid, name_en text, name_ta text, missing_units integer,
  status text, reported_at timestamptz, resolved_at timestamptz, stock_before_units integer, stock_after_units integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_admin boolean := public.admin_hub_access_v1(p_hub_slug);
  v_actor_id uuid := auth.uid();
begin
  if p_hub_slug is distinct from 'ramanathapuram-city-center' or
    (not v_admin and not exists (
      select 1 from zooget_private.hub_staff_memberships m
      where m.hub_slug = p_hub_slug and m.user_id = v_actor_id and m.role = 'picker' and m.active
    )) then
    raise exception 'forbidden';
  end if;

  return query
    select s.case_id, s.order_id, s.product_id, s.name_en, s.name_ta, s.missing_units,
      s.status, s.reported_at, s.resolved_at, s.stock_before_units, s.stock_after_units
    from zooget_private.stock_discrepancy_summary s
    join zooget_private.checkout_orders o on o.id = s.order_id
    where o.hub_slug = p_hub_slug and (v_admin or o.status = 'picking')
    order by s.resolved_at is not null, s.reported_at desc, s.case_id desc
    limit 50;
end;
$$;

create function public.report_stock_discrepancy_v1(
  p_order_id uuid, p_product_id uuid, p_missing_units integer, p_request_id uuid
)
returns table (case_id uuid, order_id uuid, product_id uuid, name_en text, name_ta text, missing_units integer,
  status text, reported_at timestamptz, resolved_at timestamptz, stock_before_units integer, stock_after_units integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_order zooget_private.checkout_orders%rowtype;
  v_case zooget_private.stock_discrepancies%rowtype;
  v_item record;
begin
  if v_actor_id is null then
    raise exception 'forbidden';
  end if;
  if p_order_id is null or p_product_id is null or p_request_id is null or
    (p_missing_units > 0) is not true then
    raise exception 'invalid_request';
  end if;

  select o.* into v_order
  from zooget_private.checkout_orders o
  join zooget_private.hub_staff_memberships m on m.hub_slug = o.hub_slug
    and m.user_id = v_actor_id and m.role = 'picker' and m.active
  where o.id = p_order_id and o.hub_slug = 'ramanathapuram-city-center'
  for update of o for share of m;

  if not found or not exists (
    select 1 from zooget_private.staging_order_cancel_method(v_order.reservation_id, v_order.subtotal_paise)
  ) then
    raise exception 'forbidden';
  end if;

  select d.* into v_case from zooget_private.stock_discrepancies d
  where d.order_id = p_order_id and d.reported_by = v_actor_id and d.request_id = p_request_id;
  if found then
    if v_case.product_id <> p_product_id or v_case.missing_units <> p_missing_units then
      raise exception 'request_conflict';
    end if;
  else
    if v_order.status <> 'picking' then
      raise exception 'stale_transition';
    end if;
    select i.name_en, i.name_ta, i.quantity into v_item
    from jsonb_to_recordset(v_order.items) as i(product_id uuid, name_en text, name_ta text, quantity integer)
    where i.product_id = p_product_id;
    if not found or p_missing_units > v_item.quantity then
      raise exception 'invalid_request';
    end if;
    if exists (select 1 from zooget_private.stock_discrepancies d where d.order_id = p_order_id and d.product_id = p_product_id) then
      raise exception 'discrepancy_already_reported';
    end if;

    insert into zooget_private.stock_discrepancies
      (order_id, product_id, name_en, name_ta, missing_units, reported_by, request_id)
    values (p_order_id, p_product_id, v_item.name_en, v_item.name_ta, p_missing_units, v_actor_id, p_request_id)
    returning * into v_case;

    -- Version the locked order so a concurrently held snapshot cannot advance past the hold.
    update zooget_private.checkout_orders o
    set fulfillment_updated_at = v_case.reported_at
    where o.id = p_order_id;
  end if;

  return query select s.* from zooget_private.stock_discrepancy_summary s where s.case_id = v_case.case_id;
end;
$$;

create function public.resolve_stock_discrepancy_v1(p_case_id uuid)
returns table (case_id uuid, order_id uuid, product_id uuid, name_en text, name_ta text, missing_units integer,
  status text, reported_at timestamptz, resolved_at timestamptz, stock_before_units integer, stock_after_units integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub_slug constant text := 'ramanathapuram-city-center';
  v_order zooget_private.checkout_orders%rowtype;
  v_case zooget_private.stock_discrepancies%rowtype;
  v_before integer;
  v_after integer;
  v_now timestamptz;
begin
  perform zooget_private.lock_admin_membership(v_hub_slug);
  if p_case_id is null then
    raise exception 'invalid_request';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Stock reconciliation requires READ COMMITTED isolation';
  end if;

  select o.* into v_order from zooget_private.checkout_orders o
  join zooget_private.stock_discrepancies d on d.order_id = o.id
  where d.case_id = p_case_id and o.hub_slug = v_hub_slug
  for update of o;
  if not found then
    raise exception 'forbidden';
  end if;

  select d.* into strict v_case from zooget_private.stock_discrepancies d where d.case_id = p_case_id;
  if v_case.resolved_at is null then
    if v_order.status <> 'picking' then
      raise exception 'stale_transition';
    end if;

    select c.available_units into v_before
    from zooget_private.hub_catalog c
    where c.hub_slug = v_hub_slug and c.product_id = v_case.product_id
    for update;
    v_now := clock_timestamp();
    if not found or v_before - zooget_private.reserved_units(v_hub_slug, v_case.product_id, v_now) < v_case.missing_units then
      raise exception 'insufficient_stock';
    end if;

    update zooget_private.hub_catalog c
    set available_units = c.available_units - v_case.missing_units
    where c.hub_slug = v_hub_slug and c.product_id = v_case.product_id
    returning c.available_units into v_after;

    update zooget_private.stock_discrepancies d
    set resolved_at = v_now, resolved_by = auth.uid(), stock_before_units = v_before, stock_after_units = v_after
    where d.case_id = p_case_id;

    update zooget_private.checkout_orders o
    set fulfillment_updated_at = v_now
    where o.id = v_order.id;
  end if;
  return query select s.* from zooget_private.stock_discrepancy_summary s where s.case_id = p_case_id;
end;
$$;

revoke all on function public.hub_stock_discrepancies_v1(text),
  public.report_stock_discrepancy_v1(uuid, uuid, integer, uuid), public.resolve_stock_discrepancy_v1(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.hub_stock_discrepancies_v1(text),
  public.report_stock_discrepancy_v1(uuid, uuid, integer, uuid), public.resolve_stock_discrepancy_v1(uuid)
  to authenticated;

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
    'stock_discrepancy', stock.is_held,
    'can_report_stock_discrepancy', v_picker and o.status = 'picking'
      and o.hub_slug = 'ramanathapuram-city-center'
      and exists (select 1 from zooget_private.staging_order_cancel_method(o.reservation_id, o.subtotal_paise)),
    'allowed_actions', array_remove(array[
      case when o.status = 'confirmed' and v_picker then 'start_picking' end,
      case when o.status = 'picking' and v_picker and not stock.is_held then 'pack' end,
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
  cross join lateral (
    select exists(
      select 1 from zooget_private.stock_discrepancies d where d.order_id = o.id and d.resolved_at is null
    ) as is_held
  ) stock
  where o.hub_slug = p_hub_slug and o.status not in ('delivered', 'cancelled')
    and (v_picker or v_dispatcher or (v_rider and o.rider_id = v_actor_id));

  return jsonb_build_object('roles', v_roles, 'riders', v_riders, 'orders', v_orders);
end;
$$;
