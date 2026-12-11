alter table zooget_private.hub_staff_memberships
  drop constraint hub_staff_memberships_role_check,
  add constraint hub_staff_memberships_role_check check (role in ('admin', 'picker', 'dispatcher', 'rider'));

-- Admin revisions change on every write, including a sale or change made outside the portal.
alter table zooget_private.products add column admin_revision uuid not null default gen_random_uuid();
alter table zooget_private.hub_catalog add column admin_revision uuid not null default gen_random_uuid();
alter table zooget_private.hubs add column admin_revision uuid not null default gen_random_uuid();
alter table zooget_private.service_zones
  add column admin_revision uuid not null default gen_random_uuid(),
  add column admin_managed boolean not null default false;

create unique index one_admin_zone_per_hub on zooget_private.service_zones (hub_slug) where admin_managed;

create function zooget_private.refresh_admin_revision()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.admin_revision := gen_random_uuid();
  return new;
end;
$$;

create trigger refresh_admin_revision before update on zooget_private.products
  for each row execute function zooget_private.refresh_admin_revision();
create trigger refresh_admin_revision before update on zooget_private.hub_catalog
  for each row execute function zooget_private.refresh_admin_revision();
create trigger refresh_admin_revision before update on zooget_private.hubs
  for each row execute function zooget_private.refresh_admin_revision();
create trigger refresh_admin_revision before update on zooget_private.service_zones
  for each row execute function zooget_private.refresh_admin_revision();

create function public.admin_hub_access_v1(p_hub_slug text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_hub_slug is not distinct from 'ramanathapuram-city-center' and exists (
    select 1 from zooget_private.hub_staff_memberships as m
    where m.hub_slug = p_hub_slug and m.user_id = auth.uid() and m.role = 'admin' and m.active
  );
$$;

-- Hold the membership through a write so a concurrent role revocation and the write are ordered.
create function zooget_private.lock_admin_membership(p_hub_slug text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_hub_slug is distinct from 'ramanathapuram-city-center' then
    raise exception 'forbidden';
  end if;
  perform 1 from zooget_private.hub_staff_memberships as m
  where m.hub_slug = p_hub_slug and m.user_id = auth.uid() and m.role = 'admin' and m.active
  for share;
  if not found then
    raise exception 'forbidden';
  end if;
end;
$$;

create function zooget_private.admin_catalog_rows(p_hub_slug text, p_product_id uuid default null)
returns table (product_id uuid, product_name text, row_data jsonb)
language sql
stable
set search_path = ''
as $$
  select p.id, p.name_en, jsonb_build_object(
    'id', p.id,
    'slug', p.slug,
    'name_en', p.name_en,
    'name_ta', p.name_ta,
    'pack_size', p.pack_size,
    'category', p.category,
    'price_paise', c.price_paise,
    'available_units', c.available_units,
    'enabled', p.enabled and c.enabled,
    'revision', p.admin_revision::text || '.' || c.admin_revision::text
  )
  from zooget_private.hub_catalog as c
  join zooget_private.products as p on p.id = c.product_id
  where c.hub_slug = p_hub_slug and (p_product_id is null or c.product_id = p_product_id);
$$;

create function public.admin_catalog_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.admin_hub_access_v1(p_hub_slug) then
    raise exception 'forbidden';
  end if;
  return (select coalesce(jsonb_agg(r.row_data order by r.product_name, r.product_id), '[]'::jsonb)
    from zooget_private.admin_catalog_rows(p_hub_slug) as r);
end;
$$;

create function public.admin_save_product_v1(p_hub_slug text, p_product jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product_id uuid;
  v_slug text := p_product->>'slug';
  v_name_en text := btrim(p_product->>'name_en');
  v_name_ta text := btrim(p_product->>'name_ta');
  v_pack_size text := btrim(p_product->>'pack_size');
  v_category text := p_product->>'category';
  v_price numeric;
  v_units numeric;
  v_enabled boolean;
  v_product zooget_private.products%rowtype;
  v_catalog zooget_private.hub_catalog%rowtype;
  v_shared boolean;
  v_reserved bigint;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);

  if jsonb_typeof(p_product) is distinct from 'object'
    or jsonb_typeof(p_product->'slug') is distinct from 'string'
    or (v_slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and char_length(v_slug) <= 80) is not true
    or jsonb_typeof(p_product->'name_en') is distinct from 'string'
    or char_length(v_name_en) not between 1 and 120
    or jsonb_typeof(p_product->'name_ta') is distinct from 'string'
    or char_length(v_name_ta) not between 1 and 120
    or jsonb_typeof(p_product->'pack_size') is distinct from 'string'
    or char_length(v_pack_size) not between 1 and 60
    or v_category not in ('pantry', 'produce', 'household')
    or v_category is null
    or jsonb_typeof(p_product->'price_paise') is distinct from 'number'
    or jsonb_typeof(p_product->'available_units') is distinct from 'number'
    or jsonb_typeof(p_product->'enabled') is distinct from 'boolean' then
    raise exception 'invalid_product';
  end if;

  v_price := (p_product->>'price_paise')::numeric;
  v_units := (p_product->>'available_units')::numeric;
  v_enabled := (p_product->>'enabled')::boolean;
  if v_price not between 1 and 2147483647 or v_price <> trunc(v_price)
    or v_units not between 0 and 2147483647 or v_units <> trunc(v_units) then
    raise exception 'invalid_product';
  end if;

  if p_product->>'id' is null then
    if p_product->>'revision' is not null then
      raise exception 'invalid_product';
    end if;

    insert into zooget_private.products (slug, name_en, name_ta, pack_size, category, enabled)
    values (v_slug, v_name_en, v_name_ta, v_pack_size, v_category, true)
    on conflict (slug) do nothing
    returning id into v_product_id;
    if not found then
      raise exception 'duplicate_slug';
    end if;

    insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
    values (p_hub_slug, v_product_id, v_price::integer, v_units::integer, v_enabled);
  else
    if (p_product->>'id' ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$') is not true
      or jsonb_typeof(p_product->'revision') is distinct from 'string' then
      raise exception 'invalid_product';
    end if;
    v_product_id := (p_product->>'id')::uuid;

    -- Use the checkout lock order, then read current holds after any concurrent reservation.
    if current_setting('transaction_isolation') <> 'read committed' then
      raise feature_not_supported using message = 'Catalog updates require READ COMMITTED isolation';
    end if;
    select c.* into v_catalog from zooget_private.hub_catalog as c
    where c.hub_slug = p_hub_slug and c.product_id = v_product_id for update;
    if not found then
      raise exception 'stale_product';
    end if;
    select p.* into strict v_product from zooget_private.products as p
    where p.id = v_product_id for update;

    if p_product->>'revision' is distinct from (v_product.admin_revision::text || '.' || v_catalog.admin_revision::text) then
      raise exception 'stale_product';
    end if;
    if v_slug is distinct from v_product.slug then
      raise exception 'invalid_product';
    end if;

    v_reserved := zooget_private.reserved_units(p_hub_slug, v_product_id, clock_timestamp());
    if v_units < v_reserved or (v_reserved > 0 and not v_enabled) then
      raise exception 'insufficient_stock';
    end if;

    select exists (select 1 from zooget_private.hub_catalog as c
      where c.product_id = v_product_id and c.hub_slug <> p_hub_slug) into v_shared;
    if v_shared and (v_name_en is distinct from v_product.name_en or v_name_ta is distinct from v_product.name_ta
      or v_pack_size is distinct from v_product.pack_size or v_category is distinct from v_product.category
      or (v_enabled and not v_product.enabled)) then
      raise exception 'product_shared';
    end if;

    if not v_shared then
      update zooget_private.products as p
      set name_en = v_name_en, name_ta = v_name_ta, pack_size = v_pack_size, category = v_category,
        enabled = p.enabled or v_enabled
      where p.id = v_product_id;
    end if;

    update zooget_private.hub_catalog as c
    set price_paise = v_price::integer, available_units = v_units::integer, enabled = v_enabled
    where c.hub_slug = p_hub_slug and c.product_id = v_product_id;
  end if;

  return (select r.row_data from zooget_private.admin_catalog_rows(p_hub_slug, v_product_id) as r);
end;
$$;

create function zooget_private.admin_area_snapshot(p_hub_slug text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'polygon', extensions.st_asgeojson(z.area, 15, 0)::jsonb,
    'enabled', h.enabled and coalesce(z.enabled, false),
    'revision', h.admin_revision::text || '.' || coalesce(z.admin_revision::text, ''),
    'legacy_active_zones', (select count(*) from zooget_private.service_zones as legacy
      where legacy.hub_slug = h.slug and legacy.enabled and not legacy.admin_managed)
  )
  from zooget_private.hubs as h
  left join zooget_private.service_zones as z on z.hub_slug = h.slug and z.admin_managed
  where h.slug = p_hub_slug;
$$;

create function public.admin_delivery_area_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.admin_hub_access_v1(p_hub_slug) then
    raise exception 'forbidden';
  end if;
  return zooget_private.admin_area_snapshot(p_hub_slug);
end;
$$;

create function public.admin_save_delivery_area_v1(p_hub_slug text, p_area jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_polygon jsonb := p_area->'polygon';
  v_geometry extensions.geometry(Polygon, 4326);
  v_ring jsonb;
  v_enabled boolean;
  v_current jsonb;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);

  if jsonb_typeof(p_area) is distinct from 'object'
    or jsonb_typeof(p_area->'enabled') is distinct from 'boolean'
    or jsonb_typeof(p_area->'revision') is distinct from 'string'
    or v_polygon is null then
    raise exception 'invalid_polygon';
  end if;
  v_enabled := (p_area->>'enabled')::boolean;

  if v_polygon = 'null'::jsonb then
    if v_enabled then
      raise exception 'invalid_polygon';
    end if;
  else
    if jsonb_typeof(v_polygon) is distinct from 'object' or v_polygon->>'type' is distinct from 'Polygon'
      or jsonb_typeof(v_polygon->'coordinates') is distinct from 'array' then
      raise exception 'invalid_polygon';
    end if;
    if jsonb_array_length(v_polygon->'coordinates') <> 1 then
      raise exception 'invalid_polygon';
    end if;
    v_ring := v_polygon->'coordinates'->0;
    if jsonb_typeof(v_ring) is distinct from 'array' then
      raise exception 'invalid_polygon';
    end if;
    if jsonb_array_length(v_ring) not between 4 and 101 or v_ring->0 is distinct from v_ring->(-1) then
      raise exception 'invalid_polygon';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_ring) as point(value)
      where case when jsonb_typeof(point.value) is distinct from 'array' then true
        when jsonb_array_length(point.value) <> 2 then true
        when jsonb_typeof(point.value->0) is distinct from 'number'
          or jsonb_typeof(point.value->1) is distinct from 'number' then true
        else (point.value->>0)::numeric not between -180 and 180
          or (point.value->>1)::numeric not between -90 and 90 end
    ) then
      raise exception 'invalid_polygon';
    end if;

    -- The portal's input is WGS84 longitude/latitude. Ignore caller-supplied CRS metadata.
    v_geometry := extensions.st_geomfromgeojson(
      jsonb_build_object('type', 'Polygon', 'coordinates', v_polygon->'coordinates')::text
    );
    if extensions.st_isempty(v_geometry) or not extensions.st_isvalid(v_geometry) then
      raise exception 'invalid_polygon';
    end if;
  end if;

  -- Order writes against reserve_checkout_v1, which locks the hub before its coverage row.
  perform 1 from zooget_private.hubs as h where h.slug = p_hub_slug for update;
  perform 1 from zooget_private.service_zones as z where z.hub_slug = p_hub_slug for update;
  v_current := zooget_private.admin_area_snapshot(p_hub_slug);

  if p_area->>'revision' is distinct from v_current->>'revision' then
    raise exception 'stale_area';
  end if;
  if v_enabled and (v_current->>'legacy_active_zones')::bigint > 0 then
    raise exception 'legacy_zones_active';
  end if;

  if v_geometry is null then
    delete from zooget_private.service_zones as z where z.hub_slug = p_hub_slug and z.admin_managed;
  else
    insert into zooget_private.service_zones (hub_slug, area, enabled, admin_managed)
    values (p_hub_slug, v_geometry, v_enabled, true)
    on conflict (hub_slug) where admin_managed do update
      set area = excluded.area, enabled = excluded.enabled;
  end if;
  -- A draft must not close a previously running hub or its separately managed zones.
  update zooget_private.hubs as h
  set enabled = case
    when v_enabled then true
    when (v_current->>'enabled')::boolean and (v_current->>'legacy_active_zones')::bigint = 0 then false
    else h.enabled
  end
  where h.slug = p_hub_slug;

  return zooget_private.admin_area_snapshot(p_hub_slug);
end;
$$;

revoke all on function zooget_private.refresh_admin_revision(),
  zooget_private.lock_admin_membership(text), zooget_private.admin_catalog_rows(text, uuid),
  zooget_private.admin_area_snapshot(text) from public, anon, authenticated, service_role;

revoke all on function public.admin_hub_access_v1(text), public.admin_catalog_v1(text),
  public.admin_save_product_v1(text, jsonb), public.admin_delivery_area_v1(text),
  public.admin_save_delivery_area_v1(text, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.admin_hub_access_v1(text), public.admin_catalog_v1(text),
  public.admin_save_product_v1(text, jsonb), public.admin_delivery_area_v1(text),
  public.admin_save_delivery_area_v1(text, jsonb) to authenticated;

-- Keep catalog-only admins out of the fulfillment queue and retain the existing worker roles.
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
  left join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  left join zooget_private.hub_staff_memberships as assigned
    on assigned.hub_slug = o.hub_slug and assigned.user_id = o.rider_id and assigned.role = 'rider'
  where o.hub_slug = p_hub_slug and o.status <> 'delivered'
    and (v_picker or v_dispatcher or (v_rider and o.rider_id = v_actor_id));

  return jsonb_build_object('roles', v_roles, 'riders', v_riders, 'orders', v_orders);
end;
$$;
