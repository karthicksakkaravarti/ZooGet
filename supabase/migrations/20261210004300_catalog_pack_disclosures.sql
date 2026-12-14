create function zooget_private.normalize_catalog_pack_label(p_label text)
returns text
language plpgsql
immutable
strict
set search_path = ''
as $$
declare
  v_label text;
begin
  if p_label ~ U&'[\0001-\0008\000B-\001F\007F-\009F]' then
    raise exception 'invalid_catalog_pack';
  end if;
  v_label := normalize(btrim(p_label,
    U&'\0009\000A\0020\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\2028\2029\202F\205F\3000\FEFF'), NFC);
  if char_length(v_label) not between 1 and 1000 then
    raise exception 'invalid_catalog_pack';
  end if;
  return v_label;
end;
$$;

alter table zooget_private.hub_catalog
  add column printed_mrp_paise integer,
  add column label_en text,
  add column label_ta text,
  add column pack_evidence_reference text,
  add column pack_verified_at timestamptz,
  add column pack_verified_by uuid,
  add constraint catalog_listed_price_within_mrp check (printed_mrp_paise is null or printed_mrp_paise >= price_paise),
  add constraint catalog_pack_label_pair check (
    (label_en is null) = (label_ta is null)
    and label_en is not distinct from zooget_private.normalize_catalog_pack_label(label_en)
    and label_ta is not distinct from zooget_private.normalize_catalog_pack_label(label_ta)),
  add constraint catalog_pack_verification check (
    (printed_mrp_paise is null and label_en is null and pack_evidence_reference is null
      and pack_verified_at is null and pack_verified_by is null)
    or ((printed_mrp_paise is not null or label_en is not null)
      and (pack_evidence_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is true
      and pack_evidence_reference = btrim(pack_evidence_reference)
      and pack_verified_at is not null and isfinite(pack_verified_at) and pack_verified_by is not null));

create function public.storefront_catalog_v4(p_hub_slug text)
returns table (
  id text, slug text, name_en text, name_ta text, pack_size text, price_paise integer, category text, image_url text,
  aliases_en text[], aliases_ta text[], printed_mrp_paise integer, label_en text, label_ta text
)
language sql
stable
security definer
set search_path = ''
as $$
  select v.id, v.slug, v.name_en, v.name_ta, v.pack_size, v.price_paise, v.category, v.image_url,
    v.aliases_en, v.aliases_ta, c.printed_mrp_paise, c.label_en, c.label_ta
  from public.storefront_catalog_v3(p_hub_slug) v
  join zooget_private.hub_catalog c on c.hub_slug = p_hub_slug and c.product_id = v.id::uuid
  order by v.name_en, c.product_id;
$$;

create function zooget_private.catalog_pack_snapshot(p_listing zooget_private.hub_catalog)
returns jsonb language sql stable strict set search_path = '' as $$
  select jsonb_build_object('printed_mrp_paise', p_listing.printed_mrp_paise, 'label_en', p_listing.label_en,
    'label_ta', p_listing.label_ta, 'evidence_reference', p_listing.pack_evidence_reference,
    'verified_at', p_listing.pack_verified_at, 'price_paise', p_listing.price_paise, 'revision', p_listing.admin_revision);
$$;

create function public.admin_catalog_pack_v1(p_hub_slug text, p_product_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_catalog zooget_private.hub_catalog%rowtype;
begin
  if not public.admin_hub_access_v1(p_hub_slug) then
    raise exception 'forbidden';
  end if;
  select c.* into v_catalog from zooget_private.hub_catalog c
  where c.hub_slug = p_hub_slug and c.product_id = p_product_id;
  if not found then
    raise exception 'stale_product';
  end if;
  return zooget_private.catalog_pack_snapshot(v_catalog);
end;
$$;

create function public.admin_save_catalog_pack_v1(
  p_hub_slug text, p_product_id uuid, p_expected_revision uuid, p_printed_mrp_paise integer,
  p_label_en text, p_label_ta text, p_evidence_reference text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_catalog zooget_private.hub_catalog%rowtype;
  v_en text;
  v_ta text;
  v_reference text;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);
  if p_printed_mrp_paise < 1 then
    raise exception 'invalid_printed_price';
  end if;
  v_en := zooget_private.normalize_catalog_pack_label(p_label_en);
  v_ta := zooget_private.normalize_catalog_pack_label(p_label_ta);
  v_reference := btrim(p_evidence_reference);
  if p_expected_revision is null or (v_en is null) <> (v_ta is null)
    or (p_printed_mrp_paise is null and v_en is null)
    or (v_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true then
    raise exception 'invalid_catalog_pack';
  end if;

  select c.* into v_catalog from zooget_private.hub_catalog c
  where c.hub_slug = p_hub_slug and c.product_id = p_product_id for update;
  if not found then
    raise exception 'stale_product';
  end if;
  if (v_catalog.printed_mrp_paise, v_catalog.label_en, v_catalog.label_ta, v_catalog.pack_evidence_reference)
    is not distinct from (p_printed_mrp_paise, v_en, v_ta, v_reference) then
    return zooget_private.catalog_pack_snapshot(v_catalog);
  end if;
  if v_catalog.admin_revision is distinct from p_expected_revision then
    raise exception 'stale_product';
  end if;
  if p_printed_mrp_paise is null and v_catalog.printed_mrp_paise is not null then
    raise exception 'printed_price_required';
  end if;
  if p_printed_mrp_paise is distinct from v_catalog.printed_mrp_paise then
    perform zooget_private.check_active_catalog_mrp(p_hub_slug, p_product_id, p_printed_mrp_paise);
  end if;

  update zooget_private.hub_catalog c
  set printed_mrp_paise = p_printed_mrp_paise, label_en = v_en, label_ta = v_ta,
    pack_evidence_reference = v_reference, pack_verified_at = clock_timestamp(), pack_verified_by = auth.uid()
  where c.hub_slug = p_hub_slug and c.product_id = p_product_id
  returning c.* into v_catalog;
  return zooget_private.catalog_pack_snapshot(v_catalog);
end;
$$;

revoke all on function zooget_private.normalize_catalog_pack_label(text),
  zooget_private.catalog_pack_snapshot(zooget_private.hub_catalog), public.storefront_catalog_v4(text),
  public.admin_catalog_pack_v1(text,uuid), public.admin_save_catalog_pack_v1(text,uuid,uuid,integer,text,text,text)
  from public, anon, authenticated, service_role;
grant execute on function public.storefront_catalog_v4(text) to anon, authenticated;
grant execute on function public.admin_catalog_pack_v1(text,uuid),
  public.admin_save_catalog_pack_v1(text,uuid,uuid,integer,text,text,text) to authenticated;
