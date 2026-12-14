-- The production Edge functions only use these quote-scoped service-role entry points.
-- Existing staging preparation, binding, and capture entry points retain their contracts.
create function zooget_private.lock_pilot_payment_reservation(
  p_user_id uuid, p_reservation_id uuid, p_quote_id uuid
)
returns zooget_private.checkout_reservations
language plpgsql
set search_path = ''
as $$
declare
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_quote zooget_private.pilot_checkout_quotes%rowtype;
begin
  -- Serialize with the canonical reservation, quote, payment and capture transactions.
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));
  select r.* into v_reservation from zooget_private.checkout_reservations r
  where r.id = p_reservation_id and r.user_id = p_user_id and r.hub_slug = 'ramanathapuram-city-center'
  for update;
  if not found then return null; end if;

  select q.* into v_quote from zooget_private.pilot_checkout_quotes q
  where q.reservation_id = p_reservation_id for share;
  if not found or v_quote.accepted_at is null then raise exception 'quote_required'; end if;
  if v_quote.quote_id <> p_quote_id then raise exception 'quote_mismatch'; end if;
  if v_quote.merchandise_paise <> v_reservation.subtotal_paise then raise exception 'payment_mismatch'; end if;

  -- Refuse to adopt any incompatible existing payment for this reservation.
  if exists (
    select 1 from zooget_private.checkout_payments p where p.reservation_id = p_reservation_id
      and (p.pilot_quote_id is distinct from p_quote_id or p.razorpay_test
        or p.hub_slug is distinct from v_reservation.hub_slug or p.amount_paise <> v_quote.payable_paise
        or p.currency <> 'INR' or (p.provider_order_id is not null
          and p.provider_order_id collate "C" !~ '^order_[A-Za-z0-9]{1,64}$'))
  ) then
    raise exception 'payment_mismatch';
  end if;

  return v_reservation;
end;
$$;

create function zooget_private.pilot_payment_result(p_reservation_id uuid, p_quote_id uuid, p_merchandise_paise bigint)
returns table (
  reservation_id uuid, quote_id uuid, receipt text, amount_paise bigint, currency text,
  provider_order_id text, status text, order_id uuid
)
language sql
stable
set search_path = ''
as $$
  select a.reservation_id, q.quote_id, a.receipt, a.amount_paise, p.currency, a.provider_order_id, a.status, a.order_id
  from zooget_private.checkout_payments p
  join zooget_private.pilot_checkout_quotes q on q.quote_id = p.pilot_quote_id and q.reservation_id = p.reservation_id
  cross join lateral zooget_private.checkout_payment_result(p.reservation_id) a
  where p.reservation_id = p_reservation_id and p.hub_slug = 'ramanathapuram-city-center' and not p.razorpay_test
    and q.quote_id = p_quote_id and q.accepted_at is not null and q.merchandise_paise = p_merchandise_paise
    and q.payable_paise = p.amount_paise and p.currency = 'INR'
    and (p.provider_order_id is null or p.provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$');
$$;

create function public.pilot_checkout_payment_attempt_v1(
  p_user_id uuid, p_reservation_id uuid, p_quote_id uuid, p_prepare boolean
)
returns table (
  reservation_id uuid, quote_id uuid, receipt text, amount_paise bigint, currency text,
  provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reservation zooget_private.checkout_reservations%rowtype;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'checkout_closed'; end if;
  if p_user_id is null or p_reservation_id is null or p_quote_id is null or p_prepare is null then
    raise exception 'invalid_request';
  end if;

  if not p_prepare then
    -- A bound attempt remains visible to its owner after intake stops or its hold expires.
    return query
      select a.* from zooget_private.checkout_reservations r
      cross join lateral zooget_private.pilot_payment_result(r.id, p_quote_id, r.subtotal_paise) a
      where r.id = p_reservation_id and r.user_id = p_user_id and r.hub_slug = 'ramanathapuram-city-center'
        and a.provider_order_id is not null;
    return;
  end if;

  v_reservation := zooget_private.lock_pilot_payment_reservation(p_user_id, p_reservation_id, p_quote_id);
  if v_reservation.id is null then return; end if;

  -- Canonical preparation revalidates intake for new and pending attempts and safely replays settled attempts.
  perform * from public.prepare_checkout_payment_v1(p_user_id, p_reservation_id);

  return query select a.* from zooget_private.pilot_payment_result(
    p_reservation_id, p_quote_id, v_reservation.subtotal_paise) a;
end;
$$;

create function public.pilot_bind_checkout_payment_v1(
  p_user_id uuid, p_reservation_id uuid, p_quote_id uuid, p_provider_order_id text
)
returns table (
  reservation_id uuid, quote_id uuid, receipt text, amount_paise bigint, currency text,
  provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_payment record;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'checkout_closed'; end if;
  if p_user_id is null or p_reservation_id is null or p_quote_id is null then raise exception 'invalid_request'; end if;
  if (p_provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$') is not true then
    raise exception 'invalid_provider_id';
  end if;

  v_reservation := zooget_private.lock_pilot_payment_reservation(p_user_id, p_reservation_id, p_quote_id);
  if v_reservation.id is null then return; end if;

  select a.amount_paise, a.currency into v_payment
  from zooget_private.pilot_payment_result(p_reservation_id, p_quote_id, v_reservation.subtotal_paise) a;
  if not found then return; end if;

  -- The existing transaction rechecks admission, invitation and hold only on first binding.
  perform * from public.bind_checkout_payment_v1(
    p_user_id, p_reservation_id, p_provider_order_id, v_payment.amount_paise, v_payment.currency);
  return query select a.* from zooget_private.pilot_payment_result(
    p_reservation_id, p_quote_id, v_reservation.subtotal_paise) a;
end;
$$;

create function public.pilot_record_checkout_capture_v1(
  p_provider_order_id text, p_provider_payment_id text, p_amount_paise bigint, p_currency text
)
returns table (
  reservation_id uuid, quote_id uuid, receipt text, amount_paise bigint, currency text,
  provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quote_id uuid;
  v_currency text;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'checkout_closed'; end if;
  if (p_provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$'
    and p_provider_payment_id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$') is not true then
    raise exception 'invalid_provider_id';
  end if;

  -- The payment and consented quote survive reservation deletion for refund review.
  -- The canonical transaction acquires the advisory and row locks in its normal order.
  select q.quote_id, p.currency into v_quote_id, v_currency
  from zooget_private.checkout_payments p
  join zooget_private.pilot_checkout_quotes q on q.quote_id = p.pilot_quote_id and q.reservation_id = p.reservation_id
  left join zooget_private.checkout_reservations r on r.id = p.reservation_id
  where p.provider_order_id = p_provider_order_id and p.hub_slug = 'ramanathapuram-city-center' and not p.razorpay_test
    and q.accepted_at is not null and q.payable_paise = p.amount_paise and p.currency = 'INR'
    and (r.id is null or (r.hub_slug = p.hub_slug and r.subtotal_paise = q.merchandise_paise));
  if not found then return; end if;

  -- Keep the outcome of this provider payment, including an extra capture requiring a refund.
  return query
    select a.reservation_id, v_quote_id, a.receipt, a.amount_paise, v_currency, a.provider_order_id, a.status, a.order_id
    from public.record_checkout_capture_v1(p_provider_order_id, p_provider_payment_id, p_amount_paise, p_currency) a;
end;
$$;

revoke all on function zooget_private.lock_pilot_payment_reservation(uuid, uuid, uuid),
  zooget_private.pilot_payment_result(uuid, uuid, bigint), public.pilot_checkout_payment_attempt_v1(uuid, uuid, uuid, boolean),
  public.pilot_bind_checkout_payment_v1(uuid, uuid, uuid, text),
  public.pilot_record_checkout_capture_v1(text, text, bigint, text)
  from public, anon, authenticated, service_role;
grant execute on function public.pilot_checkout_payment_attempt_v1(uuid, uuid, uuid, boolean),
  public.pilot_bind_checkout_payment_v1(uuid, uuid, uuid, text),
  public.pilot_record_checkout_capture_v1(text, text, bigint, text) to service_role;
