-- Lot-managed staging SKUs use a single physically segregated batch at a time.
create table zooget_private.inventory_lots (
  lot_id uuid primary key default gen_random_uuid(),
  hub_slug text not null,
  product_id uuid not null,
  lot_code text not null check (lot_code ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,39}$'),
  supplier text not null check (char_length(supplier) between 1 and 120 and supplier !~ '[[:cntrl:]]'),
  received_units integer not null check (received_units > 0),
  received_at timestamptz not null default clock_timestamp(),
  received_by uuid not null,
  retired_at timestamptz,
  foreign key (hub_slug, product_id) references zooget_private.hub_catalog (hub_slug, product_id),
  unique (hub_slug, product_id, lot_code),
  unique (lot_id, product_id),
  check (retired_at is null or retired_at >= received_at)
);

create unique index inventory_lots_one_active_idx
  on zooget_private.inventory_lots (hub_slug, product_id) where retired_at is null;

create table zooget_private.order_inventory_lots (
  order_id uuid not null references zooget_private.checkout_orders (id),
  product_id uuid not null,
  lot_id uuid not null,
  quantity integer not null check (quantity between 1 and 99),
  picked_at timestamptz,
  picked_by uuid,
  primary key (order_id, product_id),
  foreign key (lot_id, product_id) references zooget_private.inventory_lots (lot_id, product_id),
  check ((picked_at is null) = (picked_by is null))
);

create index order_inventory_lots_lot_idx
  on zooget_private.order_inventory_lots (lot_id, order_id);

create table zooget_private.product_recalls (
  recall_id uuid primary key default gen_random_uuid(),
  lot_id uuid not null unique references zooget_private.inventory_lots (lot_id),
  reason text not null check (char_length(reason) between 3 and 240 and reason !~ '[[:cntrl:]]'),
  opened_at timestamptz not null default clock_timestamp(),
  opened_by uuid not null,
  quarantined_units integer not null check (quarantined_units >= 0)
);

alter table zooget_private.inventory_lots enable row level security;
alter table zooget_private.order_inventory_lots enable row level security;
alter table zooget_private.product_recalls enable row level security;
revoke all on zooget_private.inventory_lots, zooget_private.order_inventory_lots,
  zooget_private.product_recalls from public, anon, authenticated, service_role;

create view zooget_private.recall_lot_summary as
  select l.lot_id, l.hub_slug, l.product_id, p.name_en as product_name, l.lot_code, l.supplier,
    l.received_units, l.received_at, l.retired_at is null as active,
    p.enabled and c.enabled and l.retired_at is null as storefront_enabled,
    case when l.retired_at is null then c.available_units else 0 end as available_units,
    r.recall_id, r.reason as recall_reason, r.opened_at as recalled_at, r.quarantined_units
  from zooget_private.inventory_lots l
  join zooget_private.hub_catalog c using (hub_slug, product_id)
  join zooget_private.products p on p.id = l.product_id
  left join zooget_private.product_recalls r using (lot_id);

revoke all on zooget_private.recall_lot_summary from public, anon, authenticated, service_role;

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
  if public.admin_hub_access_v1(p_hub_slug) is not true then
    raise exception 'forbidden';
  end if;

  return query select s.lot_id, s.product_id, s.product_name, s.lot_code, s.supplier,
    s.received_units, s.received_at, s.active, s.storefront_enabled, s.available_units,
    s.recall_id, s.recall_reason, s.recalled_at, s.quarantined_units
  from zooget_private.recall_lot_summary s
  where s.hub_slug = p_hub_slug
  order by s.recall_id is not null desc, s.active desc, s.received_at desc, s.lot_id desc
  limit 50;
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
declare
  v_code text := btrim(p_lot_code);
  v_supplier text := btrim(p_supplier);
  v_catalog zooget_private.hub_catalog%rowtype;
  v_lot zooget_private.inventory_lots%rowtype;
  v_now timestamptz;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);
  if p_product_id is null or (v_code ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,39}$') is not true
    or (char_length(v_supplier) between 1 and 120 and v_supplier !~ '[[:cntrl:]]') is not true
    or (p_units > 0) is not true then
    raise exception 'invalid_request';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Lot receipt requires READ COMMITTED isolation';
  end if;

  select c.* into v_catalog from zooget_private.hub_catalog c
  where c.hub_slug = p_hub_slug and c.product_id = p_product_id for update;
  if not found then
    raise exception 'lot_not_eligible';
  end if;

  select l.* into v_lot from zooget_private.inventory_lots l
  where l.hub_slug = p_hub_slug and l.product_id = p_product_id and l.lot_code = v_code;
  if found then
    if v_lot.supplier <> v_supplier or v_lot.received_units <> p_units then
      raise exception 'request_conflict';
    end if;
  else
    if exists (
      select 1 from zooget_private.product_recalls r
      join zooget_private.inventory_lots l using (lot_id)
      where l.hub_slug = p_hub_slug and l.product_id = p_product_id
    ) then
      raise exception 'product_recall_hold';
    end if;

    v_now := clock_timestamp();
    if v_catalog.enabled or v_catalog.available_units <> 0
      or not exists (select 1 from zooget_private.products p where p.id = p_product_id and p.enabled)
      or zooget_private.reserved_units(p_hub_slug, p_product_id, v_now) > 0
      or exists (
        select 1 from zooget_private.checkout_orders o
        where o.hub_slug = p_hub_slug and o.status not in ('delivered', 'cancelled')
          and o.items @> jsonb_build_array(jsonb_build_object('product_id', p_product_id))
      ) then
      raise exception 'lot_not_eligible';
    end if;

    update zooget_private.inventory_lots l set retired_at = v_now
    where l.hub_slug = p_hub_slug and l.product_id = p_product_id and l.retired_at is null;
    insert into zooget_private.inventory_lots
      (hub_slug, product_id, lot_code, supplier, received_units, received_at, received_by)
    values (p_hub_slug, p_product_id, v_code, v_supplier, p_units, v_now, auth.uid())
    returning * into v_lot;

    update zooget_private.hub_catalog c set enabled = true, available_units = p_units
    where c.hub_slug = p_hub_slug and c.product_id = p_product_id;
  end if;

  return query select s.lot_id, s.product_id, s.product_name, s.lot_code, s.supplier,
    s.received_units, s.received_at, s.active, s.storefront_enabled, s.available_units,
    s.recall_id, s.recall_reason, s.recalled_at, s.quarantined_units
  from zooget_private.recall_lot_summary s where s.lot_id = v_lot.lot_id;
end;
$$;

create function public.start_product_recall_v1(p_lot_id uuid, p_reason text)
returns table (lot_id uuid, product_id uuid, product_name text, lot_code text, supplier text,
  received_units integer, received_at timestamptz, active boolean, storefront_enabled boolean,
  available_units integer, recall_id uuid, recall_reason text, recalled_at timestamptz, quarantined_units integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
  v_reason text := btrim(p_reason);
  v_product_id uuid;
  v_stock integer;
  v_case zooget_private.product_recalls%rowtype;
begin
  perform zooget_private.lock_admin_membership(v_hub);
  if p_lot_id is null or (char_length(v_reason) between 3 and 240 and v_reason !~ '[[:cntrl:]]') is not true then
    raise exception 'invalid_request';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Recall requires READ COMMITTED isolation';
  end if;

  -- Serialize with lot receipt and checkout without locking order rows.
  select l.product_id, c.available_units into v_product_id, v_stock
  from zooget_private.inventory_lots l
  join zooget_private.hub_catalog c using (hub_slug, product_id)
  where l.lot_id = p_lot_id and l.hub_slug = v_hub for update of c;
  if not found then
    raise exception 'forbidden';
  end if;

  select r.* into v_case from zooget_private.product_recalls r where r.lot_id = p_lot_id;
  if found then
    if v_case.reason <> v_reason then
      raise exception 'request_conflict';
    end if;
  else
    insert into zooget_private.product_recalls (lot_id, reason, opened_by, quarantined_units)
    select l.lot_id, v_reason, auth.uid(), case when l.retired_at is null then v_stock else 0 end
    from zooget_private.inventory_lots l where l.lot_id = p_lot_id;
    -- Keep the physical count as evidence. Disabling the SKU quarantines it from sale.
    update zooget_private.hub_catalog c set enabled = false
    where c.hub_slug = v_hub and c.product_id = v_product_id;
  end if;

  return query select s.lot_id, s.product_id, s.product_name, s.lot_code, s.supplier,
    s.received_units, s.received_at, s.active, s.storefront_enabled, s.available_units,
    s.recall_id, s.recall_reason, s.recalled_at, s.quarantined_units
  from zooget_private.recall_lot_summary s where s.lot_id = p_lot_id;
end;
$$;

create function public.hub_recall_orders_v1(p_recall_id uuid, p_offset integer default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
  v_lot zooget_private.inventory_lots%rowtype;
  v_orders jsonb;
  v_total bigint;
  v_unverified bigint;
begin
  if public.admin_hub_access_v1(v_hub) is not true then
    raise exception 'forbidden';
  end if;
  if p_recall_id is null or (p_offset >= 0) is not true then
    raise exception 'invalid_request';
  end if;
  select l.* into v_lot from zooget_private.product_recalls r
  join zooget_private.inventory_lots l using (lot_id)
  where r.recall_id = p_recall_id and l.hub_slug = v_hub;
  if not found then
    raise exception 'forbidden';
  end if;

  select count(*) into v_total from zooget_private.order_inventory_lots t where t.lot_id = v_lot.lot_id;

  select coalesce(jsonb_agg(to_jsonb(b) order by b.order_id), '[]'::jsonb) into v_orders
  from (
    select t.order_id, o.status, t.quantity, t.picked_at is not null as pick_verified
    from zooget_private.order_inventory_lots t
    join zooget_private.checkout_orders o on o.id = t.order_id
    where t.lot_id = v_lot.lot_id
    order by t.order_id offset p_offset limit 25
  ) b;

  select count(*) into v_unverified from zooget_private.checkout_orders o
  where o.hub_slug = v_hub and o.status <> 'cancelled'
    and o.items @> jsonb_build_array(jsonb_build_object('product_id', v_lot.product_id))
    and not exists (
      select 1 from zooget_private.order_inventory_lots t
      where t.order_id = o.id and t.product_id = v_lot.product_id
    );

  return jsonb_build_object('orders', v_orders, 'total_count', v_total, 'unverified_count', v_unverified);
end;
$$;

create function zooget_private.capture_order_lots()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- Canonical checkout still holds its catalog locks when it inserts the accepted order.
  insert into zooget_private.order_inventory_lots (order_id, product_id, lot_id, quantity)
  select new.id, i.product_id, l.lot_id, i.quantity
  from jsonb_to_recordset(new.items) as i(product_id uuid, quantity integer)
  join zooget_private.inventory_lots l on l.hub_slug = new.hub_slug and l.product_id = i.product_id
    and l.retired_at is null;
  return new;
end;
$$;

create trigger capture_order_lots after insert on zooget_private.checkout_orders
  for each row execute function zooget_private.capture_order_lots();

create function zooget_private.guard_lot_fulfillment()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- Fulfillment already holds the order row. Recall never takes an order lock.
  perform 1 from zooget_private.order_inventory_lots t
  join zooget_private.hub_catalog c on c.product_id = t.product_id and c.hub_slug = old.hub_slug
  where t.order_id = old.id order by c.product_id for share of c;
  if exists (
    select 1 from zooget_private.order_inventory_lots t
    join zooget_private.product_recalls r using (lot_id)
    where t.order_id = old.id
  ) then
    raise exception 'product_recall_hold';
  end if;

  if new.status = 'packed' and old.status = 'picking' and exists (
    select 1 from zooget_private.order_inventory_lots t where t.order_id = old.id and t.picked_at is null
  ) then
    raise exception 'lot_confirmation_required';
  end if;
  return new;
end;
$$;

create trigger guard_lot_fulfillment before update of status, rider_id on zooget_private.checkout_orders
  for each row when (
    new.status <> 'cancelled' and (old.status is distinct from new.status or old.rider_id is distinct from new.rider_id)
  ) execute function zooget_private.guard_lot_fulfillment();

create function public.confirm_picked_lot_v1(p_order_id uuid, p_product_id uuid, p_lot_code text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_code text := btrim(p_lot_code);
  v_status text;
  v_hub text;
  v_expected_code text;
  v_picked_at timestamptz;
begin
  if v_actor is null then
    raise exception 'forbidden';
  end if;
  if p_order_id is null or p_product_id is null or (v_code ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,39}$') is not true then
    raise exception 'invalid_request';
  end if;

  select o.status, o.hub_slug into v_status, v_hub from zooget_private.checkout_orders o
  join zooget_private.hub_staff_memberships m on m.hub_slug = o.hub_slug and m.user_id = v_actor
    and m.role = 'picker' and m.active
  where o.id = p_order_id and o.hub_slug = 'ramanathapuram-city-center'
  for update of o for share of m;
  if not found then
    raise exception 'forbidden';
  end if;

  select l.lot_code, t.picked_at into v_expected_code, v_picked_at
  from zooget_private.order_inventory_lots t
  join zooget_private.inventory_lots l using (lot_id, product_id)
  where t.order_id = p_order_id and t.product_id = p_product_id;
  if not found then
    raise exception 'invalid_request';
  end if;
  if v_code <> v_expected_code then
    raise exception 'lot_mismatch';
  end if;
  if v_picked_at is not null then
    return true;
  end if;
  if v_status <> 'picking' then
    raise exception 'stale_transition';
  end if;

  perform 1 from zooget_private.order_inventory_lots t
  join zooget_private.hub_catalog c on c.product_id = t.product_id and c.hub_slug = v_hub
  where t.order_id = p_order_id order by c.product_id for share of c;
  if exists (
    select 1 from zooget_private.order_inventory_lots t
    join zooget_private.product_recalls r using (lot_id) where t.order_id = p_order_id
  ) then
    raise exception 'product_recall_hold';
  end if;

  update zooget_private.order_inventory_lots t set picked_at = clock_timestamp(), picked_by = v_actor
  where t.order_id = p_order_id and t.product_id = p_product_id;
  return true;
end;
$$;

-- Keep the existing catalog validations, but serialize managed SKU edits with receipt and recall.
alter function public.admin_save_product_v1(text, jsonb) set schema zooget_private;
revoke all on function zooget_private.admin_save_product_v1(text, jsonb)
  from public, anon, authenticated, service_role;

create function public.admin_save_product_v1(p_hub_slug text, p_product jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_catalog zooget_private.hub_catalog%rowtype;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);
  if (p_product->>'id' ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$') is true then
    select c.* into v_catalog from zooget_private.hub_catalog c
    where c.hub_slug = p_hub_slug and c.product_id = (p_product->>'id')::uuid for update;
    if found and exists (
      select 1 from zooget_private.inventory_lots l
      where l.hub_slug = p_hub_slug and l.product_id = v_catalog.product_id
    ) then
      if jsonb_typeof(p_product->'available_units') = 'number'
        and (p_product->>'available_units')::numeric <> v_catalog.available_units then
        raise exception 'lot_not_eligible';
      end if;
      if not v_catalog.enabled and p_product->'enabled' = 'true'::jsonb then
        if exists (
          select 1 from zooget_private.inventory_lots l join zooget_private.product_recalls r using (lot_id)
          where l.hub_slug = p_hub_slug and l.product_id = v_catalog.product_id
        ) then
          raise exception 'product_recall_hold';
        end if;
        raise exception 'lot_not_eligible';
      end if;
    end if;
  end if;
  return zooget_private.admin_save_product_v1(p_hub_slug, p_product);
end;
$$;

-- Reuse the existing reservation-expired error for a buyer whose pending basket is recalled.
create function zooget_private.require_checkout_recall_clear(p_reservation_id uuid, p_hub_slug text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if not exists (
    select 1 from zooget_private.checkout_reservation_items i
    join zooget_private.inventory_lots l on l.hub_slug = p_hub_slug and l.product_id = i.product_id
    where i.reservation_id = p_reservation_id
  ) then
    return;
  end if;

  -- Sandbox prepare and capture share a transaction. Lock the full basket in capture's order.
  perform 1 from zooget_private.checkout_reservation_items i
  join zooget_private.hub_catalog c on c.product_id = i.product_id and c.hub_slug = p_hub_slug
  where i.reservation_id = p_reservation_id
  order by c.product_id for update of c;
  if exists (
    select 1 from zooget_private.checkout_reservation_items i
    join zooget_private.inventory_lots l on l.hub_slug = p_hub_slug and l.product_id = i.product_id
    join zooget_private.product_recalls r using (lot_id)
    where i.reservation_id = p_reservation_id
  ) then
    raise exception 'reservation_expired';
  end if;
end;
$$;

revoke all on function zooget_private.capture_order_lots(), zooget_private.guard_lot_fulfillment(),
  zooget_private.require_checkout_recall_clear(uuid, text) from public, anon, authenticated, service_role;

revoke all on function public.hub_recall_lots_v1(text), public.hub_recall_orders_v1(uuid, integer),
  public.receive_inventory_lot_v1(text, uuid, text, text, integer), public.start_product_recall_v1(uuid, text),
  public.confirm_picked_lot_v1(uuid, uuid, text), public.admin_save_product_v1(text, jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.hub_recall_lots_v1(text), public.hub_recall_orders_v1(uuid, integer),
  public.receive_inventory_lot_v1(text, uuid, text, text, integer), public.start_product_recall_v1(uuid, text),
  public.confirm_picked_lot_v1(uuid, uuid, text), public.admin_save_product_v1(text, jsonb) to authenticated;

create or replace function public.prepare_checkout_payment_v1(p_user_id uuid, p_reservation_id uuid)
returns table (
  reservation_id uuid, receipt text, amount_paise bigint, provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_status text;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));

  select r.* into v_reservation
  from zooget_private.checkout_reservations as r
  where r.id = p_reservation_id and r.user_id = p_user_id
  for update;

  if not found then
    return;
  end if;

  select p.status into v_status from zooget_private.checkout_payment_result(p_reservation_id) as p;

  if (v_status is null or v_status = 'pending')
    and (v_reservation.released_at is not null or v_reservation.expires_at <= clock_timestamp()) then
    raise exception 'reservation_expired';
  end if;

  if v_status is null or v_status = 'pending' then
    perform zooget_private.require_checkout_recall_clear(p_reservation_id, v_reservation.hub_slug);
  end if;

  if v_status is null then
    if v_reservation.subtotal_paise < 100 then
      raise exception 'payment_amount_below_minimum';
    end if;

    insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise)
    values (p_reservation_id, 'ZG-' || replace(p_reservation_id::text, '-', ''), v_reservation.subtotal_paise);
  end if;

  return query select * from zooget_private.checkout_payment_result(p_reservation_id);
end;
$$;

create or replace function public.record_checkout_capture_v1(
  p_provider_order_id text, p_provider_payment_id text, p_amount_paise bigint, p_currency text
)
returns table (
  reservation_id uuid, receipt text, amount_paise bigint, provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reservation_id uuid;
  v_user_id uuid;
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_payment zooget_private.checkout_payments%rowtype;
  v_capture zooget_private.checkout_captures%rowtype;
  v_order_id uuid;
  v_locked_count integer;
  v_enough_stock boolean;
  v_now timestamptz;
begin
  -- Use a fresh snapshot after waiting on reservation and stock locks.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Checkout capture requires READ COMMITTED isolation';
  end if;

  if (p_provider_order_id ~ '^[A-Za-z0-9_-]{1,100}$') is not true
    or (p_provider_payment_id ~ '^[A-Za-z0-9_-]{1,100}$') is not true then
    raise exception 'invalid_provider_id';
  end if;

  select p.reservation_id, r.user_id into v_reservation_id, v_user_id
  from zooget_private.checkout_payments as p
  left join zooget_private.checkout_reservations as r on r.id = p.reservation_id
  where p.provider_order_id = p_provider_order_id;

  if not found then
    return;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 912610));

  select r.* into v_reservation from zooget_private.checkout_reservations as r
  where r.id = v_reservation_id
  for update;

  select p.* into strict v_payment from zooget_private.checkout_payments as p
  where p.reservation_id = v_reservation_id
  for update;

  if p_amount_paise is distinct from v_payment.amount_paise or p_currency is distinct from v_payment.currency then
    raise exception 'payment_mismatch';
  end if;

  -- An accepted capture needs a refund unless the same transaction can create its order.
  insert into zooget_private.checkout_captures (
    provider_payment_id, reservation_id, amount_paise, currency, disposition
  ) values (p_provider_payment_id, v_reservation_id, p_amount_paise, p_currency, 'refund_required')
  on conflict (provider_payment_id) do nothing
  returning * into v_capture;

  if not found then
    select c.* into strict v_capture from zooget_private.checkout_captures as c
    where c.provider_payment_id = p_provider_payment_id;

    if v_capture.reservation_id <> v_reservation_id then
      raise exception 'payment_conflict';
    end if;

    if v_capture.disposition = 'confirmed' then
      select o.id into strict v_order_id from zooget_private.checkout_orders as o
      where o.reservation_id = v_reservation_id;
    end if;

    return query select v_reservation_id, v_payment.receipt, v_payment.amount_paise,
      v_payment.provider_order_id, v_capture.disposition, v_order_id;
    return;
  end if;

  v_now := clock_timestamp();
  if v_reservation.id is not null and v_reservation.released_at is null and v_reservation.expires_at > v_now then
    perform c.product_id
    from zooget_private.checkout_reservation_items as i
    join zooget_private.hub_catalog as c on c.product_id = i.product_id and c.hub_slug = v_reservation.hub_slug
    join zooget_private.products as p on p.id = i.product_id
    where i.reservation_id = v_reservation_id and c.enabled and p.enabled
      and (
        (v_payment.razorpay_test and p_provider_order_id ~ '^order_[A-Za-z0-9]{1,64}$'
          and p_provider_payment_id ~ '^pay_[A-Za-z0-9]{1,64}$')
        or (p_provider_order_id = 'sandbox_order_' || replace(v_reservation_id::text, '-', '')
          and p_provider_payment_id = 'sandbox_payment_' || replace(v_reservation_id::text, '-', ''))
        or not exists (
          select 1 from zooget_private.inventory_lots l
          where l.hub_slug = c.hub_slug and l.product_id = c.product_id
        )
      )
    order by c.product_id
    for update of c for share of p;

    get diagnostics v_locked_count = row_count;
    v_now := clock_timestamp();

    if v_locked_count = jsonb_array_length(v_reservation.items) and v_reservation.expires_at > v_now then
      select bool_and(c.available_units >= i.quantity) into v_enough_stock
      from zooget_private.checkout_reservation_items as i
      join zooget_private.hub_catalog as c on c.product_id = i.product_id and c.hub_slug = v_reservation.hub_slug
      where i.reservation_id = v_reservation_id;

      if v_enough_stock then
        update zooget_private.hub_catalog as c
        set available_units = c.available_units - i.quantity
        from zooget_private.checkout_reservation_items as i
        where i.reservation_id = v_reservation_id and c.hub_slug = v_reservation.hub_slug and c.product_id = i.product_id;

        insert into zooget_private.checkout_orders (reservation_id, hub_slug, subtotal_paise, items, created_at)
        values (v_reservation_id, v_reservation.hub_slug, v_payment.amount_paise, v_reservation.items, v_now)
        returning id into v_order_id;

        update zooget_private.checkout_captures as c set disposition = 'confirmed'
        where c.provider_payment_id = p_provider_payment_id returning * into v_capture;
      end if;
    end if;

    if v_reservation.expires_at > v_now then
      update zooget_private.checkout_reservations as r set released_at = v_now
      where r.id = v_reservation_id;
    end if;
  end if;

  return query select v_reservation_id, v_payment.receipt, v_payment.amount_paise,
    v_payment.provider_order_id, v_capture.disposition, v_order_id;
end;
$$;

create or replace function public.resolve_stock_discrepancy_v1(p_case_id uuid)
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
