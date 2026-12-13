create table zooget_private.staging_checkout_window_events (
  event_id uuid primary key default gen_random_uuid(),
  hub_slug text not null references zooget_private.staging_checkout_window_policies (hub_slug),
  actor_id uuid not null,
  request_id uuid not null,
  expected_revision uuid not null,
  action text not null check (action in ('schedule', 'cancel', 'enable', 'disable')),
  reason text not null check (reason = btrim(reason) and char_length(reason) between 3 and 160
    and reason !~ '[[:cntrl:]]'),
  requested_starts_at timestamptz,
  requested_ends_at timestamptz,
  requested_order_limit integer,
  requested_window_id uuid references zooget_private.staging_checkout_windows (window_id),
  changed_at timestamptz not null,
  unique (hub_slug, actor_id, request_id)
);

create index staging_checkout_window_events_recent_idx
  on zooget_private.staging_checkout_window_events (hub_slug, changed_at desc, event_id desc);

alter table zooget_private.staging_checkout_window_events enable row level security;
revoke all on zooget_private.staging_checkout_window_events from public, anon, authenticated, service_role;

create function zooget_private.staging_checkout_windows_snapshot(p_hub_slug text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'observed_at', statement_timestamp(),
    'revision', p.revision,
    'enforcement_enabled', p.enforcement_enabled,
    'availability', public.storefront_checkout_window_status_v1(p.hub_slug),
    'windows', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'window_id', w.window_id, 'starts_at', w.starts_at, 'ends_at', w.ends_at,
        'order_limit', w.order_limit, 'accepted_count', c.accepted_count, 'held_count', c.held_count,
        'can_cancel', w.starts_at > statement_timestamp()
      ) order by w.starts_at, w.window_id), '[]'::jsonb)
      from (
        select w.window_id, w.starts_at, w.ends_at, w.order_limit
        from zooget_private.staging_checkout_windows w
        where w.hub_slug = p.hub_slug and w.cancelled_at is null and w.ends_at > statement_timestamp()
        order by w.starts_at, w.window_id
        limit 50
      ) w
      cross join lateral zooget_private.staging_checkout_window_load(w.window_id, statement_timestamp()) c
    ),
    'history', (
      select coalesce(jsonb_agg(to_jsonb(e) order by e.changed_at desc, e.event_id desc), '[]'::jsonb)
      from (
        select e.event_id, e.action, e.reason, e.changed_at
        from zooget_private.staging_checkout_window_events e
        where e.hub_slug = p.hub_slug order by e.changed_at desc, e.event_id desc
        limit 12
      ) e
    )
  )
  from zooget_private.staging_checkout_window_policies p where p.hub_slug = p_hub_slug;
$$;

create function public.hub_checkout_windows_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if public.admin_hub_access_v1(p_hub_slug) is not true then
    raise exception 'forbidden';
  end if;

  return zooget_private.staging_checkout_windows_snapshot(p_hub_slug);
end;
$$;

create function public.hub_update_checkout_windows_v1(
  p_hub_slug text, p_action text, p_expected_revision uuid, p_request_id uuid, p_reason text,
  p_starts_at timestamptz, p_ends_at timestamptz, p_order_limit integer, p_window_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_reason text := btrim(p_reason);
  v_now timestamptz;
  v_enabled boolean;
  v_window_start timestamptz;
  v_policy zooget_private.staging_checkout_window_policies%rowtype;
  v_previous zooget_private.staging_checkout_window_events%rowtype;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);

  -- The activation check must see legacy holds committed while this action waits for the hub lock.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Checkout window updates require READ COMMITTED isolation';
  end if;

  if p_expected_revision is null or p_request_id is null
    or (char_length(v_reason) between 3 and 160 and v_reason !~ '[[:cntrl:]]') is not true
    or (case p_action
      when 'schedule' then isfinite(p_starts_at) and isfinite(p_ends_at) and p_starts_at < p_ends_at
        and p_order_limit > 0 and p_window_id is null
      when 'cancel' then p_window_id is not null and p_starts_at is null and p_ends_at is null and p_order_limit is null
      when 'enable' then p_window_id is null and p_starts_at is null and p_ends_at is null and p_order_limit is null
      when 'disable' then p_window_id is null and p_starts_at is null and p_ends_at is null and p_order_limit is null
      else false end) is not true then
    raise exception 'invalid_request';
  end if;

  -- Intake and payment start take a shared hub lock. Policy changes serialize with them.
  perform 1 from zooget_private.hubs h where h.slug = p_hub_slug for update;

  select p.* into strict v_policy
  from zooget_private.staging_checkout_window_policies p where p.hub_slug = p_hub_slug;

  select e.* into v_previous
  from zooget_private.staging_checkout_window_events e
  where e.hub_slug = p_hub_slug and e.actor_id = v_actor_id and e.request_id = p_request_id;

  if found then
    if (v_previous.action, v_previous.expected_revision, v_previous.reason, v_previous.requested_starts_at,
      v_previous.requested_ends_at, v_previous.requested_order_limit, v_previous.requested_window_id)
      is distinct from (p_action, p_expected_revision, v_reason, p_starts_at, p_ends_at, p_order_limit, p_window_id) then
      raise exception 'request_conflict';
    end if;
    return zooget_private.staging_checkout_windows_snapshot(p_hub_slug);
  end if;

  if v_policy.revision is distinct from p_expected_revision then
    raise exception 'stale_capacity_policy';
  end if;

  v_now := clock_timestamp();
  v_enabled := v_policy.enforcement_enabled;

  case p_action
    when 'schedule' then
      if p_starts_at <= v_now then
        raise exception 'window_started';
      end if;
      if exists (
        select 1 from zooget_private.staging_checkout_windows w
        where w.hub_slug = p_hub_slug and w.cancelled_at is null
          and w.starts_at < p_ends_at and w.ends_at > p_starts_at
      ) then
        raise exception 'window_overlap';
      end if;
      insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
      select p_hub_slug, p_starts_at, p_ends_at, p_order_limit where p_starts_at > clock_timestamp();
      if not found then
        raise exception 'window_started';
      end if;
    when 'cancel' then
      select w.starts_at into v_window_start from zooget_private.staging_checkout_windows w
      where w.window_id = p_window_id and w.hub_slug = p_hub_slug and w.cancelled_at is null;
      if not found then
        raise exception 'window_not_found';
      end if;
      if v_window_start <= v_now then
        raise exception 'window_started';
      end if;
      update zooget_private.staging_checkout_windows w set cancelled_at = clock_timestamp()
      where w.window_id = p_window_id and w.starts_at > clock_timestamp();
      if not found then
        raise exception 'window_started';
      end if;
    when 'enable' then
      if v_enabled then
        raise exception 'capacity_unchanged';
      end if;
      if exists (
        select 1 from zooget_private.staging_checkout_windows w
        where w.hub_slug = p_hub_slug and w.cancelled_at is null and w.starts_at <= v_now and w.ends_at > v_now
      ) then
        raise exception 'window_started';
      end if;
      select min(w.starts_at) into v_window_start from zooget_private.staging_checkout_windows w
      where w.hub_slug = p_hub_slug and w.cancelled_at is null and w.starts_at > v_now;
      if v_window_start is null then
        raise exception 'window_required';
      end if;
      -- A previously unassigned hold may still be in a capture transaction at expiry.
      if exists (
        with safely_expired as materialized (
          select r.id from zooget_private.checkout_reservations r
          where r.hub_slug = p_hub_slug and r.checkout_window_id is null and r.released_at is null
            and r.expires_at <= v_now
          for no key update skip locked
        )
        select 1 from zooget_private.checkout_reservations r
        where r.hub_slug = p_hub_slug and r.checkout_window_id is null and r.released_at is null
          and not exists (select 1 from safely_expired e where e.id = r.id)
      ) then
        raise exception 'legacy_holds_active';
      end if;
      if v_window_start <= clock_timestamp() then
        raise exception 'window_started';
      end if;
      v_enabled := true;
    when 'disable' then
      if not v_enabled then
        raise exception 'capacity_unchanged';
      end if;
      v_enabled := false;
  end case;

  update zooget_private.staging_checkout_window_policies p
  set enforcement_enabled = v_enabled, revision = gen_random_uuid() where p.hub_slug = p_hub_slug;

  insert into zooget_private.staging_checkout_window_events (
    hub_slug, actor_id, request_id, expected_revision, action, reason,
    requested_starts_at, requested_ends_at, requested_order_limit, requested_window_id, changed_at
  ) values (
    p_hub_slug, v_actor_id, p_request_id, p_expected_revision, p_action, v_reason,
    p_starts_at, p_ends_at, p_order_limit, p_window_id, v_now
  );

  return zooget_private.staging_checkout_windows_snapshot(p_hub_slug);
end;
$$;

revoke all on function zooget_private.staging_checkout_windows_snapshot(text), public.hub_checkout_windows_v1(text),
  public.hub_update_checkout_windows_v1(text, text, uuid, uuid, text, timestamptz, timestamptz, integer, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.hub_checkout_windows_v1(text),
  public.hub_update_checkout_windows_v1(text, text, uuid, uuid, text, timestamptz, timestamptz, integer, uuid)
  to authenticated;
