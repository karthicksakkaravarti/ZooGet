create table zooget_private.checkout_control_events (
  event_id uuid primary key default gen_random_uuid(),
  hub_slug text not null references zooget_private.hubs (slug),
  actor_id uuid not null,
  request_id uuid not null,
  expected_revision uuid not null,
  resulting_revision uuid not null,
  checkout_enabled boolean not null,
  reason text not null check (reason = btrim(reason) and char_length(reason) between 3 and 160
    and reason !~ '[[:cntrl:]]'),
  changed_at timestamptz not null default clock_timestamp(),
  unique (hub_slug, actor_id, request_id)
);

create index checkout_control_events_recent_idx
  on zooget_private.checkout_control_events (hub_slug, changed_at desc, event_id desc);

alter table zooget_private.checkout_control_events enable row level security;
revoke all on zooget_private.checkout_control_events from public, anon, authenticated, service_role;

create function zooget_private.checkout_control_snapshot(p_hub_slug text)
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

create function public.hub_checkout_control_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.admin_hub_access_v1(p_hub_slug) then
    raise exception 'forbidden';
  end if;
  return zooget_private.checkout_control_snapshot(p_hub_slug);
end;
$$;

create function public.hub_set_checkout_control_v1(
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
    if not v_hub.enabled then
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

create function public.storefront_checkout_status_v1(p_hub_slug text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from zooget_private.hubs h
    where h.slug = p_hub_slug and h.slug = 'ramanathapuram-city-center' and h.enabled and h.checkout_enabled
      and exists (select 1 from zooget_private.service_zones z where z.hub_slug = h.slug and z.enabled)
  );
$$;

revoke all on function zooget_private.checkout_control_snapshot(text), public.hub_checkout_control_v1(text),
  public.hub_set_checkout_control_v1(text, boolean, uuid, uuid, text), public.storefront_checkout_status_v1(text)
  from public, anon, authenticated, service_role;
grant execute on function public.hub_checkout_control_v1(text),
  public.hub_set_checkout_control_v1(text, boolean, uuid, uuid, text) to authenticated;
grant execute on function public.storefront_checkout_status_v1(text) to anon, authenticated;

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
    if v_payment.razorpay_test then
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
