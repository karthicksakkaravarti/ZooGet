create table zooget_private.pilot_pricing_policies (
  revision uuid primary key default gen_random_uuid(),
  hub_slug text not null references zooget_private.hubs (slug) check (hub_slug = 'ramanathapuram-city-center'),
  active boolean not null default false,
  delivery_fee_paise bigint not null check (delivery_fee_paise between 0 and 9007199254740991),
  delivery_included_tax_paise bigint not null check (delivery_included_tax_paise between 0 and delivery_fee_paise),
  delivery_additional_tax_paise bigint not null check (delivery_additional_tax_paise between 0 and 9007199254740991),
  approval_reference text not null check (approval_reference = btrim(approval_reference)
    and char_length(approval_reference) between 3 and 160 and approval_reference !~ '[[:cntrl:]]'),
  approved_at timestamptz not null default clock_timestamp() check (isfinite(approved_at))
);

create unique index pilot_pricing_policies_one_active_idx
  on zooget_private.pilot_pricing_policies (hub_slug) where active;

-- Finance records amounts for the exact listed unit price. A changed price needs a new approved entry.
create table zooget_private.pilot_product_prices (
  pricing_revision uuid not null references zooget_private.pilot_pricing_policies (revision),
  product_id uuid not null references zooget_private.products (id),
  unit_price_paise integer not null check (unit_price_paise > 0),
  included_tax_paise integer not null check (included_tax_paise between 0 and unit_price_paise),
  additional_tax_paise integer not null check (additional_tax_paise >= 0),
  primary key (pricing_revision, product_id)
);

create table zooget_private.pilot_checkout_quotes (
  quote_id uuid primary key default gen_random_uuid(),
  -- Like the payment ledger, quote amounts can survive removal of an account's address and hold.
  reservation_id uuid not null unique,
  pricing_revision uuid not null references zooget_private.pilot_pricing_policies (revision),
  merchandise_paise bigint not null check (merchandise_paise between 1 and 9007199254740991),
  delivery_fee_paise bigint not null check (delivery_fee_paise between 0 and 9007199254740991),
  delivery_included_tax_paise bigint not null check (delivery_included_tax_paise between 0 and delivery_fee_paise),
  delivery_additional_tax_paise bigint not null check (delivery_additional_tax_paise >= 0),
  included_tax_paise bigint not null check (included_tax_paise between delivery_included_tax_paise
    and merchandise_paise + delivery_fee_paise),
  additional_tax_paise bigint not null check (additional_tax_paise >= delivery_additional_tax_paise),
  payable_paise bigint generated always as (merchandise_paise + delivery_fee_paise + additional_tax_paise) stored
    check (payable_paise between 100 and 9007199254740991),
  items jsonb not null check (jsonb_typeof(items) = 'array' and jsonb_array_length(items) between 1 and 50),
  expires_at timestamptz not null check (isfinite(expires_at)),
  accepted_at timestamptz check (isfinite(accepted_at) and accepted_at < expires_at),
  unique (quote_id, reservation_id)
);

alter table zooget_private.pilot_pricing_policies enable row level security;
alter table zooget_private.pilot_product_prices enable row level security;
alter table zooget_private.pilot_checkout_quotes enable row level security;
revoke all on table zooget_private.pilot_pricing_policies, zooget_private.pilot_product_prices,
  zooget_private.pilot_checkout_quotes from public, anon, authenticated, service_role;

alter table zooget_private.checkout_payments add column pilot_quote_id uuid,
  add foreign key (pilot_quote_id, reservation_id)
    references zooget_private.pilot_checkout_quotes (quote_id, reservation_id),
  add constraint checkout_payments_pilot_quote_mode_check check (not razorpay_test or pilot_quote_id is null);

-- The provider minimum applies to the charged total. The order subtotal is the item line sum.
alter table zooget_private.checkout_orders drop constraint checkout_orders_subtotal_paise_check,
  add constraint checkout_orders_subtotal_paise_check check (subtotal_paise > 0);

create function zooget_private.reject_pricing_revision_edit()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'pricing_revision_immutable';
end;
$$;

create trigger guard_pilot_pricing_terms before update of revision, hub_slug, delivery_fee_paise,
  delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference, approved_at
  on zooget_private.pilot_pricing_policies for each row execute function zooget_private.reject_pricing_revision_edit();

create trigger guard_pilot_product_pricing before update or delete on zooget_private.pilot_product_prices
  for each row execute function zooget_private.reject_pricing_revision_edit();

create function zooget_private.require_unpublished_pricing_products()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_active boolean;
begin
  select p.active into strict v_active from zooget_private.pilot_pricing_policies p
  where p.revision = new.pricing_revision for share;
  if v_active or exists (
    select 1 from zooget_private.pilot_checkout_quotes q where q.pricing_revision = new.pricing_revision
  ) then
    raise exception 'pricing_revision_immutable';
  end if;
  return new;
end;
$$;

create trigger guard_pilot_product_pricing_insert before insert on zooget_private.pilot_product_prices
  for each row execute function zooget_private.require_unpublished_pricing_products();

-- Customer consent is the only field that can be updated. The derived payable amount cannot be supplied.
create trigger guard_pilot_quote_terms before update of quote_id, reservation_id, pricing_revision,
  merchandise_paise, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise,
  included_tax_paise, additional_tax_paise, items, expires_at
  on zooget_private.pilot_checkout_quotes for each row execute function zooget_private.reject_pricing_revision_edit();

create function zooget_private.guard_pilot_quote_acceptance()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.accepted_at is not null or new.accepted_at is null then
    raise exception 'quote_immutable';
  end if;
  return new;
end;
$$;

create trigger guard_pilot_quote_acceptance before update of accepted_at on zooget_private.pilot_checkout_quotes
  for each row execute function zooget_private.guard_pilot_quote_acceptance();

create function zooget_private.lock_pilot_quote_reservation(p_reservation_id uuid)
returns zooget_private.checkout_reservations
language plpgsql
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_reservation zooget_private.checkout_reservations%rowtype;
begin
  if v_user_id is null then raise insufficient_privilege using message = 'Authentication required'; end if;
  if p_reservation_id is null then raise exception 'invalid_request'; end if;
  if not zooget_private.production_pilot_is_designated() then raise exception 'checkout_closed'; end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 912610));
  select r.* into v_reservation from zooget_private.checkout_reservations r
  where r.id = p_reservation_id and r.user_id = v_user_id for update;
  if not found then raise exception 'forbidden'; end if;
  return v_reservation;
end;
$$;

create function zooget_private.pilot_quote_payload(q zooget_private.pilot_checkout_quotes)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'quote_id', q.quote_id, 'reservation_id', q.reservation_id, 'pricing_revision', q.pricing_revision,
    'merchandise_paise', q.merchandise_paise, 'delivery_fee_paise', q.delivery_fee_paise,
    'included_tax_paise', q.included_tax_paise, 'additional_tax_paise', q.additional_tax_paise,
    'payable_paise', q.payable_paise, 'currency', 'INR', 'expires_at', q.expires_at, 'accepted_at', q.accepted_at
  );
$$;

create function public.customer_checkout_quote_v1(p_reservation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_policy zooget_private.pilot_pricing_policies%rowtype;
  v_quote zooget_private.pilot_checkout_quotes%rowtype;
  v_lines jsonb;
  v_matches integer;
  v_included bigint;
  v_additional bigint;
begin
  v_reservation := zooget_private.lock_pilot_quote_reservation(p_reservation_id);
  select q.* into v_quote from zooget_private.pilot_checkout_quotes q where q.reservation_id = v_reservation.id;
  if found then return zooget_private.pilot_quote_payload(v_quote); end if;

  if v_reservation.released_at is not null or v_reservation.expires_at <= clock_timestamp() then
    raise exception 'reservation_expired';
  end if;
  -- Use the same hub-first lock order as checkout and pricing approval.
  perform 1 from zooget_private.hubs h where h.slug = v_reservation.hub_slug for share;
  select p.* into v_policy from zooget_private.pilot_pricing_policies p
  where p.hub_slug = v_reservation.hub_slug and p.active for share;
  if not found then raise exception 'pricing_unavailable'; end if;

  select count(*), sum(t.included_tax_paise::bigint * i.quantity), sum(t.additional_tax_paise::bigint * i.quantity),
    jsonb_agg(jsonb_build_object('product_id', i.product_id, 'quantity', i.quantity,
      'unit_price_paise', i.unit_price_paise, 'included_tax_paise', t.included_tax_paise::bigint * i.quantity,
      'additional_tax_paise', t.additional_tax_paise::bigint * i.quantity) order by i.product_id)
  into v_matches, v_included, v_additional, v_lines
  from jsonb_to_recordset(v_reservation.items) i(product_id uuid, quantity integer, unit_price_paise integer)
  join zooget_private.pilot_product_prices t on t.pricing_revision = v_policy.revision
    and t.product_id = i.product_id and t.unit_price_paise = i.unit_price_paise;

  if v_matches <> jsonb_array_length(v_reservation.items) or v_matches = 0 then
    raise exception 'pricing_unavailable';
  end if;
  v_included := v_included + v_policy.delivery_included_tax_paise;
  v_additional := v_additional + v_policy.delivery_additional_tax_paise;
  if v_reservation.subtotal_paise + v_policy.delivery_fee_paise + v_additional not between 100 and 9007199254740991 then
    raise exception 'pricing_unavailable';
  end if;

  -- Eligibility is checked after acquiring pricing locks so waits cannot extend the offer.
  perform zooget_private.require_production_pilot_payment(v_reservation);
  insert into zooget_private.pilot_checkout_quotes (
    reservation_id, pricing_revision, merchandise_paise, delivery_fee_paise, delivery_included_tax_paise,
    delivery_additional_tax_paise, included_tax_paise, additional_tax_paise, items, expires_at
  ) values (
    v_reservation.id, v_policy.revision, v_reservation.subtotal_paise, v_policy.delivery_fee_paise,
    v_policy.delivery_included_tax_paise, v_policy.delivery_additional_tax_paise, v_included, v_additional,
    v_lines, v_reservation.expires_at
  ) returning * into v_quote;
  return zooget_private.pilot_quote_payload(v_quote);
end;
$$;

create function public.accept_checkout_quote_v1(p_reservation_id uuid, p_quote_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_quote zooget_private.pilot_checkout_quotes%rowtype;
  v_accepted_at timestamptz;
begin
  if p_quote_id is null then raise exception 'invalid_request'; end if;
  v_reservation := zooget_private.lock_pilot_quote_reservation(p_reservation_id);
  select q.* into v_quote from zooget_private.pilot_checkout_quotes q
  where q.reservation_id = v_reservation.id and q.quote_id = p_quote_id for update;
  if not found then raise exception 'quote_mismatch'; end if;
  if v_quote.accepted_at is not null then return zooget_private.pilot_quote_payload(v_quote); end if;

  perform zooget_private.require_production_pilot_payment(v_reservation);
  v_accepted_at := clock_timestamp();
  if v_accepted_at >= v_quote.expires_at then raise exception 'reservation_expired'; end if;
  update zooget_private.pilot_checkout_quotes q set accepted_at = v_accepted_at
  where q.quote_id = p_quote_id returning * into v_quote;
  return zooget_private.pilot_quote_payload(v_quote);
end;
$$;

create function zooget_private.require_accepted_pilot_quote(p_reservation_id uuid)
returns zooget_private.pilot_checkout_quotes
language plpgsql
set search_path = ''
as $$
declare
  v_quote zooget_private.pilot_checkout_quotes%rowtype;
begin
  select q.* into v_quote from zooget_private.pilot_checkout_quotes q
  where q.reservation_id = p_reservation_id and q.accepted_at is not null for share;
  if not found then raise exception 'quote_required'; end if;
  if v_quote.expires_at <= clock_timestamp() then raise exception 'reservation_expired'; end if;
  return v_quote;
end;
$$;

revoke all on function zooget_private.reject_pricing_revision_edit(),
  zooget_private.require_unpublished_pricing_products(), zooget_private.guard_pilot_quote_acceptance(),
  zooget_private.lock_pilot_quote_reservation(uuid),
  zooget_private.pilot_quote_payload(zooget_private.pilot_checkout_quotes),
  zooget_private.require_accepted_pilot_quote(uuid), public.customer_checkout_quote_v1(uuid),
  public.accept_checkout_quote_v1(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.customer_checkout_quote_v1(uuid), public.accept_checkout_quote_v1(uuid, uuid)
  to authenticated;

create or replace function public.prepare_checkout_payment_v1(p_user_id uuid, p_reservation_id uuid)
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
  v_quote zooget_private.pilot_checkout_quotes%rowtype;
  v_amount_paise bigint;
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

  v_amount_paise := v_reservation.subtotal_paise;

  if (v_status is null or v_status = 'pending')
    and (v_reservation.released_at is not null or v_reservation.expires_at <= clock_timestamp()) then
    raise exception 'reservation_expired';
  end if;

  if v_status is null or v_status = 'pending' then
    if zooget_private.production_pilot_is_designated() then
      if exists (
        select 1 from zooget_private.checkout_payments p
        where p.reservation_id = p_reservation_id and p.razorpay_test
      ) then
        raise exception 'forbidden';
      end if;
      -- This path can present a pending attempt for payment, even when it already
      -- has a provider order. Owner status and capture use independent entry points.
      perform zooget_private.require_production_pilot_payment(v_reservation);
      v_quote := zooget_private.require_accepted_pilot_quote(p_reservation_id);
      v_amount_paise := v_quote.payable_paise;
      if v_quote.merchandise_paise is distinct from v_reservation.subtotal_paise or (
        v_status = 'pending' and not exists (
          select 1 from zooget_private.checkout_payments p
          where p.reservation_id = p_reservation_id and p.pilot_quote_id = v_quote.quote_id
            and p.amount_paise = v_amount_paise and p.currency = 'INR'
        )
      ) then
        raise exception 'payment_mismatch';
      end if;
    else
      perform zooget_private.require_checkout_recall_clear(p_reservation_id, v_reservation.hub_slug);
    end if;
  end if;

  if v_status is null then
    if v_amount_paise < 100 then
      raise exception 'payment_amount_below_minimum';
    end if;

    insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, pilot_quote_id)
    values (p_reservation_id, 'ZG-' || replace(p_reservation_id::text, '-', ''), v_amount_paise, v_quote.quote_id);
  end if;

  return query select * from zooget_private.checkout_payment_result(p_reservation_id);
end;
$$;

create or replace function public.bind_checkout_payment_v1(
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
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_payment zooget_private.checkout_payments%rowtype;
  v_quote zooget_private.pilot_checkout_quotes%rowtype;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));

  select r.* into v_reservation from zooget_private.checkout_reservations r
  where r.id = p_reservation_id and r.user_id = p_user_id
  for key share;

  if not found then
    return;
  end if;

  select p.* into v_payment from zooget_private.checkout_payments p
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
    -- Razorpay order creation happens between two RPCs. A pause that wins this lock
    -- prevents the new binding and keeps its provider order out of the start response.
    if zooget_private.production_pilot_is_designated() then
      if v_payment.razorpay_test or p_provider_order_id !~ '^order_[A-Za-z0-9]{1,64}$' then
        raise exception 'forbidden';
      end if;
      perform zooget_private.require_production_pilot_payment(v_reservation);
      v_quote := zooget_private.require_accepted_pilot_quote(p_reservation_id);
      if v_payment.pilot_quote_id is distinct from v_quote.quote_id or v_payment.amount_paise <> v_quote.payable_paise
        or v_payment.currency <> 'INR' then
        raise exception 'payment_mismatch';
      end if;
    elsif v_payment.razorpay_test then
      perform 1 from zooget_private.hubs h
      where h.slug = v_reservation.hub_slug and h.enabled and h.checkout_enabled
      for share;
      if not found then
        raise exception 'checkout_closed';
      end if;
      if v_reservation.released_at is not null or v_reservation.expires_at <= clock_timestamp() then
        raise exception 'reservation_expired';
      end if;
      perform zooget_private.require_checkout_recall_clear(p_reservation_id, v_reservation.hub_slug);
    end if;

    begin
      update zooget_private.checkout_payments p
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

-- Checkout callers hold catalog locks while checking the active batch and recall records.
create function zooget_private.pilot_managed_lots_ready(p_hub_slug text, p_items jsonb)
returns boolean
language sql
stable
set search_path = ''
as $$
  select not exists (
    select 1
    from jsonb_to_recordset(p_items) i(product_id uuid)
    join zooget_private.inventory_lots l on l.hub_slug = p_hub_slug and l.product_id = i.product_id
    left join zooget_private.product_recalls r on r.lot_id = l.lot_id
    group by i.product_id
    having count(*) filter (where l.retired_at is null) <> 1 or bool_or(r.lot_id is not null)
  );
$$;

revoke all on function zooget_private.pilot_managed_lots_ready(text, jsonb)
  from public, anon, authenticated, service_role;

create or replace function zooget_private.capture_order_lots()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- Canonical checkout still holds its catalog locks when it inserts the accepted order.
  if exists (
    select 1 from zooget_private.checkout_payments p
    where p.reservation_id = new.reservation_id and p.pilot_quote_id is not null
  ) and not zooget_private.pilot_managed_lots_ready(new.hub_slug, new.items) then
    raise exception 'lot_not_eligible';
  end if;

  insert into zooget_private.order_inventory_lots (order_id, product_id, lot_id, quantity)
  select new.id, i.product_id, l.lot_id, i.quantity
  from jsonb_to_recordset(new.items) as i(product_id uuid, quantity integer)
  join zooget_private.inventory_lots l on l.hub_slug = new.hub_slug and l.product_id = i.product_id
    and l.retired_at is null;
  return new;
end;
$$;

create or replace function zooget_private.require_production_pilot_payment(p_reservation zooget_private.checkout_reservations)
returns void
language plpgsql
set search_path = ''
as $$
begin
  perform zooget_private.require_production_pilot_admission(
    p_reservation.hub_slug, p_reservation.user_id, p_reservation.latitude,
    p_reservation.longitude, p_reservation.checkout_window_id, p_reservation.id
  );
  if p_reservation.released_at is not null or p_reservation.expires_at <= clock_timestamp()
    or not zooget_private.pilot_managed_lots_ready(p_reservation.hub_slug, p_reservation.items) then
    raise exception 'reservation_expired';
  end if;
  if not exists (
    select 1 from zooget_private.checkout_delivery_addresses a where a.reservation_id = p_reservation.id
  ) then
    raise exception 'checkout_closed';
  end if;
end;
$$;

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

    if v_locked_count = jsonb_array_length(v_reservation.items) and v_reservation.expires_at > v_now then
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
