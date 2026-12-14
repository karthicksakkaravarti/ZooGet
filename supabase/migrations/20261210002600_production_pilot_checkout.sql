-- Designation is separate from the approval so a missing approval cannot restore staged intake.
create table zooget_private.production_pilot_deployment (
  singleton boolean primary key default true check (singleton),
  designated_at timestamptz not null default clock_timestamp()
);

create table zooget_private.pilot_checkout_policy (
  hub_slug text primary key references zooget_private.hubs (slug) check (hub_slug = 'ramanathapuram-city-center'),
  intake_enabled boolean not null default false,
  zone_id uuid not null,
  zone_revision uuid not null,
  window_revision uuid not null
);

create table zooget_private.pilot_checkout_invites (
  user_id uuid primary key references auth.users (id),
  valid_from timestamptz not null check (isfinite(valid_from)),
  valid_until timestamptz not null check (isfinite(valid_until) and valid_until > valid_from),
  revoked_at timestamptz check (isfinite(revoked_at))
);

alter table zooget_private.production_pilot_deployment enable row level security;
alter table zooget_private.pilot_checkout_policy enable row level security;
alter table zooget_private.pilot_checkout_invites enable row level security;
revoke all on table zooget_private.production_pilot_deployment, zooget_private.pilot_checkout_policy,
  zooget_private.pilot_checkout_invites from public, anon, authenticated, service_role;

create function zooget_private.production_pilot_is_designated()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from zooget_private.production_pilot_deployment);
$$;

create function zooget_private.designate_production_pilot()
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_checkout_enabled boolean;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Production designation requires READ COMMITTED isolation';
  end if;

  select h.checkout_enabled into strict v_checkout_enabled from zooget_private.hubs h
  where h.slug = 'ramanathapuram-city-center' for update;
  if zooget_private.production_pilot_is_designated() then return; end if;
  if v_checkout_enabled then raise exception 'checkout_closed'; end if;
  if exists (select 1 from zooget_private.staging_checkout_testers)
    or exists (select 1 from zooget_private.checkout_reservations)
    or exists (select 1 from zooget_private.checkout_payments)
    or exists (select 1 from zooget_private.checkout_orders) then
    raise exception 'forbidden';
  end if;

  insert into zooget_private.production_pilot_deployment default values;
end;
$$;

create function zooget_private.production_pilot_intake_ready(p_hub_slug text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from zooget_private.pilot_checkout_policy p
    join zooget_private.service_zones z on z.id = p.zone_id and z.hub_slug = p.hub_slug
    join zooget_private.staging_checkout_window_policies w on w.hub_slug = p.hub_slug
    where p.hub_slug = p_hub_slug and p.intake_enabled and z.enabled and z.admin_revision = p.zone_revision
      and w.enforcement_enabled and w.revision = p.window_revision
  );
$$;

create function zooget_private.require_production_pilot_admission(
  p_hub_slug text, p_user_id uuid, p_latitude double precision, p_longitude double precision, p_window_id uuid,
  p_payment_reservation_id uuid default null
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_invite record;
  v_now timestamptz;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Pilot checkout requires READ COMMITTED isolation';
  end if;

  perform 1 from zooget_private.hubs h
  where h.slug = p_hub_slug and h.enabled and h.checkout_enabled for share;
  if not found then raise exception 'checkout_closed'; end if;

  perform 1 from zooget_private.pilot_checkout_policy p
  join zooget_private.service_zones z on z.id = p.zone_id and z.hub_slug = p.hub_slug
  join zooget_private.staging_checkout_window_policies w on w.hub_slug = p.hub_slug
  where p.hub_slug = p_hub_slug and p.intake_enabled and z.enabled and z.admin_revision = p.zone_revision
    and w.enforcement_enabled and w.revision = p.window_revision
    and extensions.st_covers(z.area, extensions.st_setsrid(extensions.st_makepoint(p_longitude, p_latitude), 4326))
  for share of p, z, w;
  if not found then raise exception 'checkout_closed'; end if;

  select i.valid_from, i.valid_until, u.banned_until into v_invite from zooget_private.pilot_checkout_invites i
  join auth.users u on u.id = i.user_id
  where i.user_id = p_user_id and i.revoked_at is null and u.deleted_at is null and not u.is_anonymous
    and u.phone_confirmed_at is not null and u.phone collate "C" ~ '^[+]?91[6-9][0-9]{9}$'
  for share of i, u;
  if not found then raise exception 'checkout_closed'; end if;

  if p_payment_reservation_id is not null then
    -- Take catalog or recall locks before checking time-sensitive admission.
    perform zooget_private.require_checkout_recall_clear(p_payment_reservation_id, p_hub_slug);
  end if;
  v_now := clock_timestamp();
  -- Intake already holds the capacity lock on a new hold. Payment uses the hub lock
  -- to stabilize schedule edits and avoids locking the window ahead of stock locks.
  if v_invite.banned_until > v_now or v_now < v_invite.valid_from or v_now >= v_invite.valid_until or not exists (
    select 1 from zooget_private.staging_checkout_windows w
    where w.window_id = p_window_id and w.hub_slug = p_hub_slug
      and w.cancelled_at is null and w.starts_at <= v_now and v_now < w.ends_at
  ) then
    raise exception 'checkout_closed';
  end if;
end;
$$;

create function zooget_private.admit_production_pilot_reservation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if zooget_private.production_pilot_is_designated() then
    perform zooget_private.require_production_pilot_admission(
      new.hub_slug, new.user_id, new.latitude, new.longitude, new.checkout_window_id
    );
  end if;
  return new;
end;
$$;

-- PostgreSQL runs same-kind triggers alphabetically. The existing allocator sets
-- checkout_window_id and reserves capacity before the pilot admission check.
create trigger enforce_production_pilot_reservation before insert on zooget_private.checkout_reservations
  for each row execute function zooget_private.admit_production_pilot_reservation();

create function zooget_private.require_production_pilot_payment(p_reservation zooget_private.checkout_reservations)
returns void
language plpgsql
set search_path = ''
as $$
begin
  perform zooget_private.require_production_pilot_admission(
    p_reservation.hub_slug, p_reservation.user_id, p_reservation.latitude,
    p_reservation.longitude, p_reservation.checkout_window_id, p_reservation.id
  );
  if p_reservation.released_at is not null or p_reservation.expires_at <= clock_timestamp() then
    raise exception 'reservation_expired';
  end if;
  if not exists (
    select 1 from zooget_private.checkout_delivery_addresses a where a.reservation_id = p_reservation.id
  ) then
    raise exception 'checkout_closed';
  end if;
end;
$$;

revoke all on function zooget_private.production_pilot_is_designated(),
  zooget_private.designate_production_pilot(), zooget_private.production_pilot_intake_ready(text),
  zooget_private.require_production_pilot_admission(text, uuid, double precision, double precision, uuid, uuid),
  zooget_private.admit_production_pilot_reservation(),
  zooget_private.require_production_pilot_payment(zooget_private.checkout_reservations)
  from public, anon, authenticated, service_role;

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
    else
      perform zooget_private.require_checkout_recall_clear(p_reservation_id, v_reservation.hub_slug);
    end if;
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

create or replace function public.check_serviceability_v1(
  p_latitude double precision,
  p_longitude double precision
)
returns table (serviceable boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_latitude between -90 and 90 and p_longitude between -180 and 180 then exists (
      select 1
      from zooget_private.service_zones as z
      join zooget_private.hubs as h on h.slug = z.hub_slug
      where z.enabled and h.enabled
        and (
          not zooget_private.production_pilot_is_designated()
          or exists (
            select 1 from zooget_private.pilot_checkout_policy p
            where p.hub_slug = z.hub_slug and p.zone_id = z.id and p.zone_revision = z.admin_revision
          )
        )
        and extensions.st_covers(
          z.area, extensions.st_setsrid(extensions.st_makepoint(p_longitude, p_latitude), 4326)
        )
    )
    else false
  end;
$$;

-- Retain existing RPC signatures and grants for storefront and staff clients.
create or replace function public.storefront_checkout_window_status_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := statement_timestamp();
  v_checkout_enabled boolean;
  v_window zooget_private.staging_checkout_windows%rowtype;
  v_opens_at timestamptz;
  v_status text;
begin
  select h.checkout_enabled into v_checkout_enabled from zooget_private.hubs h
  where h.slug = p_hub_slug and h.slug = 'ramanathapuram-city-center' and h.enabled
    and exists (select 1 from zooget_private.service_zones z where z.hub_slug = h.slug and z.enabled);

  if not found then
    v_status := 'delivery_unavailable';
  elsif not v_checkout_enabled or (
    zooget_private.production_pilot_is_designated()
    and zooget_private.production_pilot_intake_ready(p_hub_slug) is not true
  ) then
    v_status := 'paused';
  elsif not exists (
    select 1 from zooget_private.staging_checkout_window_policies p
    where p.hub_slug = p_hub_slug and p.enforcement_enabled
  ) then
    v_status := 'open';
  else
    select w.* into v_window from zooget_private.staging_checkout_windows w
    where w.hub_slug = p_hub_slug and w.cancelled_at is null and w.starts_at <= v_now and w.ends_at > v_now;

    if found then
      select case when l.accepted_count + l.held_count >= v_window.order_limit then 'at_capacity' else 'open' end
      into v_status from zooget_private.staging_checkout_window_load(v_window.window_id, v_now) l;
    else
      select min(w.starts_at) into v_opens_at from zooget_private.staging_checkout_windows w
      where w.hub_slug = p_hub_slug and w.cancelled_at is null and w.starts_at > v_now;
      v_status := case when v_opens_at is null then 'closed' else 'scheduled' end;
    end if;
  end if;

  return jsonb_build_object('status', v_status, 'opens_at', v_opens_at);
end;
$$;

create or replace function zooget_private.checkout_control_snapshot(p_hub_slug text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'checkout_enabled', h.checkout_enabled,
    'revision', h.admin_revision,
    'can_reopen', h.enabled and exists (
      select 1 from zooget_private.service_zones z where z.hub_slug = h.slug and z.enabled
    ) and (
      not zooget_private.production_pilot_is_designated()
      or zooget_private.production_pilot_intake_ready(h.slug) is true
    ),
    'history', (
      select coalesce(jsonb_agg(to_jsonb(e) order by e.changed_at desc, e.event_id desc), '[]'::jsonb)
      from (
        select c.event_id, c.checkout_enabled, c.reason, c.changed_at
        from zooget_private.checkout_control_events c
        where c.hub_slug = h.slug
        order by c.changed_at desc, c.event_id desc
        limit 10
      ) e
    )
  )
  from zooget_private.hubs h where h.slug = p_hub_slug;
$$;

create or replace function public.hub_set_checkout_control_v1(
  p_hub_slug text, p_checkout_enabled boolean, p_expected_revision uuid, p_request_id uuid, p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_hub zooget_private.hubs%rowtype;
  v_previous zooget_private.checkout_control_events%rowtype;
  v_reason text := btrim(p_reason);
  v_resulting_revision uuid;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);

  if p_checkout_enabled is null or p_expected_revision is null or p_request_id is null
    or (char_length(v_reason) between 3 and 160 and v_reason !~ '[[:cntrl:]]') is not true then
    raise exception 'invalid_request';
  end if;

  -- Order changes against new reservations and payment starts, which share-lock the hub.
  select h.* into v_hub from zooget_private.hubs h where h.slug = p_hub_slug for update;
  if not found then
    raise exception 'service_area_unavailable';
  end if;

  select e.* into v_previous from zooget_private.checkout_control_events e
  where e.hub_slug = v_hub.slug and e.actor_id = v_actor_id and e.request_id = p_request_id;
  if found then
    if v_previous.checkout_enabled is distinct from p_checkout_enabled
      or v_previous.expected_revision is distinct from p_expected_revision
      or v_previous.reason is distinct from v_reason then
      raise exception 'request_conflict';
    end if;
    return zooget_private.checkout_control_snapshot(v_hub.slug);
  end if;

  if v_hub.admin_revision is distinct from p_expected_revision then
    raise exception 'stale_checkout_control';
  end if;
  if v_hub.checkout_enabled = p_checkout_enabled then
    raise exception 'checkout_state_unchanged';
  end if;

  if p_checkout_enabled then
    if not v_hub.enabled or (
      zooget_private.production_pilot_is_designated()
      and zooget_private.production_pilot_intake_ready(v_hub.slug) is not true
    ) then
      raise exception 'service_area_unavailable';
    end if;
    perform 1 from zooget_private.service_zones z
    where z.hub_slug = v_hub.slug and z.enabled order by z.id limit 1 for share;
    if not found then
      raise exception 'service_area_unavailable';
    end if;
  end if;

  update zooget_private.hubs h set checkout_enabled = p_checkout_enabled where h.slug = v_hub.slug
  returning h.admin_revision into v_resulting_revision;
  insert into zooget_private.checkout_control_events (
    hub_slug, actor_id, request_id, expected_revision, resulting_revision, checkout_enabled, reason
  ) values (v_hub.slug, v_actor_id, p_request_id, p_expected_revision, v_resulting_revision, p_checkout_enabled, v_reason);

  return zooget_private.checkout_control_snapshot(v_hub.slug);
end;
$$;

-- Staging entry points cannot start or disclose payment attempts in production.
create or replace function public.place_staging_test_order_v1(p_user_id uuid, p_reservation_id uuid)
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
  if zooget_private.production_pilot_is_designated() then
    raise exception 'forbidden';
  end if;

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

create or replace function public.staging_razorpay_checkout_attempt_v1(
  p_user_id uuid, p_reservation_id uuid, p_prepare boolean
)
returns table (
  reservation_id uuid, receipt text, amount_paise bigint, provider_order_id text, status text, order_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub_slug constant text := 'ramanathapuram-city-center';
  v_reservation zooget_private.checkout_reservations%rowtype;
  v_razorpay_test boolean;
begin
  if zooget_private.production_pilot_is_designated() then
    raise exception 'forbidden';
  end if;

  perform 1 from zooget_private.staging_checkout_testers as t
  where t.user_id = p_user_id
  for share;
  if not found then
    raise exception 'forbidden';
  end if;
  if p_prepare is null then
    raise exception 'invalid_request';
  end if;

  -- Serialize gateway preparation with simulated checkout, release, and capture.
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));

  select r.* into v_reservation
  from zooget_private.checkout_reservations as r
  where r.id = p_reservation_id and r.user_id = p_user_id and r.hub_slug = v_hub_slug
  for update;
  if not found then
    return;
  end if;

  select p.razorpay_test into v_razorpay_test
  from zooget_private.checkout_payments as p
  where p.reservation_id = p_reservation_id;
  if not p_prepare then
    return query select * from zooget_private.checkout_payment_result(p_reservation_id) where v_razorpay_test;
    return;
  end if;
  if v_razorpay_test is false then
    raise exception 'payment_conflict';
  end if;
  if v_razorpay_test and exists (
    select 1 from zooget_private.checkout_payment_result(p_reservation_id) as p where p.status <> 'pending'
  ) then
    -- Retry a settled attempt even if ordering has since closed.
    return query select * from zooget_private.checkout_payment_result(p_reservation_id);
    return;
  end if;

  if v_reservation.released_at is not null or v_reservation.expires_at <= clock_timestamp() then
    raise exception 'reservation_expired';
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

  perform * from public.prepare_checkout_payment_v1(p_user_id, p_reservation_id);
  if v_razorpay_test is null then
    update zooget_private.checkout_payments as p set razorpay_test = true where p.reservation_id = p_reservation_id;
  end if;
  return query select * from zooget_private.checkout_payment_result(p_reservation_id);
end;
$$;
