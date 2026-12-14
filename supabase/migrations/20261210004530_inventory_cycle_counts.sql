-- Count the active lot without allocating or changing any accepted order.
create table zooget_private.inventory_cycle_counts (
  count_id uuid primary key default gen_random_uuid(),
  hub_slug text not null references zooget_private.hubs (slug),
  lot_id uuid not null,
  product_id uuid not null,
  lot_code text not null,
  name_en text not null,
  name_ta text not null,
  catalog_revision uuid not null,
  expected_units integer not null check (expected_units >= 0),
  counted_units integer not null check (counted_units >= 0),
  reserved_units bigint not null check (reserved_units >= 0),
  unseparated_order_units bigint check (unseparated_order_units >= 0),
  expected_shelf_units bigint generated always as (expected_units + unseparated_order_units) stored,
  target_units bigint generated always as (
    case when unseparated_order_units is not null then greatest(0, counted_units - unseparated_order_units) end
  ) stored,
  allocated_shortage_units bigint generated always as (
    case when unseparated_order_units is not null then greatest(0, unseparated_order_units - counted_units) end
  ) stored,
  allocation_fingerprint text not null,
  reservation_fingerprint text not null,
  activity_revision text generated always as (allocation_fingerprint || reservation_fingerprint) stored,
  approval_block_reason text check (approval_block_reason in (
    'lot_not_eligible', 'cycle_count_unverified_allocations', 'cycle_count_open_discrepancy',
    'cycle_count_not_adjustable', 'cycle_count_reserved_stock'
  )),
  reason text not null check (char_length(reason) between 3 and 240 and reason !~ '[[:cntrl:]]'),
  evidence_reference text not null check (evidence_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$'),
  reported_at timestamptz not null,
  reported_by uuid not null,
  report_request_id uuid not null,
  approved_at timestamptz,
  approved_by uuid,
  approval_reference text check (approval_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$'),
  approval_request_id uuid,
  approved_units integer,
  resulting_catalog_revision uuid,
  foreign key (lot_id, product_id) references zooget_private.inventory_lots (lot_id, product_id),
  unique (hub_slug, report_request_id),
  unique (hub_slug, approval_request_id),
  check (
    (num_nonnulls(approved_at, approved_by, approval_reference, approval_request_id,
      approved_units, resulting_catalog_revision) = 0)
    or (num_nonnulls(approved_at, approved_by, approval_reference, approval_request_id,
      approved_units, resulting_catalog_revision) = 6
      and approved_by <> reported_by and approved_at >= reported_at and approval_block_reason is null
      and target_units is not null and approved_units = target_units and approved_units >= reserved_units
      and approved_units < expected_units and resulting_catalog_revision <> catalog_revision)
  )
);

create index inventory_cycle_counts_hub_recency_idx
  on zooget_private.inventory_cycle_counts (hub_slug, reported_at desc, count_id desc);
create index inventory_cycle_counts_hub_lot_recency_idx
  on zooget_private.inventory_cycle_counts (hub_slug, lot_id, reported_at desc, count_id desc);

alter table zooget_private.inventory_cycle_counts enable row level security;
revoke all on zooget_private.inventory_cycle_counts from public, anon, authenticated, service_role;

create view zooget_private.inventory_cycle_count_summary as
  select count_id, lot_id, product_id, lot_code, name_en, name_ta, catalog_revision, activity_revision,
    expected_units, counted_units, reserved_units, unseparated_order_units,
    expected_shelf_units, target_units, allocated_shortage_units, approval_block_reason,
    reason, evidence_reference, reported_at, reported_by, approved_at, approved_by,
    approval_reference, approved_units, resulting_catalog_revision
  from zooget_private.inventory_cycle_counts;

create function zooget_private.require_inventory_cycle_count_staff(p_hub_slug text, p_lock boolean)
returns void language plpgsql set search_path = '' as $$
begin
  if p_hub_slug is distinct from 'ramanathapuram-city-center' then
    raise exception 'forbidden';
  end if;
  if p_lock then
    perform 1 from zooget_private.hub_staff_memberships m
    where m.hub_slug = p_hub_slug and m.user_id = auth.uid() and m.active and m.role in ('admin','picker')
    order by m.role for share;
  else
    perform 1 from zooget_private.hub_staff_memberships m
    where m.hub_slug = p_hub_slug and m.user_id = auth.uid() and m.active and m.role in ('admin','picker');
  end if;
  if not found then
    raise exception 'forbidden';
  end if;
  perform zooget_private.require_pilot_staff_mfa();
end;
$$;

-- A digest detects changes to the exact allocations and reservations, including
-- changes to picking or binding state which do not update the catalog revision.
create function zooget_private.inventory_cycle_count_activity(
  p_hub_slug text, p_product_id uuid, p_lot_id uuid, p_at timestamptz
)
returns table (
  reserved_units bigint, unseparated_order_units bigint, open_discrepancy boolean,
  allocations_verified boolean, allocation_fingerprint text, reservation_fingerprint text
)
language sql stable set search_path = '' as $$
  with held as (
    select r.id, r.expires_at, i.quantity, p.provider_order_id, p.pilot_quote_id,
      (i.quantity is not null and r.items @> jsonb_build_array(jsonb_build_object(
        'product_id', p_product_id, 'quantity', i.quantity))) as verified
    from zooget_private.checkout_reservations r
    left join zooget_private.checkout_reservation_items i
      on i.reservation_id = r.id and i.product_id = p_product_id
    left join zooget_private.checkout_payments p on p.reservation_id = r.id
    where r.hub_slug = p_hub_slug and r.released_at is null and r.expires_at > p_at
      and (i.product_id is not null or r.items @> jsonb_build_array(jsonb_build_object('product_id', p_product_id)))
  ), accepted as (
    select o.id, o.status, t.lot_id, t.quantity, t.picked_at, d.case_id, d.missing_units,
      (t.lot_id is not distinct from p_lot_id and t.quantity is not null
        and i.quantity is not distinct from t.quantity
        and (t.picked_at is not null or o.status in ('confirmed','picking'))
        and o.items @> jsonb_build_array(jsonb_build_object('product_id', p_product_id, 'quantity', t.quantity))
        and (case when zooget_private.production_pilot_is_designated()
          then zooget_private.pilot_fulfillment_order_is_eligible(o.id)
          else exists (select 1 from zooget_private.staging_order_cancel_method(o.reservation_id, o.subtotal_paise))
        end)) as verified
    from zooget_private.checkout_orders o
    left join zooget_private.order_inventory_lots t on t.order_id = o.id and t.product_id = p_product_id
    left join zooget_private.checkout_reservation_items i on i.reservation_id = o.reservation_id and i.product_id = p_product_id
    left join zooget_private.stock_discrepancies d on d.order_id = o.id
      and d.product_id = p_product_id and d.resolved_at is null
    where o.hub_slug = p_hub_slug and o.status in ('confirmed','picking','packed','out_for_delivery')
      and (t.product_id is not null or i.product_id is not null
        or o.items @> jsonb_build_array(jsonb_build_object('product_id', p_product_id)))
  ), held_summary as (
    select coalesce(sum(quantity), 0) as reserved_units,
      coalesce(bool_and(verified is true), true) as verified,
      coalesce(jsonb_agg(jsonb_build_array(id, extract(epoch from expires_at), quantity, provider_order_id, pilot_quote_id)
        order by id), '[]'::jsonb) as evidence
    from held
  ), accepted_summary as (
    select coalesce(sum(quantity) filter (where picked_at is null), 0) as unseparated_order_units,
      coalesce(bool_or(case_id is not null), false) as open_discrepancy,
      coalesce(bool_and(verified is true), true) as verified,
      coalesce(jsonb_agg(jsonb_build_array(id, status, lot_id, quantity, extract(epoch from picked_at), case_id, missing_units)
        order by id), '[]'::jsonb) as evidence
    from accepted
  )
  select h.reserved_units, case when a.verified then a.unseparated_order_units end, a.open_discrepancy,
    h.verified and a.verified,
    encode(sha256(convert_to(a.evidence::text, 'UTF8')), 'hex'),
    encode(sha256(convert_to(h.evidence::text, 'UTF8')), 'hex')
  from held_summary h cross join accepted_summary a;
$$;

-- Releases do not take the catalog lock. Pin the active reservation rows without
-- waiting on an in-flight capture or checkout holding the inverse lock order.
create function zooget_private.lock_inventory_cycle_count_reservations(
  p_hub_slug text, p_product_id uuid, p_at timestamptz
)
returns void language plpgsql set search_path = '' as $$
begin
  perform 1 from zooget_private.checkout_reservations r
  where r.hub_slug = p_hub_slug and r.released_at is null and r.expires_at > p_at
    and (r.items @> jsonb_build_array(jsonb_build_object('product_id', p_product_id))
      or exists (select 1 from zooget_private.checkout_reservation_items i
        where i.reservation_id = r.id and i.product_id = p_product_id))
  order by r.id for share of r nowait;
exception when lock_not_available then
  raise exception 'stale_cycle_count';
end;
$$;

create function zooget_private.inventory_cycle_count_lot_eligible(
  p_lot zooget_private.inventory_lots, p_catalog zooget_private.hub_catalog, p_at timestamptz
)
returns boolean language sql stable set search_path = '' as $$
  select p_catalog.enabled
    and exists (select 1 from zooget_private.products p where p.id = p_catalog.product_id and p.enabled)
    and zooget_private.lot_date_saleable(p_lot, p_at)
    and (not p_catalog.requires_lot_dates or p_lot.sell_through_on is not null)
    and not exists (select 1 from zooget_private.product_recalls r where r.lot_id = p_lot.lot_id);
$$;

create function public.hub_inventory_cycle_count_lots_v1(p_hub_slug text, p_search text default '')
returns table (lot_id uuid, product_id uuid, lot_code text, slug text, name_en text, name_ta text)
language plpgsql security definer set search_path = '' as $$
declare
  v_search text := lower(btrim(p_search));
begin
  perform zooget_private.require_inventory_cycle_count_staff(p_hub_slug, false);
  if v_search is null or char_length(v_search) > 120 or v_search ~ '[[:cntrl:]]' then
    raise exception 'invalid_cycle_count';
  end if;
  return query select l.lot_id, l.product_id, l.lot_code, p.slug, p.name_en, p.name_ta
  from zooget_private.inventory_lots l
  join zooget_private.hub_catalog c using (hub_slug, product_id)
  join zooget_private.products p on p.id = l.product_id
  where l.hub_slug = p_hub_slug and l.retired_at is null
    and zooget_private.inventory_cycle_count_lot_eligible(l, c, statement_timestamp())
    and (v_search = '' or strpos(lower(l.lot_code), v_search) > 0 or strpos(p.slug, v_search) > 0
      or strpos(lower(p.name_en), v_search) > 0 or strpos(lower(p.name_ta), v_search) > 0)
  order by p.name_en, l.lot_id
  limit 50;
end;
$$;

create function public.inventory_cycle_count_lot_v1(p_hub_slug text, p_lot_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_result jsonb;
  v_at timestamptz := statement_timestamp();
begin
  perform zooget_private.require_inventory_cycle_count_staff(p_hub_slug, false);
  select jsonb_build_object('lot_id', l.lot_id, 'product_id', p.id, 'lot_code', l.lot_code,
    'name_en', p.name_en, 'name_ta', p.name_ta, 'catalog_revision', c.admin_revision,
    'activity_revision', a.allocation_fingerprint || a.reservation_fingerprint, 'available_units', c.available_units, 'reserved_units', a.reserved_units,
    'unseparated_order_units', a.unseparated_order_units, 'allocations_verified', a.allocations_verified,
    'expected_shelf_units', c.available_units + a.unseparated_order_units,
    'open_discrepancy', a.open_discrepancy, 'as_of', v_at)
  into v_result
  from zooget_private.inventory_lots l
  join zooget_private.hub_catalog c using (hub_slug, product_id)
  join zooget_private.products p on p.id = l.product_id
  cross join lateral zooget_private.inventory_cycle_count_activity(l.hub_slug, l.product_id, l.lot_id, v_at) a
  where l.hub_slug = p_hub_slug and l.lot_id = p_lot_id
    and zooget_private.inventory_cycle_count_lot_eligible(l, c, v_at);
  if not found then raise exception 'lot_not_eligible'; end if;
  return v_result;
end;
$$;

create function public.hub_inventory_cycle_counts_v1(p_hub_slug text, p_lot_id uuid default null)
returns setof zooget_private.inventory_cycle_count_summary language plpgsql security definer set search_path = '' as $$
begin
  perform zooget_private.require_inventory_cycle_count_staff(p_hub_slug, false);
  return query select s.* from zooget_private.inventory_cycle_counts c
  join zooget_private.inventory_cycle_count_summary s using (count_id)
  where c.hub_slug = p_hub_slug and (p_lot_id is null or c.lot_id = p_lot_id)
  order by c.reported_at desc, c.count_id desc
  limit 50;
end;
$$;

create function public.report_inventory_cycle_count_v1(
  p_hub_slug text, p_lot_id uuid, p_expected_catalog_revision uuid, p_expected_activity_revision text, p_counted_units integer,
  p_reason text, p_evidence_reference text, p_request_id uuid
)
returns setof zooget_private.inventory_cycle_count_summary language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_reason text := btrim(p_reason);
  v_reference text := btrim(p_evidence_reference);
  v_count zooget_private.inventory_cycle_counts%rowtype;
  v_catalog zooget_private.hub_catalog%rowtype;
  v_lot zooget_private.inventory_lots%rowtype;
  v_activity record;
  v_at timestamptz;
  v_target_units bigint;
  v_block_reason text;
begin
  perform zooget_private.require_inventory_cycle_count_staff(p_hub_slug, true);
  if p_lot_id is null or p_expected_catalog_revision is null or p_request_id is null
    or (p_expected_activity_revision collate "C" ~ '^[a-f0-9]{128}$') is not true or (p_counted_units >= 0) is not true or (char_length(v_reason) between 3 and 240 and v_reason !~ '[[:cntrl:]]') is not true
    or (v_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true then
    raise exception 'invalid_cycle_count';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Inventory counts require READ COMMITTED isolation';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text, 45301));
  select c.* into v_count from zooget_private.inventory_cycle_counts c
  where c.hub_slug = p_hub_slug and c.report_request_id = p_request_id;
  if found then
    if (v_count.reported_by, v_count.lot_id, v_count.catalog_revision, v_count.activity_revision,
      v_count.counted_units, v_count.reason, v_count.evidence_reference) is distinct from
      (v_actor, p_lot_id, p_expected_catalog_revision, p_expected_activity_revision, p_counted_units, v_reason, v_reference) then
      raise exception 'request_conflict';
    end if;
  else
    -- Checkout, picking and replacement all take the same catalog lock before
    -- changing the stock or its use. Read the lot and obligations after the wait.
    select c.* into v_catalog from zooget_private.hub_catalog c
    join zooget_private.inventory_lots l using (hub_slug, product_id)
    where l.hub_slug = p_hub_slug and l.lot_id = p_lot_id for update of c;
    if not found then raise exception 'lot_not_eligible'; end if;
    if v_catalog.admin_revision is distinct from p_expected_catalog_revision then raise exception 'stale_cycle_count'; end if;
    select l.* into strict v_lot from zooget_private.inventory_lots l where l.lot_id = p_lot_id for share;
    if v_lot.retired_at is not null then raise exception 'lot_not_eligible'; end if;
    perform zooget_private.lock_inventory_cycle_count_reservations(p_hub_slug, v_lot.product_id, clock_timestamp());
    v_at := clock_timestamp();
    select * into strict v_activity from zooget_private.inventory_cycle_count_activity(
      p_hub_slug, v_lot.product_id, v_lot.lot_id, v_at);
    if (v_activity.allocation_fingerprint || v_activity.reservation_fingerprint) <> p_expected_activity_revision then
      raise exception 'stale_cycle_count';
    end if;
    v_target_units := greatest(0, p_counted_units - v_activity.unseparated_order_units);
    v_block_reason := case
      when not zooget_private.inventory_cycle_count_lot_eligible(v_lot, v_catalog, v_at) then 'lot_not_eligible'
      when not v_activity.allocations_verified then 'cycle_count_unverified_allocations'
      when v_activity.open_discrepancy then 'cycle_count_open_discrepancy'
      when v_target_units >= v_catalog.available_units then 'cycle_count_not_adjustable'
      when v_target_units < v_activity.reserved_units then 'cycle_count_reserved_stock'
    end;

    insert into zooget_private.inventory_cycle_counts
      (hub_slug, lot_id, product_id, lot_code, name_en, name_ta, catalog_revision, expected_units, counted_units,
        reserved_units, unseparated_order_units, allocation_fingerprint, reservation_fingerprint, approval_block_reason,
        reason, evidence_reference, reported_at, reported_by, report_request_id)
    select p_hub_slug, v_lot.lot_id, p.id, v_lot.lot_code, p.name_en, p.name_ta, v_catalog.admin_revision,
      v_catalog.available_units, p_counted_units, v_activity.reserved_units, v_activity.unseparated_order_units,
      v_activity.allocation_fingerprint, v_activity.reservation_fingerprint, v_block_reason,
      v_reason, v_reference, v_at, v_actor, p_request_id
    from zooget_private.products p where p.id = v_lot.product_id
    returning * into strict v_count;
  end if;
  return query select s.* from zooget_private.inventory_cycle_count_summary s where s.count_id = v_count.count_id;
end;
$$;

create function public.approve_inventory_cycle_count_v1(
  p_hub_slug text, p_count_id uuid, p_expected_catalog_revision uuid, p_approval_reference text, p_request_id uuid
)
returns setof zooget_private.inventory_cycle_count_summary language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_reference text := btrim(p_approval_reference);
  v_count zooget_private.inventory_cycle_counts%rowtype;
  v_catalog zooget_private.hub_catalog%rowtype;
  v_lot zooget_private.inventory_lots%rowtype;
  v_activity record;
  v_new_revision uuid;
  v_at timestamptz;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);
  if p_count_id is null or p_expected_catalog_revision is null or p_request_id is null
    or (v_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true then
    raise exception 'invalid_cycle_count';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Inventory adjustments require READ COMMITTED isolation';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text, 45302));
  select c.* into v_count from zooget_private.inventory_cycle_counts c
  where c.hub_slug = p_hub_slug and c.approval_request_id = p_request_id;
  if found then
    if (v_count.approved_by, v_count.count_id, v_count.catalog_revision, v_count.approval_reference)
      is distinct from (v_actor, p_count_id, p_expected_catalog_revision, v_reference) then
      raise exception 'request_conflict';
    end if;
  else
    select c.* into v_catalog from zooget_private.hub_catalog c
    join zooget_private.inventory_cycle_counts r using (hub_slug, product_id)
    where r.hub_slug = p_hub_slug and r.count_id = p_count_id for update of c;
    if not found then raise exception 'lot_not_eligible'; end if;
    select c.* into strict v_count from zooget_private.inventory_cycle_counts c
    where c.hub_slug = p_hub_slug and c.count_id = p_count_id for update;
    if v_count.approved_at is not null then raise exception 'request_conflict'; end if;
    if v_count.reported_by = v_actor then raise exception 'cycle_count_self_approval'; end if;
    if v_count.catalog_revision is distinct from p_expected_catalog_revision
      or v_catalog.admin_revision is distinct from v_count.catalog_revision then
      raise exception 'stale_cycle_count';
    end if;
    select l.* into strict v_lot from zooget_private.inventory_lots l where l.lot_id = v_count.lot_id for share;
    v_at := clock_timestamp();
    if not zooget_private.inventory_cycle_count_lot_eligible(v_lot, v_catalog, v_at) then raise exception 'lot_not_eligible'; end if;
    if v_count.approval_block_reason is not null then raise exception '%', v_count.approval_block_reason; end if;
    perform zooget_private.lock_inventory_cycle_count_reservations(p_hub_slug, v_lot.product_id, v_at);
    v_at := clock_timestamp();
    if not zooget_private.inventory_cycle_count_lot_eligible(v_lot, v_catalog, v_at) then raise exception 'lot_not_eligible'; end if;
    select * into strict v_activity from zooget_private.inventory_cycle_count_activity(
      p_hub_slug, v_lot.product_id, v_lot.lot_id, v_at);
    if not v_activity.allocations_verified then raise exception 'cycle_count_unverified_allocations'; end if;
    if v_activity.open_discrepancy then raise exception 'cycle_count_open_discrepancy'; end if;
    if v_count.target_units < v_activity.reserved_units then raise exception 'cycle_count_reserved_stock'; end if;
    if (v_activity.allocation_fingerprint, v_activity.reservation_fingerprint)
      is distinct from (v_count.allocation_fingerprint, v_count.reservation_fingerprint) then
      raise exception 'stale_cycle_count';
    end if;
    if (v_count.target_units < v_catalog.available_units) is not true then
      raise exception 'cycle_count_not_adjustable';
    end if;

    update zooget_private.hub_catalog c set available_units = v_count.target_units::integer
    where c.hub_slug = p_hub_slug and c.product_id = v_lot.product_id
    returning c.admin_revision into strict v_new_revision;
    update zooget_private.inventory_cycle_counts c set approved_at = v_at, approved_by = v_actor,
      approval_reference = v_reference, approval_request_id = p_request_id,
      approved_units = v_count.target_units::integer, resulting_catalog_revision = v_new_revision
    where c.count_id = v_count.count_id;
  end if;
  return query select s.* from zooget_private.inventory_cycle_count_summary s where s.count_id = v_count.count_id;
end;
$$;

revoke all on zooget_private.inventory_cycle_count_summary from public, anon, authenticated, service_role;
revoke all on function zooget_private.require_inventory_cycle_count_staff(text, boolean),
  zooget_private.inventory_cycle_count_activity(text, uuid, uuid, timestamptz),
  zooget_private.lock_inventory_cycle_count_reservations(text, uuid, timestamptz),
  zooget_private.inventory_cycle_count_lot_eligible(zooget_private.inventory_lots, zooget_private.hub_catalog, timestamptz),
  public.hub_inventory_cycle_count_lots_v1(text, text), public.inventory_cycle_count_lot_v1(text, uuid),
  public.hub_inventory_cycle_counts_v1(text, uuid),
  public.report_inventory_cycle_count_v1(text, uuid, uuid, text, integer, text, text, uuid),
  public.approve_inventory_cycle_count_v1(text, uuid, uuid, text, uuid) from public, anon, authenticated, service_role;
grant execute on function public.hub_inventory_cycle_count_lots_v1(text, text),
  public.inventory_cycle_count_lot_v1(text, uuid), public.hub_inventory_cycle_counts_v1(text, uuid),
  public.report_inventory_cycle_count_v1(text, uuid, uuid, text, integer, text, text, uuid),
  public.approve_inventory_cycle_count_v1(text, uuid, uuid, text, uuid) to authenticated;
