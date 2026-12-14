-- A paid line can need another replacement after the previous case resolved.
alter table zooget_private.stock_discrepancies
  drop constraint stock_discrepancies_order_id_product_id_key;

create unique index stock_discrepancies_one_open_per_line_idx
  on zooget_private.stock_discrepancies (order_id, product_id) where resolved_at is null;

-- Staff can continue fulfilling verified paid orders after admission pauses.
create function zooget_private.pilot_fulfillment_order_is_eligible(p_order_id uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from zooget_private.pilot_receipt_orders o
    join zooget_private.checkout_reservations r
      on r.id = o.reservation_id and r.hub_slug = o.hub_slug and r.items = o.items
    where o.order_id = p_order_id
  );
$$;

create function zooget_private.hub_stock_discrepancies(p_hub_slug text, p_pilot boolean)
returns setof zooget_private.stock_discrepancy_summary
language plpgsql
stable
set search_path = ''
as $$
declare
  v_admin boolean := public.admin_hub_access_v1(p_hub_slug);
  v_actor_id uuid := auth.uid();
begin
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'fulfillment_disabled';
  end if;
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
      and (not p_pilot or zooget_private.pilot_fulfillment_order_is_eligible(o.id))
    order by s.resolved_at is not null, s.reported_at desc, s.case_id desc
    limit 50;
end;
$$;

create function zooget_private.report_stock_discrepancy(
  p_order_id uuid, p_product_id uuid, p_missing_units integer, p_request_id uuid, p_pilot boolean
)
returns setof zooget_private.stock_discrepancy_summary
language plpgsql
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_order zooget_private.checkout_orders%rowtype;
  v_case zooget_private.stock_discrepancies%rowtype;
  v_item record;
begin
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'fulfillment_disabled';
  end if;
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

  if not found or not (case when p_pilot then zooget_private.pilot_fulfillment_order_is_eligible(v_order.id)
    else exists (select 1 from zooget_private.staging_order_cancel_method(v_order.reservation_id, v_order.subtotal_paise))
  end) then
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
    if exists (
      select 1 from zooget_private.stock_discrepancies d
      where d.order_id = p_order_id and d.product_id = p_product_id and (not p_pilot or d.resolved_at is null)
    ) then
      raise exception 'discrepancy_already_reported';
    end if;

    if p_pilot then
      -- Match fulfillment's order-to-catalog lock order and serialize with quarantine.
      perform 1 from zooget_private.order_inventory_lots t
      join zooget_private.hub_catalog c on c.product_id = t.product_id and c.hub_slug = v_order.hub_slug
      where t.order_id = p_order_id order by c.product_id for share of c;
      if exists (
        select 1 from zooget_private.order_inventory_lots t
        join zooget_private.product_recalls r using (lot_id) where t.order_id = p_order_id
      ) then
        raise exception 'product_recall_hold';
      end if;

      -- Reported units invalidate any earlier physical check for this line.
      update zooget_private.order_inventory_lots t set picked_at = null, picked_by = null
      where t.order_id = p_order_id and t.product_id = p_product_id and t.picked_at is not null;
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

create function zooget_private.resolve_stock_discrepancy(p_case_id uuid, p_pilot boolean)
returns setof zooget_private.stock_discrepancy_summary
language plpgsql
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
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'fulfillment_disabled';
  end if;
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
  if not found or (p_pilot and not zooget_private.pilot_fulfillment_order_is_eligible(v_order.id)) then
    raise exception 'forbidden';
  end if;

  select d.* into strict v_case from zooget_private.stock_discrepancies d where d.case_id = p_case_id;
  if v_case.resolved_at is null then
    if v_order.status <> 'picking' then
      raise exception 'stale_transition';
    end if;

    if p_pilot then
      -- Lock all ordered catalog rows in the canonical SKU order to check a
      -- whole-order recall hold without racing another SKU in the same order.
      perform 1 from jsonb_to_recordset(v_order.items) i(product_id uuid)
      join zooget_private.hub_catalog c on c.hub_slug = v_hub_slug and c.product_id = i.product_id
      order by c.product_id for update of c;
      if not exists (
        select 1 from zooget_private.hub_catalog c join zooget_private.products p on p.id = c.product_id
        where c.hub_slug = v_hub_slug and c.product_id = v_case.product_id and c.enabled and p.enabled
      ) or exists (
        select 1 from zooget_private.order_inventory_lots t
        join zooget_private.product_recalls r using (lot_id) where t.order_id = v_order.id
      ) or (
        exists (select 1 from zooget_private.inventory_lots l
          where l.hub_slug = v_hub_slug and l.product_id = v_case.product_id)
        and not exists (
          select 1 from zooget_private.order_inventory_lots t
          join zooget_private.inventory_lots l using (lot_id, product_id)
          join jsonb_to_recordset(v_order.items) i(product_id uuid, quantity integer)
            on i.product_id = t.product_id and i.quantity = t.quantity
          where t.order_id = v_order.id and t.product_id = v_case.product_id
            and l.hub_slug = v_hub_slug and l.retired_at is null
        )
      ) then
        raise exception 'insufficient_stock';
      end if;
    end if;

    select c.available_units into v_before
    from zooget_private.hub_catalog c
    where c.hub_slug = v_hub_slug and c.product_id = v_case.product_id
    for update;
    v_now := clock_timestamp();
    if not found or v_before - zooget_private.reserved_units(v_hub_slug, v_case.product_id, v_now) < v_case.missing_units
      or exists (
        select 1 from zooget_private.inventory_lots l join zooget_private.product_recalls r using (lot_id)
        where l.hub_slug = v_hub_slug and l.product_id = v_case.product_id
      ) then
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

create or replace function public.hub_stock_discrepancies_v1(p_hub_slug text)
returns table (case_id uuid, order_id uuid, product_id uuid, name_en text, name_ta text, missing_units integer,
  status text, reported_at timestamptz, resolved_at timestamptz, stock_before_units integer, stock_after_units integer)
language sql
stable
security definer
set search_path = ''
as $$
  select * from zooget_private.hub_stock_discrepancies(p_hub_slug, false);
$$;

create function public.hub_pilot_stock_discrepancies_v1(p_hub_slug text)
returns setof zooget_private.stock_discrepancy_summary
language sql
stable
security definer
set search_path = ''
as $$
  select * from zooget_private.hub_stock_discrepancies(p_hub_slug, true);
$$;

create or replace function public.report_stock_discrepancy_v1(
  p_order_id uuid, p_product_id uuid, p_missing_units integer, p_request_id uuid
)
returns table (case_id uuid, order_id uuid, product_id uuid, name_en text, name_ta text, missing_units integer,
  status text, reported_at timestamptz, resolved_at timestamptz, stock_before_units integer, stock_after_units integer)
language sql
security definer
set search_path = ''
as $$
  select * from zooget_private.report_stock_discrepancy(p_order_id, p_product_id, p_missing_units, p_request_id, false);
$$;

create function public.report_pilot_stock_discrepancy_v1(
  p_order_id uuid, p_product_id uuid, p_missing_units integer, p_request_id uuid
)
returns setof zooget_private.stock_discrepancy_summary
language sql
security definer
set search_path = ''
as $$
  select * from zooget_private.report_stock_discrepancy(p_order_id, p_product_id, p_missing_units, p_request_id, true);
$$;

create or replace function public.resolve_stock_discrepancy_v1(p_case_id uuid)
returns table (case_id uuid, order_id uuid, product_id uuid, name_en text, name_ta text, missing_units integer,
  status text, reported_at timestamptz, resolved_at timestamptz, stock_before_units integer, stock_after_units integer)
language sql
security definer
set search_path = ''
as $$
  select * from zooget_private.resolve_stock_discrepancy(p_case_id, false);
$$;

create function public.resolve_pilot_stock_discrepancy_v1(p_case_id uuid)
returns setof zooget_private.stock_discrepancy_summary
language sql
security definer
set search_path = ''
as $$
  select * from zooget_private.resolve_stock_discrepancy(p_case_id, true);
$$;

-- Reuse the ordinary role projection. Only append paid-order flags after
-- filtering to confirmed quote and capture evidence on the original order.
create function public.hub_pilot_fulfillment_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue jsonb;
  v_orders jsonb;
begin
  if not zooget_private.production_pilot_is_designated() then
    raise exception 'fulfillment_disabled';
  end if;
  if p_hub_slug is distinct from 'ramanathapuram-city-center' then
    raise exception 'forbidden';
  end if;

  v_queue := public.hub_fulfillment_v1(p_hub_slug);
  select coalesce(jsonb_agg(o.row_data || jsonb_build_object(
    'is_paid_pilot_order', true,
    'can_report_stock_discrepancy', (v_queue->'roles' ? 'picker')
      and o.row_data->>'status' = 'picking' and o.row_data->'recall_hold' = 'false'::jsonb
    ) order by o.position), '[]'::jsonb)
  into v_orders
  from jsonb_array_elements(v_queue->'orders') with ordinality o(row_data, position)
  where o.row_data->'is_test_order' = 'false'::jsonb
    and zooget_private.pilot_fulfillment_order_is_eligible((o.row_data->>'order_id')::uuid);

  return jsonb_set(v_queue, '{orders}', v_orders);
end;
$$;

revoke all on function zooget_private.pilot_fulfillment_order_is_eligible(uuid),
  zooget_private.hub_stock_discrepancies(text, boolean),
  zooget_private.report_stock_discrepancy(uuid, uuid, integer, uuid, boolean),
  zooget_private.resolve_stock_discrepancy(uuid, boolean)
from public, anon, authenticated, service_role;

revoke all on function public.hub_pilot_stock_discrepancies_v1(text),
  public.report_pilot_stock_discrepancy_v1(uuid, uuid, integer, uuid),
  public.resolve_pilot_stock_discrepancy_v1(uuid), public.hub_pilot_fulfillment_v1(text)
from public, anon, authenticated, service_role;

grant execute on function public.hub_pilot_stock_discrepancies_v1(text),
  public.report_pilot_stock_discrepancy_v1(uuid, uuid, integer, uuid),
  public.resolve_pilot_stock_discrepancy_v1(uuid), public.hub_pilot_fulfillment_v1(text)
to authenticated;
