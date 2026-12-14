-- Catalog photos are optional, public HTTPS resources with no signed query or user credentials.
create function zooget_private.valid_product_image_url(p_url text)
returns boolean
language sql
immutable
strict
set search_path = ''
as $$
  select char_length(p_url) <= 512
    and p_url ~ $url$\Ahttps://(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}/(?:[A-Za-z0-9._~!$&'()*+,;=:@/-]|%[A-Fa-f0-9]{2})+\Z$url$
    and p_url !~* '^https://[^/]+\.(local|localhost|internal)/';
$$;

revoke all on function zooget_private.valid_product_image_url(text)
  from public, anon, authenticated, service_role;

alter table zooget_private.products add column image_url text
  check (image_url is null or zooget_private.valid_product_image_url(image_url));

-- Read photos through the existing listing rules and retain the v1 response for older customers.
create function public.storefront_catalog_v2(p_hub_slug text)
returns table (
  id text,
  slug text,
  name_en text,
  name_ta text,
  pack_size text,
  price_paise integer,
  category text,
  image_url text
)
language sql
stable
security definer
set search_path = ''
as $$
  select visible.id, visible.slug, visible.name_en, visible.name_ta, visible.pack_size,
    visible.price_paise, visible.category, p.image_url
  from public.storefront_catalog_v1(p_hub_slug) as visible
  join zooget_private.products as p on p.id = visible.id::uuid
  order by visible.name_en, p.id;
$$;

revoke all on function public.storefront_catalog_v2(text)
  from public, anon, authenticated, service_role;
grant execute on function public.storefront_catalog_v2(text) to anon, authenticated;

create or replace function zooget_private.admin_catalog_rows(p_hub_slug text, p_product_id uuid default null)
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
    'image_url', p.image_url,
    'price_paise', c.price_paise,
    'available_units', c.available_units,
    'enabled', p.enabled and c.enabled,
    'revision', p.admin_revision::text || '.' || c.admin_revision::text
  )
  from zooget_private.hub_catalog as c
  join zooget_private.products as p on p.id = c.product_id
  where c.hub_slug = p_hub_slug and (p_product_id is null or c.product_id = p_product_id);
$$;

create or replace function zooget_private.admin_save_product_v1(p_hub_slug text, p_product jsonb)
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
  v_image_url text := p_product->>'image_url';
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

  if p_product ? 'image_url' and jsonb_typeof(p_product->'image_url') <> 'null'
    and (jsonb_typeof(p_product->'image_url') <> 'string'
      or not zooget_private.valid_product_image_url(v_image_url)) then
    raise exception 'invalid_product_image';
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

    insert into zooget_private.products (slug, name_en, name_ta, pack_size, category, image_url, enabled)
    values (v_slug, v_name_en, v_name_ta, v_pack_size, v_category, v_image_url, true)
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

    -- Older admin clients omit the image field when editing other details.
    if not p_product ? 'image_url' then
      v_image_url := v_product.image_url;
    end if;

    v_reserved := zooget_private.reserved_units(p_hub_slug, v_product_id, clock_timestamp());
    if v_units < v_reserved or (v_reserved > 0 and not v_enabled) then
      raise exception 'insufficient_stock';
    end if;

    select exists (select 1 from zooget_private.hub_catalog as c
      where c.product_id = v_product_id and c.hub_slug <> p_hub_slug) into v_shared;
    if v_shared and (v_name_en is distinct from v_product.name_en or v_name_ta is distinct from v_product.name_ta
      or v_pack_size is distinct from v_product.pack_size or v_category is distinct from v_product.category
      or v_image_url is distinct from v_product.image_url or (v_enabled and not v_product.enabled)) then
      raise exception 'product_shared';
    end if;

    if not v_shared then
      update zooget_private.products as p
      set name_en = v_name_en, name_ta = v_name_ta, pack_size = v_pack_size, category = v_category,
        image_url = v_image_url, enabled = p.enabled or v_enabled
      where p.id = v_product_id;
    end if;

    update zooget_private.hub_catalog as c
    set price_paise = v_price::integer, available_units = v_units::integer, enabled = v_enabled
    where c.hub_slug = p_hub_slug and c.product_id = v_product_id;
  end if;

  return (select r.row_data from zooget_private.admin_catalog_rows(p_hub_slug, v_product_id) as r);
end;
$$;
