create table zooget_private.auth_sms_deliveries (
  event_hash text primary key check (event_hash collate "C" ~ '^[a-f0-9]{64}$'),
  created_at timestamptz not null default clock_timestamp(),
  state text not null default 'processing' check (state in ('processing', 'sent', 'failed'))
);

create index auth_sms_deliveries_created_at_idx
  on zooget_private.auth_sms_deliveries (created_at, event_hash);

alter table zooget_private.auth_sms_deliveries enable row level security;
revoke all on table zooget_private.auth_sms_deliveries from public, anon, authenticated, service_role;

create function public.claim_auth_sms_delivery_v1(p_event_hash text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now constant timestamptz := clock_timestamp();
  v_result text;
begin
  if (p_event_hash collate "C" ~ '^[a-f0-9]{64}$') is not true then
    raise exception 'invalid_request' using errcode = '22023';
  end if;

  loop
    insert into zooget_private.auth_sms_deliveries (event_hash, created_at)
    values (p_event_hash, v_now)
    on conflict (event_hash) do nothing;
    if found then
      v_result := 'claimed';
      exit;
    end if;

    select d.state into v_result from zooget_private.auth_sms_deliveries d
    where d.event_hash = p_event_hash
    for key share;
    -- A concurrent claim can prune an expired row between the insert and the read.
    exit when found;
  end loop;

  with expired as (
    select d.event_hash from zooget_private.auth_sms_deliveries d
    where d.created_at < v_now - interval '24 hours' and d.event_hash <> p_event_hash
    order by d.created_at, d.event_hash
    limit 100
    for update skip locked
  )
  delete from zooget_private.auth_sms_deliveries d using expired e
  where d.event_hash = e.event_hash;

  return v_result;
end;
$$;

create function public.finish_auth_sms_delivery_v1(p_event_hash text, p_sent boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_state constant text := case when p_sent then 'sent' else 'failed' end;
begin
  if (p_event_hash collate "C" ~ '^[a-f0-9]{64}$') is not true or p_sent is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;

  update zooget_private.auth_sms_deliveries d set state = v_state
  where d.event_hash = p_event_hash and d.state = 'processing';
  if found then return true; end if;

  return exists (
    select 1 from zooget_private.auth_sms_deliveries d
    where d.event_hash = p_event_hash and d.state = v_state
  );
end;
$$;

revoke all on function public.claim_auth_sms_delivery_v1(text), public.finish_auth_sms_delivery_v1(text, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.claim_auth_sms_delivery_v1(text), public.finish_auth_sms_delivery_v1(text, boolean)
  to service_role;
