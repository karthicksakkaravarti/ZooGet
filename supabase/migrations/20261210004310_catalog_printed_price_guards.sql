-- The disclosure editor holds the hub catalog row exclusively before calling this helper.
-- Read approvals and offers without taking their locks in reverse order.
create function zooget_private.check_active_catalog_mrp(
  p_hub_slug text, p_product_id uuid, p_printed_mrp_paise integer
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
begin
  if p_hub_slug is null or p_product_id is null or (p_printed_mrp_paise > 0) is not true then
    raise exception 'invalid_printed_price';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Printed price updates require READ COMMITTED isolation';
  end if;

  if exists (
    select 1 from zooget_private.hub_catalog c
    where c.hub_slug = p_hub_slug and c.product_id = p_product_id and c.price_paise > p_printed_mrp_paise
  ) or exists (
    select 1 from zooget_private.pilot_pricing_policies p
    join zooget_private.pilot_product_prices t on t.pricing_revision = p.revision
    where p.hub_slug = p_hub_slug and p.active and t.product_id = p_product_id
      and t.unit_price_paise::bigint + t.additional_tax_paise > p_printed_mrp_paise
  ) or exists (
    select 1 from zooget_private.checkout_reservation_items i
    join zooget_private.checkout_reservations r on r.id = i.reservation_id
    left join zooget_private.pilot_checkout_quotes q on q.reservation_id = r.id and q.expires_at > v_now
    where i.product_id = p_product_id and r.hub_slug = p_hub_slug
      and r.released_at is null and r.expires_at > v_now and (
        exists (
          select 1 from jsonb_to_recordset(r.items) l(product_id uuid, unit_price_paise bigint)
          where l.product_id = i.product_id and l.unit_price_paise > p_printed_mrp_paise
        ) or exists (
          select 1 from jsonb_to_recordset(q.items) l(
            product_id uuid, quantity integer, unit_price_paise bigint, additional_tax_paise bigint
          ) where l.product_id = i.product_id
            and l.unit_price_paise * l.quantity + l.additional_tax_paise > p_printed_mrp_paise::bigint * l.quantity
        )
      )
  ) then
    raise exception 'printed_price_conflict';
  end if;
end;
$$;

-- Check each SKU after the existing unpublished-revision guard and before the product FK locks
-- its row. The editor takes catalog then product locks. NOWAIT also bounds contention when
-- a bulk finance statement and a different catalog writer visit SKUs in different orders.
create function zooget_private.guard_new_pilot_printed_prices()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_mrp integer;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Pilot pricing requires READ COMMITTED isolation';
  end if;

  select c.printed_mrp_paise into v_mrp from zooget_private.pilot_pricing_policies p
  join zooget_private.hub_catalog c on c.hub_slug = p.hub_slug and c.product_id = new.product_id
  where p.revision = new.pricing_revision for share of c nowait;
  if new.unit_price_paise::bigint + new.additional_tax_paise > v_mrp then
    raise exception 'printed_price_conflict';
  end if;
  return new;
exception when lock_not_available then
  raise lock_not_available using message = 'Catalog price is being updated. Retry the pricing transaction.';
end;
$$;

create trigger guard_pilot_product_printed_price
  before insert on zooget_private.pilot_product_prices
  for each row execute function zooget_private.guard_new_pilot_printed_prices();

create function zooget_private.guard_active_pilot_printed_prices()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Pilot pricing requires READ COMMITTED isolation';
  end if;

  perform 1 from zooget_private.pilot_product_prices t
  join zooget_private.hub_catalog c on c.hub_slug = new.hub_slug and c.product_id = t.product_id
  where t.pricing_revision = new.revision order by c.product_id for share of c nowait;

  -- A disclosure could have been verified after these immutable price rows were drafted.
  if exists (
    select 1 from zooget_private.pilot_product_prices t
    join zooget_private.hub_catalog c on c.hub_slug = new.hub_slug and c.product_id = t.product_id
    where t.pricing_revision = new.revision
      and t.unit_price_paise::bigint + t.additional_tax_paise > c.printed_mrp_paise
  ) then
    raise exception 'printed_price_conflict';
  end if;
  return new;
exception when lock_not_available then
  raise lock_not_available using message = 'Catalog price is being updated. Retry the pricing transaction.';
end;
$$;

create trigger guard_active_pilot_printed_prices
  before update of active on zooget_private.pilot_pricing_policies
  for each row when (new.active and not old.active) execute function zooget_private.guard_active_pilot_printed_prices();

create function zooget_private.guard_pilot_quote_printed_prices()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_hub_slug text;
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_now timestamptz;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Pilot quotes require READ COMMITTED isolation';
  end if;

  select p.hub_slug into v_hub_slug from zooget_private.pilot_pricing_policies p
  where p.revision = new.pricing_revision;

  -- Quote creation needs this lock even for products without lot tracking or recorded MRP.
  perform 1 from jsonb_to_recordset(new.items) l(product_id uuid)
  join zooget_private.hub_catalog c on c.hub_slug = v_hub_slug and c.product_id = l.product_id
  order by c.product_id for share of c;

  if new.accepted_at is null then
    select r.* into v_reservation from zooget_private.checkout_reservations r
    where r.id = new.reservation_id and r.hub_slug = v_hub_slug;
    if found then
      v_now := clock_timestamp();
      if new.expires_at <= v_now or v_reservation.expires_at <= v_now or v_reservation.released_at is not null
        or not zooget_private.pilot_managed_lots_ready(v_hub_slug, v_reservation.items) then
        raise exception 'reservation_expired';
      end if;
      -- A schedule can close while this quote waits for a catalog writer.
      if not exists (
        select 1 from zooget_private.staging_checkout_windows w
        where w.window_id = v_reservation.checkout_window_id and w.hub_slug = v_hub_slug
          and w.cancelled_at is null and w.starts_at <= v_now and v_now < w.ends_at
      ) then
        raise exception 'checkout_closed';
      end if;
    end if;
  end if;

  if exists (
    select 1 from jsonb_to_recordset(new.items) l(
      product_id uuid, quantity integer, unit_price_paise bigint, additional_tax_paise bigint
    ) join zooget_private.hub_catalog c on c.hub_slug = v_hub_slug and c.product_id = l.product_id
    where c.printed_mrp_paise is not null and (
      l.quantity > 0 and l.unit_price_paise > 0 and l.additional_tax_paise >= 0
      and l.unit_price_paise * l.quantity + l.additional_tax_paise <= c.printed_mrp_paise::bigint * l.quantity
    ) is not true
  ) then
    raise exception 'pricing_unavailable';
  end if;
  return new;
end;
$$;

create trigger guard_pilot_quote_printed_prices
  before insert on zooget_private.pilot_checkout_quotes
  for each row execute function zooget_private.guard_pilot_quote_printed_prices();

revoke all on function zooget_private.check_active_catalog_mrp(text, uuid, integer),
  zooget_private.guard_new_pilot_printed_prices(), zooget_private.guard_active_pilot_printed_prices(),
  zooget_private.guard_pilot_quote_printed_prices() from public, anon, authenticated, service_role;
