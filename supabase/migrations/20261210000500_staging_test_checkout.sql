create table zooget_private.staging_checkout_testers (
  user_id uuid primary key references auth.users(id) on delete cascade
);

alter table zooget_private.staging_checkout_testers enable row level security;
revoke all on zooget_private.staging_checkout_testers from public, anon, authenticated, service_role;

-- This separate entry point is called only by the staging Edge function after it
-- verifies the user's session. Synthetic IDs never match the Razorpay parsers.
create function public.place_staging_test_order_v1(p_user_id uuid, p_reservation_id uuid)
returns table (reservation_id uuid, order_id uuid, amount_paise bigint, currency text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub_slug constant text := 'ramanathapuram-city-center';
  v_test_order_id constant text := 'sandbox_order_' || replace(p_reservation_id::text, '-', '');
  v_test_payment_id constant text := 'sandbox_payment_' || replace(p_reservation_id::text, '-', '');
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_attempt record;
  v_confirmation record;
begin
  -- Hold the allowlist row through the transaction so removal and checkout are ordered.
  perform 1 from zooget_private.staging_checkout_testers as t
  where t.user_id = p_user_id
  for share;
  if not found then
    raise exception 'forbidden';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));

  select r.* into v_reservation
  from zooget_private.checkout_reservations as r
  where r.id = p_reservation_id and r.user_id = p_user_id and r.hub_slug = v_hub_slug
  for update;
  if not found then
    raise exception 'reservation_expired';
  end if;

  select * into v_attempt from zooget_private.checkout_payment_result(p_reservation_id);
  if found then
    -- Recover a lost response even after the hold is released or the hub closes.
    if v_attempt.provider_order_id = v_test_order_id and v_attempt.status = 'confirmed' then
      return query select p_reservation_id, v_attempt.order_id, v_attempt.amount_paise, 'INR'::text;
      return;
    end if;
    -- A real payment attempt can exist before its provider order is bound.
    raise exception 'payment_conflict';
  end if;

  perform 1 from zooget_private.hubs as h
  where h.slug = v_hub_slug and h.enabled and h.checkout_enabled
  for share;
  if not found then
    raise exception 'checkout_closed';
  end if;

  perform 1 from zooget_private.service_zones as z
  where z.hub_slug = v_hub_slug and z.enabled
    and extensions.st_covers(z.area, extensions.st_setsrid(
      extensions.st_makepoint(v_reservation.longitude, v_reservation.latitude), 4326
    ))
  order by z.id
  limit 1
  for share;
  if not found then
    raise exception 'outside_zone';
  end if;

  select * into strict v_attempt from public.prepare_checkout_payment_v1(p_user_id, p_reservation_id);
  perform * from public.bind_checkout_payment_v1(
    p_user_id, p_reservation_id, v_test_order_id, v_attempt.amount_paise, 'INR'
  );

  select * into strict v_confirmation from public.record_checkout_capture_v1(
    v_test_order_id, v_test_payment_id, v_attempt.amount_paise, 'INR'
  );
  if v_confirmation.status <> 'confirmed' or v_confirmation.order_id is null then
    if v_reservation.expires_at <= clock_timestamp() then
      raise exception 'reservation_expired';
    end if;
    -- Roll back the entire simulation. There is no payment to review or refund.
    raise exception 'stock_unavailable';
  end if;
  return query select p_reservation_id, v_confirmation.order_id, v_confirmation.amount_paise, 'INR'::text;
end;
$$;

revoke all on function public.place_staging_test_order_v1(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.place_staging_test_order_v1(uuid, uuid) to service_role;
