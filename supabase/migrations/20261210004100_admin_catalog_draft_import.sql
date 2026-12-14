-- Launch stock and listing decisions remain in the individual catalog workflow.
create function public.admin_import_catalog_drafts_v1(p_hub_slug text, p_products jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb;
  v_slug text;
  v_detail text;
  v_price numeric;
  v_product_id uuid;
  v_product zooget_private.products%rowtype;
  v_catalog zooget_private.hub_catalog%rowtype;
  v_created integer := 0;
  v_preserved integer := 0;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);

  -- A concurrent slug winner must be visible to the next lookup after a conflict.
  if jsonb_typeof(p_products) is distinct from 'array'
    or octet_length(p_products::text) > 1048576
    or current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'invalid_catalog_import';
  end if;
  if jsonb_array_length(p_products) not between 1 and 500 then
    raise exception 'invalid_catalog_import';
  end if;

  -- Validate all rows, including exact replays, before locking catalog data.
  for v_row in select value from jsonb_array_elements(p_products) loop
    if jsonb_typeof(v_row) <> 'object' then
      raise exception 'invalid_catalog_import';
    end if;
    v_slug := v_row->>'slug';
    v_detail := case when jsonb_typeof(v_row->'slug') = 'string'
      and char_length(v_slug) <= 80 and v_slug collate "C" ~ '^[a-z0-9]+(-[a-z0-9]+)*$' then v_slug else '' end;

    if v_detail = '' or v_row - array['slug', 'name_en', 'name_ta', 'pack_size', 'category', 'price_paise', 'image_url'] <> '{}'::jsonb
      or jsonb_typeof(v_row->'name_en') is distinct from 'string'
      or char_length(btrim(v_row->>'name_en')) not between 1 and 120
      or jsonb_typeof(v_row->'name_ta') is distinct from 'string'
      or char_length(btrim(v_row->>'name_ta')) not between 1 and 120
      or jsonb_typeof(v_row->'pack_size') is distinct from 'string'
      or char_length(btrim(v_row->>'pack_size')) not between 1 and 60
      or jsonb_typeof(v_row->'category') is distinct from 'string'
      or (v_row->>'category' in ('pantry', 'produce', 'household')) is not true
      or jsonb_typeof(v_row->'price_paise') is distinct from 'number'
      or (v_row ? 'image_url' and v_row->'image_url' <> 'null'::jsonb and (
        jsonb_typeof(v_row->'image_url') <> 'string'
        or not zooget_private.valid_product_image_url(v_row->>'image_url')
      )) then
      raise exception 'invalid_catalog_import' using detail = v_detail;
    end if;

    v_price := (v_row->>'price_paise')::numeric;
    if v_price not between 1 and 2147483647 or v_price <> trunc(v_price) then
      raise exception 'invalid_catalog_import' using detail = v_detail;
    end if;
  end loop;

  select value->>'slug' into v_slug from jsonb_array_elements(p_products)
  group by value->>'slug' having count(*) > 1 order by (value->>'slug') collate "C" limit 1;
  if found then
    raise exception 'invalid_catalog_import' using detail = v_slug;
  end if;

  -- Batches acquire common row and unique-index locks in the same slug order.
  for v_row in select value from jsonb_array_elements(p_products) order by (value->>'slug') collate "C" loop
    v_slug := v_row->>'slug';
    select p.id into v_product_id from zooget_private.products p where p.slug = v_slug;

    if v_product_id is null then
      begin
        perform zooget_private.admin_save_product_v1(p_hub_slug, v_row || '{"available_units":0,"enabled":false}'::jsonb);
        v_created := v_created + 1;
        continue;
      exception when raise_exception then
        if sqlerrm in ('invalid_product', 'invalid_product_image') then
          raise exception 'invalid_catalog_import' using detail = v_slug;
        elsif sqlerrm <> 'duplicate_slug' then
          raise;
        end if;
        -- The ordinary editor can race an absent slug. Recheck the committed
        -- winner and apply the same preservation decision as an ordinary replay.
        select p.id into v_product_id from zooget_private.products p where p.slug = v_slug;
      end;
    end if;

    -- Match the ordinary editor's catalog-before-product lock order. Holding
    -- the product update lock also orders new hub links through its foreign key.
    select c.* into v_catalog from zooget_private.hub_catalog c
    where c.hub_slug = p_hub_slug and c.product_id = v_product_id for update;
    if not found then
      raise exception 'catalog_import_conflict' using detail = v_slug;
    end if;
    select p.* into v_product from zooget_private.products p where p.id = v_product_id for update;
    if not found or v_catalog.enabled or v_catalog.available_units <> 0
      or (v_product.slug, v_product.name_en, v_product.name_ta, v_product.pack_size, v_product.category,
        v_product.image_url, v_catalog.price_paise) is distinct from (
        v_slug, btrim(v_row->>'name_en'), btrim(v_row->>'name_ta'), btrim(v_row->>'pack_size'), v_row->>'category',
        v_row->>'image_url', (v_row->>'price_paise')::numeric::integer
      ) or exists (
        select 1 from zooget_private.hub_catalog c where c.product_id = v_product_id and c.hub_slug <> p_hub_slug
      ) then
      raise exception 'catalog_import_conflict' using detail = v_slug;
    end if;
    v_preserved := v_preserved + 1;
  end loop;

  return jsonb_build_object('created', v_created, 'preserved', v_preserved);
end;
$$;

revoke all on function public.admin_import_catalog_drafts_v1(text, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.admin_import_catalog_drafts_v1(text, jsonb) to authenticated;
