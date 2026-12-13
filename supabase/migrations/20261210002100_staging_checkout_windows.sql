create table zooget_private.staging_checkout_window_policies (
  hub_slug text primary key references zooget_private.hubs (slug) check (hub_slug = 'ramanathapuram-city-center'),
  enforcement_enabled boolean not null default false,
  revision uuid not null default gen_random_uuid()
);

create table zooget_private.staging_checkout_windows (
  window_id uuid primary key default gen_random_uuid(),
  hub_slug text not null references zooget_private.staging_checkout_window_policies (hub_slug),
  starts_at timestamptz not null check (isfinite(starts_at)),
  ends_at timestamptz not null check (isfinite(ends_at) and ends_at > starts_at),
  order_limit integer not null check (order_limit > 0),
  created_at timestamptz not null default clock_timestamp(),
  cancelled_at timestamptz,
  unique (window_id, hub_slug),
  exclude using gist (tstzrange(starts_at, ends_at, '[)') with &&) where (cancelled_at is null)
);

create index staging_checkout_windows_schedule_idx
  on zooget_private.staging_checkout_windows (hub_slug, starts_at) where cancelled_at is null;

alter table zooget_private.staging_checkout_window_policies enable row level security;
alter table zooget_private.staging_checkout_windows enable row level security;
revoke all on zooget_private.staging_checkout_window_policies, zooget_private.staging_checkout_windows
  from public, anon, authenticated, service_role;

insert into zooget_private.staging_checkout_window_policies (hub_slug) values ('ramanathapuram-city-center');

alter table zooget_private.checkout_reservations add column checkout_window_id uuid,
  add foreign key (checkout_window_id, hub_slug) references zooget_private.staging_checkout_windows (window_id, hub_slug);
alter table zooget_private.checkout_orders add column checkout_window_id uuid,
  add foreign key (checkout_window_id, hub_slug) references zooget_private.staging_checkout_windows (window_id, hub_slug);

create index checkout_window_holds_idx on zooget_private.checkout_reservations (checkout_window_id, expires_at)
  where checkout_window_id is not null and released_at is null;
create index checkout_window_orders_idx on zooget_private.checkout_orders (checkout_window_id)
  where checkout_window_id is not null;

create function zooget_private.staging_checkout_window_load(p_window_id uuid, p_observed_at timestamptz)
returns table (accepted_count bigint, held_count bigint)
language sql
stable
set search_path = ''
as $$
  select (select count(*) from zooget_private.checkout_orders o where o.checkout_window_id = p_window_id),
    (select count(*) from zooget_private.checkout_reservations r
      where r.checkout_window_id = p_window_id and r.released_at is null and r.expires_at > p_observed_at
        and not exists (select 1 from zooget_private.checkout_orders o where o.reservation_id = r.id));
$$;

create function zooget_private.assign_staging_checkout_window()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_window zooget_private.staging_checkout_windows%rowtype;
  v_now timestamptz;
  v_expired_ids uuid[];
  v_load bigint;
begin
  new.checkout_window_id := null;
  if new.hub_slug <> 'ramanathapuram-city-center' then return new; end if;

  -- All schedule edits lock this hub before modifying the policy or its windows.
  perform 1 from zooget_private.hubs h where h.slug = new.hub_slug for share;
  if not exists (
    select 1 from zooget_private.staging_checkout_window_policies p
    where p.hub_slug = new.hub_slug and p.enforcement_enabled
  ) then
    return new;
  end if;

  v_now := clock_timestamp();
  select w.* into v_window from zooget_private.staging_checkout_windows w
  where w.hub_slug = new.hub_slug and w.cancelled_at is null and w.starts_at <= v_now and w.ends_at > v_now
  for no key update;
  if not found then raise exception 'checkout_closed'; end if;

  v_now := clock_timestamp();
  if v_now < v_window.starts_at or v_now >= v_window.ends_at then
    raise exception 'checkout_closed';
  end if;

  -- An expired hold still locked by capture must keep its slot until the capture commits.
  select coalesce(array_agg(r.id), '{}'::uuid[]) into v_expired_ids
  from (
    select hold.id from zooget_private.checkout_reservations hold
    where hold.checkout_window_id = v_window.window_id and hold.released_at is null and hold.expires_at <= v_now
    for no key update skip locked
  ) r;

  -- Both parts use the same snapshot so a hold becoming an accepted order counts once.
  select (select count(*) from zooget_private.checkout_orders o where o.checkout_window_id = v_window.window_id)
    + (select count(*) from zooget_private.checkout_reservations r
      where r.checkout_window_id = v_window.window_id and r.released_at is null and not (r.id = any(v_expired_ids))
        and not exists (select 1 from zooget_private.checkout_orders o where o.reservation_id = r.id)) into v_load;
  if v_load >= v_window.order_limit or clock_timestamp() >= v_window.ends_at then
    raise exception 'checkout_closed';
  end if;

  new.checkout_window_id := v_window.window_id;
  return new;
end;
$$;

create trigger assign_staging_checkout_window before insert on zooget_private.checkout_reservations
  for each row execute function zooget_private.assign_staging_checkout_window();

create function zooget_private.snapshot_staging_order_checkout_window()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  select r.checkout_window_id into new.checkout_window_id from zooget_private.checkout_reservations r
  where r.id = new.reservation_id and r.hub_slug = new.hub_slug;
  return new;
end;
$$;

create trigger snapshot_staging_order_checkout_window before insert on zooget_private.checkout_orders
  for each row execute function zooget_private.snapshot_staging_order_checkout_window();

create function zooget_private.require_staging_payment_checkout_window()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_hub_slug text;
  v_window_id uuid;
  v_now timestamptz;
begin
  select r.hub_slug, r.checkout_window_id into v_hub_slug, v_window_id
  from zooget_private.checkout_reservations r where r.id = new.reservation_id;

  if v_hub_slug is distinct from 'ramanathapuram-city-center' then return new; end if;

  perform 1 from zooget_private.hubs h where h.slug = v_hub_slug for share;
  if not exists (
    select 1 from zooget_private.staging_checkout_window_policies p
    where p.hub_slug = v_hub_slug and p.enforcement_enabled
  ) then
    return new;
  end if;

  v_now := clock_timestamp();
  if not exists (
    select 1 from zooget_private.staging_checkout_windows w where w.window_id = v_window_id
      and w.hub_slug = v_hub_slug and w.cancelled_at is null and w.starts_at <= v_now and w.ends_at > v_now
  ) then
    raise exception 'checkout_closed';
  end if;

  return new;
end;
$$;

create trigger require_staging_payment_prepare_window before insert on zooget_private.checkout_payments
  for each row execute function zooget_private.require_staging_payment_checkout_window();
create trigger require_staging_payment_bind_window before update of provider_order_id on zooget_private.checkout_payments
  for each row when (old.provider_order_id is null and new.provider_order_id is not null)
  execute function zooget_private.require_staging_payment_checkout_window();

create function public.storefront_checkout_window_status_v1(p_hub_slug text)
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
  elsif not v_checkout_enabled then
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

create or replace function public.storefront_checkout_status_v1(p_hub_slug text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.storefront_checkout_window_status_v1(p_hub_slug)->>'status' = 'open';
$$;

revoke all on function zooget_private.staging_checkout_window_load(uuid, timestamptz),
  zooget_private.assign_staging_checkout_window(), zooget_private.snapshot_staging_order_checkout_window(),
  zooget_private.require_staging_payment_checkout_window(), public.storefront_checkout_window_status_v1(text),
  public.storefront_checkout_status_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.storefront_checkout_window_status_v1(text), public.storefront_checkout_status_v1(text)
  to anon, authenticated;
