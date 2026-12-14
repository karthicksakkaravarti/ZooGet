create function zooget_private.checkout_items_within_lot_dates(
  p_hub_slug text, p_items jsonb, p_at timestamptz
)
returns boolean
language sql stable set search_path = '' as $$
  select not exists (
    select 1 from jsonb_to_recordset(p_items) i(product_id uuid)
    where zooget_private.catalog_lot_date_available(p_hub_slug, i.product_id, p_at) is not true
  );
$$;

create function zooget_private.require_checkout_reservation_lot_dates()
returns trigger
language plpgsql set search_path = '' as $$
begin
  -- reserve_checkout_v1 locks the basket before inserting a new hold.
  -- Its addressed v2 wrapper shares this path, and neither reinserts on replay.
  if not zooget_private.checkout_items_within_lot_dates(new.hub_slug, new.items, clock_timestamp()) then
    raise exception 'stock_unavailable';
  end if;
  return new;
end;
$$;

create trigger require_checkout_reservation_lot_dates
  before insert on zooget_private.checkout_reservations
  for each row execute function zooget_private.require_checkout_reservation_lot_dates();

create function zooget_private.locked_checkout_reservation_within_lot_dates(
  p_reservation_id uuid, p_hub_slug text
)
returns boolean
language plpgsql set search_path = '' as $$
declare
  v_now timestamptz;
begin
  -- Match reservation and payment-window locking before touching the basket.
  perform 1 from zooget_private.hubs h where h.slug = p_hub_slug for share;

  -- Sandbox prepare, bind, and capture share a transaction. Take the same exclusive
  -- basket locks as capture up front so the later capture need not upgrade them.
  perform 1 from zooget_private.checkout_reservation_items i
  join zooget_private.hub_catalog c on c.product_id = i.product_id and c.hub_slug = p_hub_slug
  where i.reservation_id = p_reservation_id
  order by c.product_id for update of c;

  v_now := clock_timestamp();
  return not exists (
    select 1 from zooget_private.checkout_reservation_items i
    where i.reservation_id = p_reservation_id
      and zooget_private.catalog_lot_date_available(p_hub_slug, i.product_id, v_now) is not true
  );
end;
$$;

create or replace function zooget_private.require_checkout_recall_clear(p_reservation_id uuid, p_hub_slug text)
returns void
language plpgsql set search_path = '' as $$
begin
  -- New staging prepares and paid quote, consent, prepare and bind share this gate.
  if not zooget_private.locked_checkout_reservation_within_lot_dates(p_reservation_id, p_hub_slug) then
    raise exception 'reservation_expired';
  end if;

  -- Read recalls in a fresh statement after waiting for the basket locks.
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

-- First bind also covers the legacy staging branch, which does not use the recall guard.
create function zooget_private.require_checkout_binding_lot_dates()
returns trigger
language plpgsql set search_path = '' as $$
begin
  if not zooget_private.locked_checkout_reservation_within_lot_dates(new.reservation_id, new.hub_slug) then
    raise exception 'reservation_expired';
  end if;
  return new;
end;
$$;

create trigger verify_checkout_binding_lot_dates
  before update of provider_order_id on zooget_private.checkout_payments
  for each row when (old.provider_order_id is null and new.provider_order_id is not null)
  execute function zooget_private.require_checkout_binding_lot_dates();

revoke all on function zooget_private.checkout_items_within_lot_dates(text, jsonb, timestamptz),
  zooget_private.require_checkout_reservation_lot_dates(),
  zooget_private.locked_checkout_reservation_within_lot_dates(uuid, text),
  zooget_private.require_checkout_binding_lot_dates()
  from public, anon, authenticated, service_role;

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
  v_quoted boolean;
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

  v_quoted := v_payment.pilot_quote_id is not null;
  if v_quoted and not exists (
    select 1 from zooget_private.pilot_checkout_quotes q
    where q.quote_id = v_payment.pilot_quote_id and q.reservation_id = v_reservation_id
      and q.accepted_at is not null and q.payable_paise = p_amount_paise
  ) then
    raise exception 'payment_mismatch';
  end if;
  if v_quoted and (
    v_payment.razorpay_test
    or p_provider_order_id collate "C" !~ '^order_[A-Za-z0-9]{1,64}$'
    or p_provider_payment_id collate "C" !~ '^pay_[A-Za-z0-9]{1,64}$'
  ) then
    raise exception 'invalid_provider_id';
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
        v_quoted
        or (v_payment.razorpay_test and p_provider_order_id ~ '^order_[A-Za-z0-9]{1,64}$'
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

    -- The provider charge is already recorded above. An out-of-date lot leaves it
    -- refundable without decrementing stock or attempting to create an order.
    if v_locked_count = jsonb_array_length(v_reservation.items) and v_reservation.expires_at > v_now
      and zooget_private.checkout_items_within_lot_dates(v_reservation.hub_slug, v_reservation.items, v_now) then
      select bool_and(c.available_units >= i.quantity) into v_enough_stock
      from zooget_private.checkout_reservation_items as i
      join zooget_private.hub_catalog as c on c.product_id = i.product_id and c.hub_slug = v_reservation.hub_slug
      where i.reservation_id = v_reservation_id;

      if v_enough_stock and (
        not v_quoted or zooget_private.pilot_managed_lots_ready(v_reservation.hub_slug, v_reservation.items)
      ) then
        update zooget_private.hub_catalog as c
        set available_units = c.available_units - i.quantity
        from zooget_private.checkout_reservation_items as i
        where i.reservation_id = v_reservation_id and c.hub_slug = v_reservation.hub_slug and c.product_id = i.product_id;

        insert into zooget_private.checkout_orders (reservation_id, hub_slug, subtotal_paise, items, created_at)
        values (v_reservation_id, v_reservation.hub_slug,
          case when v_quoted then v_reservation.subtotal_paise else v_payment.amount_paise end,
          v_reservation.items, v_now)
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

