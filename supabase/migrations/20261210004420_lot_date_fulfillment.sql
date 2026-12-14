-- A fulfillment hold follows the lot captured for an order, even if the SKU's
-- current lot is later replaced. Existing undated traces retain their policy.
create function zooget_private.order_lot_date_held(p_order_id uuid, p_hub_slug text, p_at timestamptz)
returns boolean
language sql stable set search_path = '' as $$
  select exists (
    select 1 from zooget_private.order_inventory_lots t
    join zooget_private.inventory_lots l using (lot_id, product_id)
    where t.order_id = p_order_id and l.hub_slug = p_hub_slug and l.sell_through_on is not null
      and zooget_private.lot_date_saleable(l, p_at) is not true
  );
$$;

-- The caller already holds the order. Lot receipt, recall and dated-lot
-- quarantine serialize on these catalog rows, in ascending product order.
create function zooget_private.lock_traced_order_catalog(p_order_id uuid, p_hub_slug text)
returns void
language plpgsql set search_path = '' as $$
begin
  perform 1 from zooget_private.order_inventory_lots t
  join zooget_private.hub_catalog c on c.product_id = t.product_id and c.hub_slug = p_hub_slug
  where t.order_id = p_order_id order by c.product_id for share of c;
end;
$$;

revoke all on function zooget_private.order_lot_date_held(uuid, text, timestamptz),
  zooget_private.lock_traced_order_catalog(uuid, text)
from public, anon, authenticated, service_role;

create or replace function zooget_private.guard_lot_fulfillment()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- Fulfillment already holds the order row. Recall never takes an order lock.
  perform zooget_private.lock_traced_order_catalog(old.id, old.hub_slug);
  if exists (
    select 1 from zooget_private.order_inventory_lots t
    join zooget_private.product_recalls r using (lot_id)
    where t.order_id = old.id
  ) then
    raise exception 'product_recall_hold';
  end if;

  if zooget_private.order_lot_date_held(old.id, old.hub_slug, clock_timestamp()) then
    raise exception 'lot_date_hold';
  end if;

  if new.status = 'packed' and old.status = 'picking' and exists (
    select 1 from zooget_private.order_inventory_lots t where t.order_id = old.id and t.picked_at is null
  ) then
    raise exception 'lot_confirmation_required';
  end if;
  return new;
end;
$$;

create or replace function zooget_private.confirm_picked_lot(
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
  v_pick_at timestamptz;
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
  perform zooget_private.lock_traced_order_catalog(p_order_id, v_order.hub_slug);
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
    v_pick_at := clock_timestamp();
    if zooget_private.order_lot_date_held(p_order_id, v_order.hub_slug, v_pick_at) then
      raise exception 'lot_date_hold';
    end if;
    update zooget_private.order_inventory_lots t set picked_at = v_pick_at, picked_by = v_actor
    where t.order_id = p_order_id and t.product_id = p_product_id;
  end if;
  return true;
end;
$$;

create or replace function zooget_private.advance_order_fulfillment_v1(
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

  if p_action = 'deliver' then
    select c.* into v_challenge from zooget_private.order_delivery_challenges as c
    where c.order_id = p_order_id;
    if not found then
      raise exception 'stale_transition';
    end if;
  end if;

  -- The status/rider trigger guards all real transitions. A same-rider
  -- assignment does not fire it. A rider must not consume even an invalid PIN
  -- attempt after the cutoff. Keep replay above these current-state checks.
  begin
    if p_action = 'deliver' or (p_action = 'assign_rider' and v_rider_id = v_order.rider_id) then
      perform zooget_private.lock_traced_order_catalog(p_order_id, v_order.hub_slug);
      if zooget_private.order_lot_date_held(p_order_id, v_order.hub_slug, clock_timestamp()) then
        if p_action = 'deliver' and exists (
          select 1 from zooget_private.stock_discrepancies d where d.order_id = p_order_id and d.resolved_at is null
        ) then
          raise exception 'stock_discrepancy_open';
        end if;
        if exists (
          select 1 from zooget_private.order_inventory_lots t
          join zooget_private.product_recalls r using (lot_id) where t.order_id = p_order_id
        ) then
          raise exception 'product_recall_hold';
        end if;
        raise exception 'lot_date_hold';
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
  exception when raise_exception then
    get stacked diagnostics v_error = message_text;
    if v_error <> 'lot_date_hold' then raise; end if;
    -- Keep the rejection in the existing request ledger. If cutoff occurs
    -- during the handoff, the subtransaction also rolls back any PIN change.
  end;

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

create or replace function zooget_private.report_stock_discrepancy(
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

    perform zooget_private.lock_traced_order_catalog(p_order_id, v_order.hub_slug);
    if p_pilot and exists (
      select 1 from zooget_private.order_inventory_lots t
      join zooget_private.product_recalls r using (lot_id) where t.order_id = p_order_id
    ) then
      raise exception 'product_recall_hold';
    end if;
    if zooget_private.order_lot_date_held(p_order_id, v_order.hub_slug, clock_timestamp()) then
      raise exception 'lot_date_hold';
    end if;

    if p_pilot then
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

create or replace function zooget_private.resolve_stock_discrepancy(p_case_id uuid, p_pilot boolean)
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

    -- Both environments must check the complete traced order before deducting
    -- replacement units. Reload the current lot after these catalog locks.
    perform 1 from jsonb_to_recordset(v_order.items) i(product_id uuid)
    join zooget_private.hub_catalog c on c.hub_slug = v_hub_slug and c.product_id = i.product_id
    order by c.product_id for update of c;

    if p_pilot then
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

    if zooget_private.order_lot_date_held(v_order.id, v_hub_slug, v_now)
      or zooget_private.catalog_lot_date_available(v_hub_slug, v_case.product_id, v_now) is not true then
      raise exception 'lot_date_hold';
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

-- Both operations and rider clients use this role-scoped projection.
alter function public.hub_fulfillment_v1(text) set schema zooget_private;

create function public.hub_fulfillment_v1(p_hub_slug text)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_queue jsonb := zooget_private.hub_fulfillment_v1(p_hub_slug);
  v_orders jsonb;
  v_at timestamptz := statement_timestamp();
begin
  select coalesce(jsonb_agg(
    case when zooget_private.order_lot_date_held((o.row_data->>'order_id')::uuid, p_hub_slug, v_at)
      then o.row_data || jsonb_build_object(
        'lot_date_hold', true, 'allowed_actions', '[]'::jsonb, 'can_report_stock_discrepancy', false)
      else o.row_data end
    order by o.position), '[]'::jsonb)
  into v_orders
  from jsonb_array_elements(v_queue->'orders') with ordinality o(row_data, position);
  return jsonb_set(v_queue, '{orders}', v_orders);
end;
$$;

revoke all on function zooget_private.hub_fulfillment_v1(text), public.hub_fulfillment_v1(text)
from public, anon, authenticated, service_role;
grant execute on function public.hub_fulfillment_v1(text) to authenticated;

create or replace function public.hub_pilot_fulfillment_v1(p_hub_slug text)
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
      and o.row_data->'lot_date_hold' is distinct from 'true'::jsonb
    ) order by o.position), '[]'::jsonb)
  into v_orders
  from jsonb_array_elements(v_queue->'orders') with ordinality o(row_data, position)
  where o.row_data->'is_test_order' = 'false'::jsonb
    and zooget_private.pilot_fulfillment_order_is_eligible((o.row_data->>'order_id')::uuid);

  return jsonb_set(v_queue, '{orders}', v_orders);
end;
$$;

create or replace function zooget_private.pilot_fulfillment_notice(p_order_id uuid, p_hub_slug text, p_status text)
returns text
language sql stable set search_path = '' as $$
  select case
    when p_status = 'cancelled' then null
    when exists (
      select 1 from zooget_private.order_inventory_lots t
      join zooget_private.inventory_lots l using (lot_id, product_id)
      join zooget_private.product_recalls r using (lot_id)
      where t.order_id = p_order_id and l.hub_slug = p_hub_slug
    ) then case when p_status = 'delivered' then 'recall_notice' else 'recall_hold' end
    when p_status = 'picking' and exists (
      select 1 from zooget_private.stock_discrepancies d
      where d.order_id = p_order_id and d.resolved_at is null
    ) then 'stock_review'
    when p_status in ('confirmed', 'picking', 'packed', 'out_for_delivery')
      and zooget_private.order_lot_date_held(p_order_id, p_hub_slug, statement_timestamp()) then 'lot_date_hold'
  end;
$$;

create or replace function public.get_order_delivery_pin_v1(p_order_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select c.pin
  from zooget_private.order_delivery_challenges c
  join zooget_private.checkout_orders o on o.id = c.order_id
  join zooget_private.checkout_reservations r on r.id = o.reservation_id
  where c.order_id = p_order_id and o.status = 'out_for_delivery' and r.user_id = auth.uid()
    and not zooget_private.order_lot_date_held(o.id, o.hub_slug, clock_timestamp())
    and (
      not zooget_private.production_pilot_is_designated()
      or not zooget_private.pilot_fulfillment_order_is_eligible(o.id)
      or zooget_private.pilot_fulfillment_notice(o.id, o.hub_slug, o.status) is distinct from 'recall_hold'
    );
$$;

create or replace function public.customer_order_receipt_v1(p_order_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'order_id', o.order_id, 'created_at', o.created_at, 'status', o.status, 'kind', o.kind,
    'subtotal_paise', o.subtotal_paise, 'items', o.items,
    'processed_refund_paise', refunds.processed, 'pending_refund_paise', refunds.pending,
    'failed_refund_paise', refunds.failed,
    'tickets', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc, t.ticket_id desc), '[]'::jsonb)
      from zooget_private.order_support_ticket_summary t where t.order_id = o.order_id
    )
  ) || case when o.status in ('confirmed', 'picking', 'packed', 'out_for_delivery')
      and zooget_private.order_lot_date_held(o.order_id, o.hub_slug, statement_timestamp())
    then jsonb_build_object('fulfillment_notice', 'lot_date_hold') else '{}'::jsonb end
  from zooget_private.staging_receipt_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  cross join lateral (
    select coalesce(sum(refund.amount_paise) filter (where refund.status = 'processed'), 0) as processed,
      coalesce(sum(refund.amount_paise) filter (where refund.status = 'pending'), 0) as pending,
      coalesce(sum(refund.amount_paise) filter (where refund.status = 'failed'), 0) as failed
    from (
      select min(e.amount_paise) as amount_paise, min(e.status) as status
      from zooget_private.reconciliation_refunds(o.case_id, o.provider_payment_id, o.subtotal_paise) e
      left join zooget_private.checkout_order_cancellations cancellation on cancellation.provider_refund_id = e.refund_id
      left join zooget_private.checkout_order_item_refunds item on item.provider_refund_id = e.refund_id
      left join zooget_private.checkout_capture_refunds late on late.provider_refund_id = e.refund_id
      where o.kind = 'razorpay_test'
      group by coalesce('provider:' || e.refund_id, 'receipt:' || e.receipt)
      having min(e.amount_paise) = max(e.amount_paise) and min(e.status) = max(e.status)
        and not bool_or(
          (cancellation.provider_payment_id is not null and cancellation.provider_payment_id <> o.provider_payment_id)
          or (item.provider_payment_id is not null and item.provider_payment_id <> o.provider_payment_id)
          or (late.case_id is not null and late.case_id <> o.case_id)
        )
    ) refund
  ) refunds
  where o.order_id = p_order_id and r.user_id = auth.uid();
$$;

alter table zooget_private.pilot_order_cancellation_stock
  drop constraint pilot_order_cancellation_stock_outcome_check,
  add constraint pilot_order_cancellation_stock_outcome_check check (
    outcome in ('restored', 'missing_lot', 'quantity_mismatch', 'lot_retired', 'lot_recalled',
      'catalog_disabled', 'capacity_conflict', 'lot_date_hold'));

create or replace function zooget_private.restore_pilot_cancelled_stock(o zooget_private.checkout_orders)
returns void language plpgsql volatile set search_path = '' as $$
begin
  -- Lot receipt, recall, and quarantine serialize on these same catalog rows.
  perform c.product_id
  from jsonb_to_recordset(o.items) i(product_id uuid, quantity integer)
  join zooget_private.hub_catalog c on c.hub_slug = o.hub_slug and c.product_id = i.product_id
  order by c.product_id for update of c;

  insert into zooget_private.pilot_order_cancellation_stock (order_id, product_id, quantity, original_lot_id, outcome)
  select o.id, i.product_id, i.quantity, t.lot_id,
    case
      when l.lot_id is null then 'missing_lot'
      when t.quantity <> i.quantity then 'quantity_mismatch'
      when l.retired_at is not null then 'lot_retired'
      when recall.recall_id is not null then 'lot_recalled'
      when zooget_private.lot_date_saleable(l, clock_timestamp()) is not true then 'lot_date_hold'
      when not coalesce(c.enabled and p.enabled, false) then 'catalog_disabled'
      when c.available_units::bigint + i.quantity > l.received_units then 'capacity_conflict'
      else 'restored'
    end
  from jsonb_to_recordset(o.items) i(product_id uuid, quantity integer)
  left join zooget_private.order_inventory_lots t on t.order_id = o.id and t.product_id = i.product_id
  left join zooget_private.inventory_lots l on l.lot_id = t.lot_id and l.product_id = i.product_id and l.hub_slug = o.hub_slug
  left join zooget_private.product_recalls recall on recall.lot_id = l.lot_id
  left join zooget_private.hub_catalog c on c.hub_slug = o.hub_slug and c.product_id = i.product_id
  left join zooget_private.products p on p.id = i.product_id;

  update zooget_private.hub_catalog c set available_units = c.available_units + decision.quantity
  from zooget_private.pilot_order_cancellation_stock decision
  where decision.order_id = o.id and decision.outcome = 'restored'
    and c.hub_slug = o.hub_slug and c.product_id = decision.product_id;
end;
$$;

create or replace function public.staging_order_cancellation_v1(p_user_id uuid, p_order_id uuid, p_cancel boolean)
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
    where i.reservation_id = v_order.reservation_id and c.hub_slug = v_order.hub_slug and c.product_id = i.product_id
      and not exists (
        select 1 from zooget_private.order_inventory_lots t
        join zooget_private.inventory_lots l using (lot_id, product_id)
        where t.order_id = p_order_id and t.product_id = i.product_id and l.hub_slug = v_order.hub_slug
          and zooget_private.lot_date_saleable(l, clock_timestamp()) is not true
      );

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
