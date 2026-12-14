-- Keep the capture lock, backfill, and schema changes in one statement so the
-- migration runner can commit them together with its migration history entry.
do $migration$
begin

-- Match capture's write lock order before adding the order foreign key and indexes.
lock table zooget_private.checkout_captures in share row exclusive mode;

create table zooget_private.staging_delivery_deadlines (
  order_id uuid primary key references zooget_private.checkout_orders (id),
  mode text not null check (mode in ('razorpay_test', 'sandbox')),
  receipt_source text not null check (receipt_source in ('capture', 'webhook_inbox')),
  started_at timestamptz not null check (isfinite(started_at)),
  deadline_at timestamptz not null check (isfinite(deadline_at) and deadline_at = started_at + interval '20 minutes'),
  check (receipt_source = 'capture' or mode = 'razorpay_test')
);

alter table zooget_private.staging_delivery_deadlines enable row level security;
revoke all on table zooget_private.staging_delivery_deadlines from public, anon, authenticated, service_role;

create index checkout_orders_city_center_accepted_idx
  on zooget_private.checkout_orders (created_at, id) where hub_slug = 'ramanathapuram-city-center';

create index order_fulfillment_successful_delivery_idx
  on zooget_private.order_fulfillment_requests (order_id, result_updated_at)
  where action = 'deliver' and result_status = 'delivered' and error_code is null;

-- An accepted order plus its confirmed, typed payment binding is required in both modes.
create view zooget_private.staging_delivery_deadline_candidates as
  select o.id as order_id, o.reservation_id, o.created_at as accepted_at,
    case when p.razorpay_test then 'razorpay_test' else 'sandbox' end as mode,
    case when i.received_at is not null then 'webhook_inbox' else 'capture' end as receipt_source,
    coalesce(i.received_at, c.received_at) as started_at
  from zooget_private.checkout_orders o
  join zooget_private.checkout_payments p on p.reservation_id = o.reservation_id and p.hub_slug = o.hub_slug
  join zooget_private.checkout_captures c on c.reservation_id = p.reservation_id and c.disposition = 'confirmed'
  left join zooget_private.staging_razorpay_webhook_inbox i on p.razorpay_test
    and i.provider_payment_id = c.provider_payment_id and i.provider_order_id = p.provider_order_id
    and i.reservation_id = p.reservation_id and i.hub_slug = p.hub_slug
    and i.amount_paise = c.amount_paise and i.currency = c.currency
    and i.received_at >= p.created_at and i.received_at < c.received_at
  where o.hub_slug = 'ramanathapuram-city-center'
    and p.amount_paise = o.subtotal_paise and c.amount_paise = p.amount_paise and p.currency = c.currency
    and isfinite(p.created_at) and isfinite(c.received_at) and isfinite(o.created_at)
    and p.created_at <= c.received_at and c.received_at <= o.created_at
    and (
      (p.razorpay_test and p.provider_order_id ~ '^order_[A-Za-z0-9]{1,64}$'
        and c.provider_payment_id ~ '^pay_[A-Za-z0-9]{1,64}$')
      or (not p.razorpay_test and p.provider_order_id = 'sandbox_order_' || replace(p.reservation_id::text, '-', '')
        and c.provider_payment_id = 'sandbox_payment_' || replace(p.reservation_id::text, '-', ''))
    );

revoke all on table zooget_private.staging_delivery_deadline_candidates from public, anon, authenticated, service_role;

create function zooget_private.snapshot_staging_delivery_deadline()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and old.disposition = 'confirmed' then
    return null;
  end if;

  insert into zooget_private.staging_delivery_deadlines (order_id, mode, receipt_source, started_at, deadline_at)
  select v.order_id, v.mode, v.receipt_source, v.started_at, v.started_at + interval '20 minutes'
  from zooget_private.staging_delivery_deadline_candidates v
  where v.reservation_id = new.reservation_id and v.accepted_at <= clock_timestamp()
  on conflict (order_id) do nothing;
  return null;
end;
$$;

revoke all on function zooget_private.snapshot_staging_delivery_deadline() from public, anon, authenticated, service_role;

-- The canonical capture inserts the accepted order before changing capture disposition.
create trigger snapshot_staging_delivery_deadline
  after insert or update of disposition on zooget_private.checkout_captures
  for each row when (new.disposition = 'confirmed')
  execute function zooget_private.snapshot_staging_delivery_deadline();

insert into zooget_private.staging_delivery_deadlines (order_id, mode, receipt_source, started_at, deadline_at)
select v.order_id, v.mode, v.receipt_source, v.started_at, v.started_at + interval '20 minutes'
from zooget_private.staging_delivery_deadline_candidates v
where v.accepted_at <= statement_timestamp()
on conflict (order_id) do nothing;

create function public.hub_delivery_deadlines_v1(p_hub_slug text, p_service_date date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
  v_observed_at constant timestamptz := statement_timestamp();
  v_today constant date := (v_observed_at at time zone 'Asia/Kolkata')::date;
  v_service_date constant date := coalesce(p_service_date, v_today);
  v_day_start timestamptz;
  v_day_end timestamptz;
begin
  if p_hub_slug is distinct from v_hub or public.admin_hub_access_v1(p_hub_slug) is not true then
    raise exception 'forbidden';
  end if;
  if not isfinite(v_service_date) or v_service_date < date '0001-01-01' or v_service_date > v_today then
    raise exception 'invalid_request';
  end if;

  v_day_start := v_service_date::timestamp at time zone 'Asia/Kolkata';
  v_day_end := (v_service_date + 1)::timestamp at time zone 'Asia/Kolkata';

  return (
    with cohort as (
      select o.id, o.status, d.mode,
        case
          when o.status = 'delivered' then case
            when handoff.event_count <> 1 or handoff.delivered_at < o.created_at
              or handoff.delivered_at > v_observed_at then 'unverified'
            when handoff.delivered_at <= d.deadline_at then 'on_time'
            else 'late'
          end
          when o.status = 'cancelled' then 'cancelled'
          when d.deadline_at < v_observed_at then 'open_overdue'
          else 'open_within_window'
        end as outcome
      from zooget_private.checkout_orders o
      left join zooget_private.staging_delivery_deadlines d on d.order_id = o.id
      left join lateral (
        select count(*) as event_count, min(f.result_updated_at) as delivered_at
        from zooget_private.order_fulfillment_requests f
        where f.order_id = o.id and f.action = 'deliver' and f.result_status = 'delivered' and f.error_code is null
          and o.status = 'delivered' and d.order_id is not null
      ) handoff on true
      where o.hub_slug = 'ramanathapuram-city-center' and o.created_at >= v_day_start and o.created_at < v_day_end
        and o.created_at <= v_observed_at
    ), modes (position, mode) as (
      values (1, 'razorpay_test'), (2, 'sandbox')
    ), samples as (
      select m.position, m.mode, count(c.id) as accepted,
        count(*) filter (where c.outcome = 'on_time') as on_time,
        count(*) filter (where c.outcome = 'late') as late,
        count(*) filter (where c.outcome = 'cancelled') as cancelled,
        count(*) filter (where c.outcome = 'open_overdue') as open_overdue,
        count(*) filter (where c.outcome = 'open_within_window') as open_within_window,
        count(*) filter (where c.outcome = 'unverified') as unverified
      from modes m left join cohort c on c.mode = m.mode
      group by m.position, m.mode
    ), active_overdue as (
      select o.id, d.mode, o.status, d.deadline_at
      from zooget_private.checkout_orders o join zooget_private.staging_delivery_deadlines d on d.order_id = o.id
      where o.hub_slug = 'ramanathapuram-city-center' and o.status in ('confirmed', 'picking', 'packed', 'out_for_delivery')
        and d.deadline_at < v_observed_at and o.created_at <= v_observed_at
    ), oldest_orders as (
      select * from active_overdue order by deadline_at, id limit 10
    )
    select jsonb_build_object(
      'observed_at', v_observed_at,
      'service_date', v_service_date,
      'deadline_minutes', 20,
      'unmeasured_accepted', (select count(*) from cohort where mode is null),
      'samples', (select jsonb_agg(jsonb_build_object(
        'mode', s.mode, 'accepted', s.accepted, 'on_time', s.on_time, 'late', s.late, 'cancelled', s.cancelled,
        'open_overdue', s.open_overdue, 'open_within_window', s.open_within_window, 'unverified', s.unverified
      ) order by s.position) from samples s),
      'overdue', (select jsonb_build_object('count', count(*), 'oldest_deadline_at', min(deadline_at), 'orders', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'order_reference', upper(left(id::text, 8)), 'mode', mode, 'status', status, 'deadline_at', deadline_at
        ) order by deadline_at, id), '[]'::jsonb) from oldest_orders
      )) from active_overdue)
    )
  );
end;
$$;

revoke all on function public.hub_delivery_deadlines_v1(text, date) from public, anon, authenticated, service_role;
grant execute on function public.hub_delivery_deadlines_v1(text, date) to authenticated;

end;
$migration$;
