create table zooget_private.checkout_payments (
  -- Retain payment evidence when account deletion removes transient reservations.
  reservation_id uuid primary key,
  receipt text not null unique check (char_length(receipt) between 1 and 40),
  amount_paise bigint not null check (amount_paise >= 100),
  currency text not null default 'INR' check (currency = 'INR'),
  provider_order_id text unique,
  created_at timestamptz not null default clock_timestamp()
);

create table zooget_private.checkout_captures (
  provider_payment_id text primary key,
  reservation_id uuid not null references zooget_private.checkout_payments (reservation_id),
  amount_paise bigint not null check (amount_paise >= 100),
  currency text not null check (currency = 'INR'),
  disposition text not null check (disposition in ('confirmed', 'refund_required')),
  received_at timestamptz not null default clock_timestamp()
);

create index checkout_capture_reservation_idx on zooget_private.checkout_captures (reservation_id);
create unique index checkout_capture_confirmed_idx
  on zooget_private.checkout_captures (reservation_id) where disposition = 'confirmed';

create table zooget_private.checkout_orders (
  id uuid primary key default gen_random_uuid(),
  reservation_id uuid not null unique references zooget_private.checkout_payments (reservation_id),
  hub_slug text not null references zooget_private.hubs (slug),
  subtotal_paise bigint not null check (subtotal_paise >= 100),
  items jsonb not null,
  created_at timestamptz not null
);

alter table zooget_private.checkout_payments enable row level security;
alter table zooget_private.checkout_captures enable row level security;
alter table zooget_private.checkout_orders enable row level security;
revoke all on zooget_private.checkout_payments, zooget_private.checkout_captures, zooget_private.checkout_orders
  from public, anon, authenticated, service_role;

create function zooget_private.checkout_payment_result(p_reservation_id uuid)
returns table (
  reservation_id uuid, receipt text, amount_paise bigint, provider_order_id text, status text, order_id uuid
)
language sql
stable
set search_path = ''
as $$
  select p.reservation_id, p.receipt, p.amount_paise, p.provider_order_id,
    case when o.id is not null then 'confirmed'
      when exists (select 1 from zooget_private.checkout_captures as c where c.reservation_id = p.reservation_id)
      then 'refund_required'
      else 'pending'
    end,
    o.id
  from zooget_private.checkout_payments as p
  left join zooget_private.checkout_orders as o on o.reservation_id = p.reservation_id
  where p.reservation_id = p_reservation_id;
$$;

revoke all on function zooget_private.checkout_payment_result(uuid) from public, anon, authenticated, service_role;

create function public.prepare_checkout_payment_v1(p_user_id uuid, p_reservation_id uuid)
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

create function public.get_checkout_payment_v1(p_user_id uuid, p_reservation_id uuid)
returns table (
  reservation_id uuid, receipt text, amount_paise bigint, provider_order_id text, status text, order_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.*
  from zooget_private.checkout_payment_result(p_reservation_id) as p
  where exists (
    select 1 from zooget_private.checkout_reservations as r
    where r.id = p_reservation_id and r.user_id = p_user_id
  );
$$;

create function public.bind_checkout_payment_v1(
  p_user_id uuid, p_reservation_id uuid, p_provider_order_id text, p_amount_paise bigint, p_currency text
)
returns table (
  reservation_id uuid, receipt text, amount_paise bigint, provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_payment zooget_private.checkout_payments%rowtype;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));

  perform 1 from zooget_private.checkout_reservations as r
  where r.id = p_reservation_id and r.user_id = p_user_id
  for key share;

  if not found then
    return;
  end if;

  select p.* into v_payment from zooget_private.checkout_payments as p
  where p.reservation_id = p_reservation_id
  for update;

  if not found then
    return;
  end if;

  if (p_provider_order_id ~ '^[A-Za-z0-9_-]{1,100}$') is not true then
    raise exception 'invalid_provider_id';
  end if;

  if p_amount_paise is distinct from v_payment.amount_paise or p_currency is distinct from v_payment.currency then
    raise exception 'payment_mismatch';
  end if;

  if v_payment.provider_order_id is null then
    begin
      update zooget_private.checkout_payments as p
      set provider_order_id = p_provider_order_id
      where p.reservation_id = p_reservation_id;
    exception when unique_violation then
      raise exception 'payment_conflict';
    end;
  elsif v_payment.provider_order_id <> p_provider_order_id then
    raise exception 'payment_conflict';
  end if;

  return query select * from zooget_private.checkout_payment_result(p_reservation_id);
end;
$$;

create function public.record_checkout_capture_v1(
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

create function public.customer_orders_v1()
returns table (
  order_id uuid, reservation_id uuid, status text, subtotal_paise bigint, created_at timestamptz, items jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  select o.id, o.reservation_id, 'confirmed'::text, o.subtotal_paise, o.created_at, o.items
  from zooget_private.checkout_orders as o
  join zooget_private.checkout_reservations as r on r.id = o.reservation_id
  where r.user_id = auth.uid()
  order by o.created_at desc, o.id desc
  limit 25;
$$;

revoke all on function public.prepare_checkout_payment_v1(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.get_checkout_payment_v1(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.bind_checkout_payment_v1(uuid, uuid, text, bigint, text)
  from public, anon, authenticated, service_role;
revoke all on function public.record_checkout_capture_v1(text, text, bigint, text)
  from public, anon, authenticated, service_role;
revoke all on function public.customer_orders_v1() from public, anon, authenticated, service_role;

grant execute on function public.prepare_checkout_payment_v1(uuid, uuid) to service_role;
grant execute on function public.get_checkout_payment_v1(uuid, uuid) to service_role;
grant execute on function public.bind_checkout_payment_v1(uuid, uuid, text, bigint, text) to service_role;
grant execute on function public.record_checkout_capture_v1(text, text, bigint, text) to service_role;
grant execute on function public.customer_orders_v1() to authenticated;
