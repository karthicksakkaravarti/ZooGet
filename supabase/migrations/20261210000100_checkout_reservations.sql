alter table zooget_private.hubs add column checkout_enabled boolean not null default false;

create table zooget_private.checkout_reservations (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  hub_slug text not null references zooget_private.hubs (slug),
  request_id uuid not null,
  latitude double precision not null,
  longitude double precision not null,
  subtotal_paise bigint not null check (subtotal_paise > 0),
  items jsonb not null,
  created_at timestamptz not null,
  expires_at timestamptz not null,
  released_at timestamptz,
  unique (user_id, request_id),
  check (expires_at > created_at)
);

create index checkout_unreleased_by_user_idx
  on zooget_private.checkout_reservations (user_id, expires_at) where released_at is null;

create table zooget_private.checkout_reservation_items (
  reservation_id uuid not null references zooget_private.checkout_reservations (id) on delete cascade,
  product_id uuid not null references zooget_private.products (id),
  quantity integer not null check (quantity between 1 and 99),
  primary key (reservation_id, product_id)
);

create index checkout_reservation_items_product_idx
  on zooget_private.checkout_reservation_items (product_id, reservation_id) include (quantity);

alter table zooget_private.checkout_reservations enable row level security;
alter table zooget_private.checkout_reservation_items enable row level security;
revoke all on zooget_private.checkout_reservations, zooget_private.checkout_reservation_items
  from public, anon, authenticated;

create function zooget_private.reserved_units(p_hub_slug text, p_product_id uuid, p_at timestamptz)
returns bigint
language sql
stable
set search_path = ''
as $$
  select coalesce(sum(i.quantity), 0)
  from zooget_private.checkout_reservation_items as i
  join zooget_private.checkout_reservations as r on r.id = i.reservation_id
  where i.product_id = p_product_id
    and r.hub_slug = p_hub_slug
    and r.released_at is null
    and r.expires_at > p_at;
$$;

revoke all on function zooget_private.reserved_units(text, uuid, timestamptz)
  from public, anon, authenticated;

create or replace function public.storefront_catalog_v1(p_hub_slug text)
returns table (
  id text,
  slug text,
  name_en text,
  name_ta text,
  pack_size text,
  price_paise integer,
  category text
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id::text, p.slug, p.name_en, p.name_ta, p.pack_size, c.price_paise, p.category
  from zooget_private.hub_catalog as c
  join zooget_private.products as p on p.id = c.product_id
  join zooget_private.hubs as h on h.slug = c.hub_slug
  where h.slug = p_hub_slug
    and h.enabled
    and p.enabled
    and c.enabled
    and c.available_units > zooget_private.reserved_units(h.slug, p.id, statement_timestamp())
  order by p.name_en, p.id;
$$;

create function public.reserve_checkout_v1(
  p_latitude double precision,
  p_longitude double precision,
  p_items jsonb,
  p_request_id uuid
)
returns table (reservation_id uuid, expires_at timestamptz, subtotal_paise bigint, items jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub_slug constant text := 'ramanathapuram-city-center';
  v_user_id uuid := auth.uid();
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_basket jsonb;
  v_recorded_basket jsonb;
  v_item_count integer;
  v_distinct_count integer;
  v_locked_count integer;
  v_now timestamptz;
  v_in_stock boolean;
  v_subtotal bigint;
  v_items jsonb;
begin
  if v_user_id is null then
    raise insufficient_privilege using message = 'Authentication required';
  end if;

  -- After waiting on stock locks, the stock query must see holds committed by other sessions.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Checkout requires READ COMMITTED isolation';
  end if;

  if p_request_id is null or jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'invalid_basket';
  end if;

  v_item_count := jsonb_array_length(p_items);
  if v_item_count not between 1 and 50 or exists (
    select 1
    from jsonb_array_elements(p_items) as item(value)
    where jsonb_typeof(item.value) is distinct from 'object'
      or jsonb_typeof(item.value->'product_id') is distinct from 'string'
      or item.value->>'product_id' !~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or case when jsonb_typeof(item.value->'quantity') = 'number' then
        (item.value->>'quantity')::numeric not between 1 and 99
        or mod((item.value->>'quantity')::numeric, 1) <> 0
      else true end
  ) then
    raise exception 'invalid_basket';
  end if;

  select jsonb_agg(jsonb_build_object('product_id', item.product_id, 'quantity', item.quantity::integer)
    order by item.product_id), count(distinct item.product_id)
  into v_basket, v_distinct_count
  from jsonb_to_recordset(p_items) as item(product_id uuid, quantity numeric);

  if v_distinct_count <> v_item_count then
    raise exception 'invalid_basket';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 912610));

  select r.* into v_reservation
  from zooget_private.checkout_reservations as r
  where r.user_id = v_user_id and r.request_id = p_request_id;

  if found then
    select jsonb_agg(jsonb_build_object('product_id', i.product_id, 'quantity', i.quantity)
      order by i.product_id)
    into v_recorded_basket
    from zooget_private.checkout_reservation_items as i
    where i.reservation_id = v_reservation.id;

    if v_recorded_basket is distinct from v_basket
      or v_reservation.latitude is distinct from p_latitude
      or v_reservation.longitude is distinct from p_longitude then
      raise exception 'request_conflict';
    end if;

    if v_reservation.released_at is not null or v_reservation.expires_at <= clock_timestamp() then
      raise exception 'reservation_expired';
    end if;

    return query select v_reservation.id, v_reservation.expires_at, v_reservation.subtotal_paise, v_reservation.items;
    return;
  end if;

  perform 1 from zooget_private.hubs as h
  where h.slug = v_hub_slug and h.enabled and h.checkout_enabled
  for share;

  if not found then
    raise exception 'checkout_closed';
  end if;

  if (p_latitude between -90 and 90 and p_longitude between -180 and 180) is not true then
    raise exception 'outside_zone';
  end if;

  perform 1
  from zooget_private.service_zones as z
  where z.hub_slug = v_hub_slug and z.enabled
    and extensions.st_covers(z.area, extensions.st_setsrid(extensions.st_makepoint(p_longitude, p_latitude), 4326))
  order by z.id
  limit 1
  for share;

  if not found then
    raise exception 'outside_zone';
  end if;

  if exists (
    select 1 from zooget_private.checkout_reservations as r
    where r.user_id = v_user_id and r.released_at is null and r.expires_at > clock_timestamp()
  ) then
    raise exception 'hold_exists';
  end if;

  perform c.product_id
  from jsonb_to_recordset(v_basket) as item(product_id uuid, quantity integer)
  join zooget_private.hub_catalog as c on c.product_id = item.product_id
  join zooget_private.products as p on p.id = c.product_id
  where c.hub_slug = v_hub_slug and c.enabled and p.enabled
  order by c.product_id
  for update of c for share of p;

  get diagnostics v_locked_count = row_count;
  if v_locked_count <> v_item_count then
    raise exception 'stock_unavailable';
  end if;

  v_now := clock_timestamp();
  select bool_and(c.available_units - zooget_private.reserved_units(v_hub_slug, p.id, v_now) >= item.quantity),
    sum(c.price_paise::bigint * item.quantity),
    jsonb_agg(jsonb_build_object(
      'product_id', p.id, 'name_en', p.name_en, 'name_ta', p.name_ta,
      'quantity', item.quantity, 'unit_price_paise', c.price_paise
    ) order by p.id)
  into v_in_stock, v_subtotal, v_items
  from jsonb_to_recordset(v_basket) as item(product_id uuid, quantity integer)
  join zooget_private.hub_catalog as c on c.product_id = item.product_id and c.hub_slug = v_hub_slug
  join zooget_private.products as p on p.id = c.product_id;

  if not v_in_stock then
    raise exception 'stock_unavailable';
  end if;

  insert into zooget_private.checkout_reservations (
    user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at
  ) values (
    v_user_id, v_hub_slug, p_request_id, p_latitude, p_longitude, v_subtotal, v_items, v_now, v_now + interval '10 minutes'
  ) returning * into v_reservation;

  insert into zooget_private.checkout_reservation_items (reservation_id, product_id, quantity)
  select v_reservation.id, item.product_id, item.quantity
  from jsonb_to_recordset(v_basket) as item(product_id uuid, quantity integer);

  return query select v_reservation.id, v_reservation.expires_at, v_reservation.subtotal_paise, v_reservation.items;
end;
$$;

create function public.release_checkout_v1(p_reservation_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_released_at timestamptz;
  v_expires_at timestamptz;
  v_now timestamptz;
begin
  if v_user_id is null or p_reservation_id is null then
    return false;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 912610));

  select r.released_at, r.expires_at into v_released_at, v_expires_at
  from zooget_private.checkout_reservations as r
  where r.id = p_reservation_id and r.user_id = v_user_id
  for update;

  if not found then
    return false;
  end if;

  if v_released_at is not null then
    return true;
  end if;

  v_now := clock_timestamp();
  if v_expires_at <= v_now then
    return false;
  end if;

  update zooget_private.checkout_reservations as r
  set released_at = v_now
  where r.id = p_reservation_id;

  return true;
end;
$$;

revoke all on function public.reserve_checkout_v1(double precision, double precision, jsonb, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.release_checkout_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.reserve_checkout_v1(double precision, double precision, jsonb, uuid) to authenticated;
grant execute on function public.release_checkout_v1(uuid) to authenticated;
