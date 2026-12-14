create function zooget_private.printed_lot_date_end(p_printed text)
returns date language plpgsql immutable strict set search_path = '' as $$
declare
  v_first date;
begin
  if p_printed collate "C" !~ '^[0-9]{4}-(0[1-9]|1[0-2])(-(0[1-9]|[12][0-9]|3[01]))?$' then
    raise exception 'invalid_inventory_lot_dates';
  end if;
  v_first := make_date(substring(p_printed, 1, 4)::integer, substring(p_printed, 6, 2)::integer,
    case when length(p_printed) = 7 then 1 else substring(p_printed, 9, 2)::integer end);
  return case when length(p_printed) = 7 then (v_first + interval '1 month - 1 day')::date else v_first end;
exception when datetime_field_overflow then
  raise exception 'invalid_inventory_lot_dates';
end;
$$;

alter table zooget_private.hub_catalog add column requires_lot_dates boolean not null default false;

alter table zooget_private.inventory_lots
  add column expiry_kind text,
  add column printed_expiry text,
  add column printed_best_before text,
  add column sell_through_on date,
  add column date_evidence_reference text,
  add column date_verified_at timestamptz,
  add column date_verified_by uuid,
  add column date_quarantined_at timestamptz,
  add column date_quarantined_by uuid,
  add column date_quarantine_reference text,
  add column date_quarantined_units integer,
  add column date_quarantine_recorded_units integer,
  add constraint inventory_lot_verified_dates check (
    (expiry_kind is null and printed_expiry is null and printed_best_before is null
      and sell_through_on is null and date_evidence_reference is null and date_verified_at is null and date_verified_by is null)
    or (
      (printed_expiry is not null or printed_best_before is not null)
      and (expiry_kind is null) = (printed_expiry is null)
      and (expiry_kind is null or expiry_kind in ('expiry','use_by'))
      and (printed_best_before is null or zooget_private.printed_lot_date_end(printed_best_before) is not null)
      and sell_through_on is not null and sell_through_on between date '0001-01-01' and date '9999-12-31'
      and (printed_expiry is null or sell_through_on <= zooget_private.printed_lot_date_end(printed_expiry))
      and (date_evidence_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is true
      and date_evidence_reference = btrim(date_evidence_reference)
      and date_verified_at is not null and isfinite(date_verified_at) and date_verified_by is not null
    )),
  add constraint inventory_lot_date_quarantine_evidence check (
    (date_quarantined_at is null and date_quarantined_by is null and date_quarantine_reference is null
      and date_quarantined_units is null and date_quarantine_recorded_units is null)
    or (
      sell_through_on is not null and date_quarantined_at is not null and isfinite(date_quarantined_at)
      and date_quarantined_at >= received_at and date_quarantined_by is not null
      and (date_quarantine_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is true
      and date_quarantine_reference = btrim(date_quarantine_reference)
      and (date_quarantined_units >= 0) is true and (date_quarantine_recorded_units >= 0) is true
    ));

-- The verified sale-through day is inclusive in the hub's business timezone.
-- Reading printed month precision never supplies a day to either shopper or inventory staff.
create function zooget_private.lot_date_saleable(p_lot zooget_private.inventory_lots, p_at timestamptz)
returns boolean language sql stable set search_path = '' as $$
  select p_lot.lot_id is not null and p_lot.retired_at is null and p_lot.date_quarantined_at is null
    and (p_lot.sell_through_on is null
      or (p_at < (p_lot.sell_through_on + 1)::timestamp at time zone 'Asia/Kolkata') is true);
$$;

create function zooget_private.catalog_lot_date_available(p_hub_slug text, p_product_id uuid, p_at timestamptz)
returns boolean language sql stable set search_path = '' as $$
  select coalesce((
    select case
      when l.lot_id is null then not c.requires_lot_dates
      when c.requires_lot_dates and l.sell_through_on is null then false
      else zooget_private.lot_date_saleable(l, p_at)
    end
    from zooget_private.hub_catalog c
    left join zooget_private.inventory_lots l
      on l.hub_slug = c.hub_slug and l.product_id = c.product_id and l.retired_at is null
    where c.hub_slug = p_hub_slug and c.product_id = p_product_id
  ), false);
$$;

create or replace function public.storefront_catalog_v1(p_hub_slug text)
returns table (
  id text, slug text, name_en text, name_ta text, pack_size text, price_paise integer, category text
)
language sql stable security definer set search_path = '' as $$
  select p.id::text, p.slug, p.name_en, p.name_ta, p.pack_size, c.price_paise, p.category
  from zooget_private.hub_catalog c
  join zooget_private.products p on p.id = c.product_id
  join zooget_private.hubs h on h.slug = c.hub_slug
  where h.slug = p_hub_slug and h.enabled and p.enabled and c.enabled
    and c.available_units > zooget_private.reserved_units(h.slug, p.id, statement_timestamp())
    and zooget_private.catalog_lot_date_available(h.slug, p.id, statement_timestamp())
  order by p.name_en, p.id;
$$;

create function public.storefront_catalog_v5(p_hub_slug text)
returns table (
  id text, slug text, name_en text, name_ta text, pack_size text, price_paise integer, category text, image_url text,
  aliases_en text[], aliases_ta text[], printed_mrp_paise integer, label_en text, label_ta text,
  expiry_kind text, printed_expiry text, printed_best_before text
)
language sql stable security definer set search_path = '' as $$
  select v.id, v.slug, v.name_en, v.name_ta, v.pack_size, v.price_paise, v.category, v.image_url,
    v.aliases_en, v.aliases_ta, v.printed_mrp_paise, v.label_en, v.label_ta,
    l.expiry_kind, l.printed_expiry, l.printed_best_before
  from public.storefront_catalog_v4(p_hub_slug) v
  left join zooget_private.inventory_lots l
    on l.hub_slug = p_hub_slug and l.product_id = v.id::uuid and l.retired_at is null
  order by v.name_en, v.id::uuid;
$$;

create or replace view zooget_private.recall_lot_summary as
  select l.lot_id, l.hub_slug, l.product_id, p.name_en as product_name, l.lot_code, l.supplier,
    l.received_units, l.received_at, l.retired_at is null as active,
    p.enabled and c.enabled and (not c.requires_lot_dates or l.sell_through_on is not null)
      and zooget_private.lot_date_saleable(l, statement_timestamp()) as storefront_enabled,
    case when l.retired_at is null then c.available_units else 0 end as available_units,
    r.recall_id, r.reason as recall_reason, r.opened_at as recalled_at, r.quarantined_units
  from zooget_private.inventory_lots l
  join zooget_private.hub_catalog c using (hub_slug, product_id)
  join zooget_private.products p on p.id = l.product_id
  left join zooget_private.product_recalls r using (lot_id);

create view zooget_private.inventory_lot_date_snapshot as
  select s.lot_id, s.product_id, s.product_name, s.lot_code, s.supplier, s.received_units, s.received_at,
    s.active, s.storefront_enabled, s.available_units, s.recall_id, s.recall_reason, s.recalled_at, s.quarantined_units,
    l.expiry_kind, l.printed_expiry, l.printed_best_before, l.sell_through_on, l.date_evidence_reference,
    case
      when l.date_quarantined_at is not null then 'quarantined'
      when l.sell_through_on is null and s.active and c.requires_lot_dates then 'missing_dates'
      when l.sell_through_on is null then 'untracked'
      when (statement_timestamp() at time zone 'Asia/Kolkata')::date > l.sell_through_on then 'cutoff_passed'
      else 'verified'
    end as date_status,
    l.date_quarantined_units, l.date_quarantine_recorded_units, l.date_quarantine_reference
  from zooget_private.recall_lot_summary s
  join zooget_private.inventory_lots l using (lot_id)
  join zooget_private.hub_catalog c on c.hub_slug = s.hub_slug and c.product_id = s.product_id;

create function zooget_private.receive_catalog_inventory_lot(
  p_hub_slug text, p_product_id uuid, p_lot_code text, p_supplier text, p_units integer,
  p_expiry_kind text, p_printed_expiry text, p_printed_best_before text, p_sell_through_on date, p_date_evidence_reference text
)
returns uuid language plpgsql set search_path = '' as $$
declare
  v_code text := btrim(p_lot_code);
  v_supplier text := btrim(p_supplier);
  v_reference text := btrim(p_date_evidence_reference);
  v_dated boolean := p_expiry_kind is not null or p_printed_expiry is not null
    or p_printed_best_before is not null or p_sell_through_on is not null or p_date_evidence_reference is not null;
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
  if v_dated and (
    (p_expiry_kind is null) <> (p_printed_expiry is null)
    or (p_expiry_kind is not null and p_expiry_kind not in ('expiry', 'use_by'))
    or (p_printed_expiry is null and p_printed_best_before is null)
    or (p_sell_through_on between date '0001-01-01' and date '9999-12-31') is not true
    or (v_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true
    or p_sell_through_on > zooget_private.printed_lot_date_end(p_printed_expiry)
  ) then
    raise exception 'invalid_inventory_lot_dates';
  end if;
  perform zooget_private.printed_lot_date_end(p_printed_best_before);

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
    if (v_lot.supplier, v_lot.received_units, v_lot.expiry_kind, v_lot.printed_expiry,
      v_lot.printed_best_before, v_lot.sell_through_on, v_lot.date_evidence_reference)
      is distinct from (v_supplier, p_units, p_expiry_kind, p_printed_expiry,
        p_printed_best_before, p_sell_through_on, v_reference) then
      raise exception 'request_conflict';
    end if;
    return v_lot.lot_id;
  end if;

  if v_catalog.requires_lot_dates and not v_dated then
    raise exception 'lot_dates_required';
  end if;
  v_now := clock_timestamp();
  if v_dated and p_sell_through_on < (v_now at time zone 'Asia/Kolkata')::date then
    raise exception 'lot_outside_sale_through';
  end if;

  if exists (
    select 1 from zooget_private.product_recalls r join zooget_private.inventory_lots l using (lot_id)
    where l.hub_slug = p_hub_slug and l.product_id = p_product_id
  ) then
    raise exception 'product_recall_hold';
  end if;
  if v_catalog.enabled or v_catalog.available_units <> 0
    or not exists (select 1 from zooget_private.products p where p.id = p_product_id and p.enabled)
    or zooget_private.reserved_units(p_hub_slug, p_product_id, v_now) > 0
    or exists (
      select 1 from zooget_private.checkout_orders o where o.hub_slug = p_hub_slug
        and o.status not in ('delivered','cancelled')
        and o.items @> jsonb_build_array(jsonb_build_object('product_id', p_product_id))
    ) then
    raise exception 'lot_not_eligible';
  end if;

  update zooget_private.inventory_lots l set retired_at = v_now
  where l.hub_slug = p_hub_slug and l.product_id = p_product_id and l.retired_at is null;
  insert into zooget_private.inventory_lots
    (hub_slug, product_id, lot_code, supplier, received_units, received_at, received_by,
      expiry_kind, printed_expiry, printed_best_before, sell_through_on, date_evidence_reference, date_verified_at, date_verified_by)
  values (p_hub_slug, p_product_id, v_code, v_supplier, p_units, v_now, auth.uid(),
    p_expiry_kind, p_printed_expiry, p_printed_best_before, p_sell_through_on, v_reference,
    case when v_dated then v_now end, case when v_dated then auth.uid() end)
  returning * into v_lot;

  update zooget_private.hub_catalog c set enabled = true, available_units = p_units,
    requires_lot_dates = c.requires_lot_dates or v_dated
  where c.hub_slug = p_hub_slug and c.product_id = p_product_id;

  return v_lot.lot_id;
end;
$$;

create or replace function zooget_private.receive_inventory_lot_v1(
  p_hub_slug text, p_product_id uuid, p_lot_code text, p_supplier text, p_units integer
)
returns table (lot_id uuid, product_id uuid, product_name text, lot_code text, supplier text,
  received_units integer, received_at timestamptz, active boolean, storefront_enabled boolean,
  available_units integer, recall_id uuid, recall_reason text, recalled_at timestamptz, quarantined_units integer)
language plpgsql security definer set search_path = '' as $$
declare
  v_lot_id uuid;
begin
  v_lot_id := zooget_private.receive_catalog_inventory_lot(p_hub_slug, p_product_id, p_lot_code, p_supplier, p_units,
    null, null, null, null, null);
  return query select s.lot_id, s.product_id, s.product_name, s.lot_code, s.supplier,
    s.received_units, s.received_at, s.active, s.storefront_enabled, s.available_units,
    s.recall_id, s.recall_reason, s.recalled_at, s.quarantined_units
  from zooget_private.recall_lot_summary s where s.lot_id = v_lot_id;
end;
$$;

create function zooget_private.receive_catalog_inventory_lot_snapshot(
  p_pilot boolean, p_hub_slug text, p_product_id uuid, p_lot_code text, p_supplier text, p_units integer,
  p_expiry_kind text, p_printed_expiry text, p_printed_best_before text, p_sell_through_on date, p_date_evidence_reference text
)
returns setof zooget_private.inventory_lot_date_snapshot language plpgsql set search_path = '' as $$
declare
  v_lot_id uuid;
begin
  perform zooget_private.require_lot_environment(p_pilot, p_hub_slug);
  v_lot_id := zooget_private.receive_catalog_inventory_lot(p_hub_slug, p_product_id, p_lot_code, p_supplier, p_units,
    p_expiry_kind, p_printed_expiry, p_printed_best_before, p_sell_through_on, p_date_evidence_reference);
  return query select s.* from zooget_private.inventory_lot_date_snapshot s where s.lot_id = v_lot_id;
end;
$$;

create function public.receive_inventory_lot_v2(
  p_hub_slug text, p_product_id uuid, p_lot_code text, p_supplier text, p_units integer,
  p_expiry_kind text, p_printed_expiry text, p_printed_best_before text, p_sell_through_on date, p_date_evidence_reference text
)
returns setof zooget_private.inventory_lot_date_snapshot language sql security definer set search_path = '' as $$
  select * from zooget_private.receive_catalog_inventory_lot_snapshot(false, p_hub_slug, p_product_id, p_lot_code,
    p_supplier, p_units, p_expiry_kind, p_printed_expiry, p_printed_best_before, p_sell_through_on, p_date_evidence_reference);
$$;

create function public.receive_pilot_inventory_lot_v2(
  p_hub_slug text, p_product_id uuid, p_lot_code text, p_supplier text, p_units integer,
  p_expiry_kind text, p_printed_expiry text, p_printed_best_before text, p_sell_through_on date, p_date_evidence_reference text
)
returns setof zooget_private.inventory_lot_date_snapshot language sql security definer set search_path = '' as $$
  select * from zooget_private.receive_catalog_inventory_lot_snapshot(true, p_hub_slug, p_product_id, p_lot_code,
    p_supplier, p_units, p_expiry_kind, p_printed_expiry, p_printed_best_before, p_sell_through_on, p_date_evidence_reference);
$$;

create function zooget_private.inventory_lot_date_roster(p_hub_slug text, p_pilot boolean)
returns setof zooget_private.inventory_lot_date_snapshot language plpgsql stable set search_path = '' as $$
begin
  perform zooget_private.require_lot_environment(p_pilot, p_hub_slug);
  if not public.admin_hub_access_v1(p_hub_slug) then raise exception 'forbidden'; end if;
  return query select s.* from zooget_private.inventory_lot_date_snapshot s
  join zooget_private.inventory_lots l on l.lot_id = s.lot_id
  where l.hub_slug = p_hub_slug
  order by s.recall_id is not null desc, (s.active and s.date_status = 'cutoff_passed') desc,
    s.active desc, s.received_at desc, s.lot_id desc
  limit 50;
end;
$$;

create function public.hub_recall_lots_v2(p_hub_slug text)
returns setof zooget_private.inventory_lot_date_snapshot language sql stable security definer set search_path = '' as $$
  select * from zooget_private.inventory_lot_date_roster(p_hub_slug, false);
$$;

create function public.hub_pilot_recall_lots_v2(p_hub_slug text)
returns setof zooget_private.inventory_lot_date_snapshot language sql stable security definer set search_path = '' as $$
  select * from zooget_private.inventory_lot_date_roster(p_hub_slug, true);
$$;

create function public.quarantine_inventory_lot_v1(p_hub_slug text, p_lot_id uuid, p_counted_units integer, p_reference text)
returns setof zooget_private.inventory_lot_date_snapshot
language plpgsql security definer set search_path = '' as $$
declare
  v_catalog zooget_private.hub_catalog%rowtype;
  v_lot zooget_private.inventory_lots%rowtype;
  v_reference text := btrim(p_reference);
  v_now timestamptz;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);
  if p_lot_id is null or (p_counted_units >= 0) is not true
    or (v_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true then
    raise exception 'invalid_inventory_lot_dates';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Lot quarantine requires READ COMMITTED isolation';
  end if;

  select c.* into v_catalog from zooget_private.hub_catalog c
  join zooget_private.inventory_lots l using (hub_slug, product_id)
  where c.hub_slug = p_hub_slug and l.lot_id = p_lot_id for update of c;
  if not found then raise exception 'lot_not_eligible'; end if;
  select l.* into strict v_lot from zooget_private.inventory_lots l where l.lot_id = p_lot_id;
  if v_lot.date_quarantined_at is not null then
    if (v_lot.date_quarantined_units, v_lot.date_quarantine_reference) is distinct from (p_counted_units, v_reference) then
      raise exception 'request_conflict';
    end if;
  else
    if v_lot.retired_at is not null then raise exception 'lot_not_eligible'; end if;
    if exists (select 1 from zooget_private.product_recalls r where r.lot_id = p_lot_id) then
      raise exception 'product_recall_hold';
    end if;
    v_now := clock_timestamp();
    if v_lot.sell_through_on is null or zooget_private.lot_date_saleable(v_lot, v_now) then
      raise exception 'lot_date_not_expired';
    end if;
    update zooget_private.inventory_lots l
      set date_quarantined_at = v_now, date_quarantined_by = auth.uid(), date_quarantine_reference = v_reference,
        date_quarantined_units = p_counted_units, date_quarantine_recorded_units = v_catalog.available_units
      where l.lot_id = p_lot_id;
    update zooget_private.hub_catalog c set enabled = false, available_units = 0
      where c.hub_slug = p_hub_slug and c.product_id = v_catalog.product_id;
  end if;
  return query select s.* from zooget_private.inventory_lot_date_snapshot s where s.lot_id = p_lot_id;
end;
$$;

revoke all on zooget_private.inventory_lot_date_snapshot from public, anon, authenticated, service_role;
revoke all on function zooget_private.printed_lot_date_end(text),
  zooget_private.lot_date_saleable(zooget_private.inventory_lots,timestamptz),
  zooget_private.catalog_lot_date_available(text,uuid,timestamptz),
  zooget_private.receive_catalog_inventory_lot(text,uuid,text,text,integer,text,text,text,date,text),
  zooget_private.receive_catalog_inventory_lot_snapshot(boolean,text,uuid,text,text,integer,text,text,text,date,text),
  zooget_private.inventory_lot_date_roster(text,boolean), public.storefront_catalog_v5(text),
  public.receive_inventory_lot_v2(text,uuid,text,text,integer,text,text,text,date,text),
  public.receive_pilot_inventory_lot_v2(text,uuid,text,text,integer,text,text,text,date,text),
  public.hub_recall_lots_v2(text), public.hub_pilot_recall_lots_v2(text), public.quarantine_inventory_lot_v1(text,uuid,integer,text)
  from public, anon, authenticated, service_role;
grant execute on function public.storefront_catalog_v5(text) to anon, authenticated;
grant execute on function public.receive_inventory_lot_v2(text,uuid,text,text,integer,text,text,text,date,text),
  public.receive_pilot_inventory_lot_v2(text,uuid,text,text,integer,text,text,text,date,text),
  public.hub_recall_lots_v2(text), public.hub_pilot_recall_lots_v2(text), public.quarantine_inventory_lot_v1(text,uuid,integer,text)
  to authenticated;
