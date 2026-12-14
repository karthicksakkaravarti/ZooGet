create function zooget_private.normalize_catalog_aliases(p_aliases text[])
returns text[]
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_alias text;
  v_key text;
  v_aliases text[] := '{}';
  v_keys text[] := '{}';
begin
  if p_aliases is null or array_ndims(p_aliases) > 1 or cardinality(p_aliases) > 8 then
    raise exception 'invalid_catalog_aliases';
  end if;
  foreach v_alias in array p_aliases loop
    if v_alias is null or v_alias ~ U&'[\0001-\001F\007F-\009F]' then
      raise exception 'invalid_catalog_aliases';
    end if;
    v_alias := normalize(btrim(v_alias, U&'\0020\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\2028\2029\202F\205F\3000\FEFF'), NFC);
    v_key := normalize(lower(v_alias collate pg_catalog."pg_c_utf8"), NFC);
    if char_length(v_alias) not between 1 and 80 or v_key collate "C" = any(v_keys) then
      raise exception 'invalid_catalog_aliases';
    end if;
    v_aliases := array_append(v_aliases, v_alias);
    v_keys := array_append(v_keys, v_key);
  end loop;
  return v_aliases;
end;
$$;

alter table zooget_private.hub_catalog
  add column aliases_en text[] not null default '{}' check (aliases_en = zooget_private.normalize_catalog_aliases(aliases_en)),
  add column aliases_ta text[] not null default '{}' check (aliases_ta = zooget_private.normalize_catalog_aliases(aliases_ta));

-- Reuse the public stock, listing, price and photo rules from both older clients.
create function public.storefront_catalog_v3(p_hub_slug text)
returns table (
  id text, slug text, name_en text, name_ta text, pack_size text, price_paise integer, category text, image_url text,
  aliases_en text[], aliases_ta text[]
)
language sql
stable
security definer
set search_path = ''
as $$
  select visible.id, visible.slug, visible.name_en, visible.name_ta, visible.pack_size,
    visible.price_paise, visible.category, visible.image_url, c.aliases_en, c.aliases_ta
  from public.storefront_catalog_v2(p_hub_slug) visible
  join zooget_private.hub_catalog c on c.hub_slug = p_hub_slug and c.product_id = visible.id::uuid
  order by visible.name_en, c.product_id;
$$;

create function public.admin_catalog_aliases_v1(p_hub_slug text, p_product_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if not public.admin_hub_access_v1(p_hub_slug) then
    raise exception 'forbidden';
  end if;
  select jsonb_build_object('aliases_en', c.aliases_en, 'aliases_ta', c.aliases_ta, 'revision', c.admin_revision)
  into v_result from zooget_private.hub_catalog c where c.hub_slug = p_hub_slug and c.product_id = p_product_id;
  if not found then
    raise exception 'stale_product';
  end if;
  return v_result;
end;
$$;

create function public.admin_save_catalog_aliases_v1(
  p_hub_slug text, p_product_id uuid, p_expected_revision uuid, p_aliases_en text[], p_aliases_ta text[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_catalog zooget_private.hub_catalog%rowtype;
  v_en text[];
  v_ta text[];
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);
  if p_expected_revision is null then
    raise exception 'invalid_catalog_aliases';
  end if;
  v_en := zooget_private.normalize_catalog_aliases(p_aliases_en);
  v_ta := zooget_private.normalize_catalog_aliases(p_aliases_ta);

  select c.* into v_catalog from zooget_private.hub_catalog c
  where c.hub_slug = p_hub_slug and c.product_id = p_product_id for update;
  if not found then
    raise exception 'stale_product';
  end if;
  if (v_catalog.aliases_en, v_catalog.aliases_ta) is distinct from (v_en, v_ta) then
    if v_catalog.admin_revision is distinct from p_expected_revision then
      raise exception 'stale_product';
    end if;
    update zooget_private.hub_catalog c set aliases_en = v_en, aliases_ta = v_ta
    where c.hub_slug = p_hub_slug and c.product_id = p_product_id
    returning c.* into v_catalog;
  end if;
  return jsonb_build_object('aliases_en', v_catalog.aliases_en, 'aliases_ta', v_catalog.aliases_ta,
    'revision', v_catalog.admin_revision);
end;
$$;

revoke all on function zooget_private.normalize_catalog_aliases(text[]), public.storefront_catalog_v3(text),
  public.admin_catalog_aliases_v1(text,uuid), public.admin_save_catalog_aliases_v1(text,uuid,uuid,text[],text[])
  from public, anon, authenticated, service_role;
grant execute on function public.storefront_catalog_v3(text) to anon, authenticated;
grant execute on function public.admin_catalog_aliases_v1(text,uuid),
  public.admin_save_catalog_aliases_v1(text,uuid,uuid,text[],text[]) to authenticated;
