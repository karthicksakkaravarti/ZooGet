-- The lot ledger is shared. Environment-specific entry points keep staff
-- permissions, catalog locks and physical stock rules in one implementation.
alter function public.hub_recall_lots_v1(text) set schema zooget_private;
alter function public.receive_inventory_lot_v1(text, uuid, text, text, integer) set schema zooget_private;
alter function public.start_product_recall_v1(uuid, text) set schema zooget_private;
alter function public.hub_recall_orders_v1(uuid, integer) set schema zooget_private;

create function zooget_private.require_lot_environment(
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
end;
$$;

create function zooget_private.confirm_picked_lot(
  p_order_id uuid, p_product_id uuid, p_lot_code text, p_pilot boolean
)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_code text := btrim(p_lot_code);
  v_order zooget_private.checkout_orders%rowtype;
  v_trace zooget_private.order_inventory_lots%rowtype;
  v_expected_code text;
begin
  perform zooget_private.require_lot_environment(p_pilot);
  if v_actor is null then
    raise exception 'forbidden';
  end if;
  if p_order_id is null or p_product_id is null or (v_code ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,39}$') is not true then
    raise exception 'invalid_request';
  end if;

  select o.* into v_order from zooget_private.checkout_orders o
  join zooget_private.hub_staff_memberships m on m.hub_slug = o.hub_slug and m.user_id = v_actor
    and m.role = 'picker' and m.active
  where o.id = p_order_id and o.hub_slug = 'ramanathapuram-city-center'
  for update of o for share of m;
  if not found or (p_pilot and not zooget_private.pilot_fulfillment_order_is_eligible(p_order_id)) then
    raise exception 'forbidden';
  end if;

  select t.* into v_trace from zooget_private.order_inventory_lots t
  where t.order_id = p_order_id and t.product_id = p_product_id;
  if not found then
    raise exception 'invalid_request';
  end if;
  select l.lot_code into strict v_expected_code from zooget_private.inventory_lots l
  where l.lot_id = v_trace.lot_id and l.product_id = p_product_id;
  if v_code <> v_expected_code then
    raise exception 'lot_mismatch';
  end if;
  if not p_pilot and v_trace.picked_at is not null then
    return true;
  end if;
  if v_trace.picked_at is null and v_order.status <> 'picking' then
    raise exception 'stale_transition';
  end if;
  if p_pilot and exists (
    select 1 from zooget_private.stock_discrepancies d where d.order_id = p_order_id and d.resolved_at is null
  ) then
    raise exception 'stock_discrepancy_open';
  end if;

  -- Reporting a shortage uses the same order lock and invalidates that item's
  -- prior confirmation. Recall serializes on the full order's catalog rows.
  perform 1 from zooget_private.order_inventory_lots t
  join zooget_private.hub_catalog c on c.product_id = t.product_id and c.hub_slug = v_order.hub_slug
  where t.order_id = p_order_id order by c.product_id for share of c;
  if exists (
    select 1 from zooget_private.order_inventory_lots t
    join zooget_private.product_recalls r using (lot_id) where t.order_id = p_order_id
  ) then
    raise exception 'product_recall_hold';
  end if;
  if p_pilot and not exists (
    select 1 from zooget_private.inventory_lots l
    where l.lot_id = v_trace.lot_id and l.product_id = p_product_id and l.hub_slug = v_order.hub_slug
      and (v_trace.picked_at is not null or l.retired_at is null)
      and v_order.items @> jsonb_build_array(jsonb_build_object('product_id', p_product_id, 'quantity', v_trace.quantity))
  ) then
    raise exception 'lot_not_eligible';
  end if;

  if v_trace.picked_at is null then
    update zooget_private.order_inventory_lots t set picked_at = clock_timestamp(), picked_by = v_actor
    where t.order_id = p_order_id and t.product_id = p_product_id;
  end if;
  return true;
end;
$$;

create function public.hub_recall_lots_v1(p_hub_slug text)
returns table (lot_id uuid, product_id uuid, product_name text, lot_code text, supplier text,
  received_units integer, received_at timestamptz, active boolean, storefront_enabled boolean,
  available_units integer, recall_id uuid, recall_reason text, recalled_at timestamptz, quarantined_units integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_lot_environment(false, p_hub_slug);
  return query select * from zooget_private.hub_recall_lots_v1(p_hub_slug);
end;
$$;

create function public.hub_pilot_recall_lots_v1(p_hub_slug text)
returns table (lot_id uuid, product_id uuid, product_name text, lot_code text, supplier text,
  received_units integer, received_at timestamptz, active boolean, storefront_enabled boolean,
  available_units integer, recall_id uuid, recall_reason text, recalled_at timestamptz, quarantined_units integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_lot_environment(true, p_hub_slug);
  return query select * from zooget_private.hub_recall_lots_v1(p_hub_slug);
end;
$$;

create function public.receive_inventory_lot_v1(
  p_hub_slug text, p_product_id uuid, p_lot_code text, p_supplier text, p_units integer
)
returns table (lot_id uuid, product_id uuid, product_name text, lot_code text, supplier text,
  received_units integer, received_at timestamptz, active boolean, storefront_enabled boolean,
  available_units integer, recall_id uuid, recall_reason text, recalled_at timestamptz, quarantined_units integer)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_lot_environment(false, p_hub_slug);
  return query select * from zooget_private.receive_inventory_lot_v1(p_hub_slug, p_product_id, p_lot_code, p_supplier, p_units);
end;
$$;

create function public.receive_pilot_inventory_lot_v1(
  p_hub_slug text, p_product_id uuid, p_lot_code text, p_supplier text, p_units integer
)
returns table (lot_id uuid, product_id uuid, product_name text, lot_code text, supplier text,
  received_units integer, received_at timestamptz, active boolean, storefront_enabled boolean,
  available_units integer, recall_id uuid, recall_reason text, recalled_at timestamptz, quarantined_units integer)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_lot_environment(true, p_hub_slug);
  return query select * from zooget_private.receive_inventory_lot_v1(p_hub_slug, p_product_id, p_lot_code, p_supplier, p_units);
end;
$$;

create or replace function public.confirm_picked_lot_v1(p_order_id uuid, p_product_id uuid, p_lot_code text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select zooget_private.confirm_picked_lot(p_order_id, p_product_id, p_lot_code, false);
$$;

create function public.confirm_pilot_picked_lot_v1(p_order_id uuid, p_product_id uuid, p_lot_code text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select zooget_private.confirm_picked_lot(p_order_id, p_product_id, p_lot_code, true);
$$;

create function public.start_product_recall_v1(p_lot_id uuid, p_reason text)
returns table (lot_id uuid, product_id uuid, product_name text, lot_code text, supplier text,
  received_units integer, received_at timestamptz, active boolean, storefront_enabled boolean,
  available_units integer, recall_id uuid, recall_reason text, recalled_at timestamptz, quarantined_units integer)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_lot_environment(false);
  return query select * from zooget_private.start_product_recall_v1(p_lot_id, p_reason);
end;
$$;

create function public.start_pilot_product_recall_v1(p_lot_id uuid, p_reason text)
returns table (lot_id uuid, product_id uuid, product_name text, lot_code text, supplier text,
  received_units integer, received_at timestamptz, active boolean, storefront_enabled boolean,
  available_units integer, recall_id uuid, recall_reason text, recalled_at timestamptz, quarantined_units integer)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_lot_environment(true);
  return query select * from zooget_private.start_product_recall_v1(p_lot_id, p_reason);
end;
$$;

create function public.hub_recall_orders_v1(p_recall_id uuid, p_offset integer default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_lot_environment(false);
  return zooget_private.hub_recall_orders_v1(p_recall_id, p_offset);
end;
$$;

create function public.hub_pilot_recall_orders_v1(p_recall_id uuid, p_offset integer default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform zooget_private.require_lot_environment(true);
  return zooget_private.hub_recall_orders_v1(p_recall_id, p_offset);
end;
$$;

revoke all on function zooget_private.require_lot_environment(boolean, text),
  zooget_private.confirm_picked_lot(uuid, uuid, text, boolean), zooget_private.hub_recall_lots_v1(text),
  zooget_private.receive_inventory_lot_v1(text, uuid, text, text, integer),
  zooget_private.start_product_recall_v1(uuid, text), zooget_private.hub_recall_orders_v1(uuid, integer)
  from public, anon, authenticated, service_role;

revoke all on function public.hub_recall_lots_v1(text), public.hub_pilot_recall_lots_v1(text),
  public.receive_inventory_lot_v1(text, uuid, text, text, integer),
  public.receive_pilot_inventory_lot_v1(text, uuid, text, text, integer),
  public.confirm_picked_lot_v1(uuid, uuid, text), public.confirm_pilot_picked_lot_v1(uuid, uuid, text),
  public.start_product_recall_v1(uuid, text), public.start_pilot_product_recall_v1(uuid, text),
  public.hub_recall_orders_v1(uuid, integer), public.hub_pilot_recall_orders_v1(uuid, integer)
  from public, anon, authenticated, service_role;

grant execute on function public.hub_recall_lots_v1(text), public.hub_pilot_recall_lots_v1(text),
  public.receive_inventory_lot_v1(text, uuid, text, text, integer),
  public.receive_pilot_inventory_lot_v1(text, uuid, text, text, integer),
  public.confirm_picked_lot_v1(uuid, uuid, text), public.confirm_pilot_picked_lot_v1(uuid, uuid, text),
  public.start_product_recall_v1(uuid, text), public.start_pilot_product_recall_v1(uuid, text),
  public.hub_recall_orders_v1(uuid, integer), public.hub_pilot_recall_orders_v1(uuid, integer)
  to authenticated;
