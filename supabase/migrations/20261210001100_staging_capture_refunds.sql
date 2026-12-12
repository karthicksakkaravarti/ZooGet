-- Payment evidence survives deletion of the reservation, including its hub for refund review.
alter table zooget_private.checkout_payments
  add column hub_slug text references zooget_private.hubs (slug);

update zooget_private.checkout_payments as p set hub_slug = r.hub_slug
from zooget_private.checkout_reservations as r where r.id = p.reservation_id;

update zooget_private.checkout_payments as p set hub_slug = o.hub_slug
from zooget_private.checkout_orders as o where o.reservation_id = p.reservation_id and p.hub_slug is null;

create function zooget_private.snapshot_checkout_payment_hub()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  select r.hub_slug into new.hub_slug
  from zooget_private.checkout_reservations as r where r.id = new.reservation_id;
  return new;
end;
$$;

create trigger snapshot_checkout_payment_hub before insert on zooget_private.checkout_payments
  for each row execute function zooget_private.snapshot_checkout_payment_hub();
revoke all on function zooget_private.snapshot_checkout_payment_hub() from public, anon, authenticated, service_role;

alter table zooget_private.checkout_captures
  add column case_id uuid not null unique default gen_random_uuid();

create index checkout_captures_refund_review_idx
  on zooget_private.checkout_captures (received_at desc, case_id desc) where disposition = 'refund_required';

create table zooget_private.checkout_capture_refunds (
  case_id uuid primary key references zooget_private.checkout_captures (case_id),
  status text not null default 'pending' check (status in ('pending', 'processed', 'failed')),
  provider_refund_id text unique check (provider_refund_id ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  refund_receipt text generated always as ('ZG-L-' || replace(case_id::text, '-', '')) stored,
  created_at timestamptz not null default clock_timestamp(),
  check (status = 'pending' or provider_refund_id is not null)
);

alter table zooget_private.checkout_capture_refunds enable row level security;
revoke all on zooget_private.checkout_capture_refunds from public, anon, authenticated, service_role;

create view zooget_private.capture_refund_candidates as
  select c.case_id, c.received_at, c.amount_paise, c.provider_payment_id, p.hub_slug, o.id as order_id
  from zooget_private.checkout_captures as c
  join zooget_private.checkout_payments as p on p.reservation_id = c.reservation_id
  left join zooget_private.checkout_orders as o on o.reservation_id = c.reservation_id and o.hub_slug = p.hub_slug
  where c.disposition = 'refund_required' and p.razorpay_test
    and c.amount_paise = p.amount_paise and c.currency = p.currency
    and c.provider_payment_id ~ '^pay_[A-Za-z0-9]{1,64}$'
    and p.provider_order_id ~ '^order_[A-Za-z0-9]{1,64}$';

revoke all on zooget_private.capture_refund_candidates from public, anon, authenticated, service_role;

create function public.hub_capture_refunds_v1(p_hub_slug text)
returns table (case_id uuid, received_at timestamptz, amount_paise bigint, status text, order_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if public.admin_hub_access_v1(p_hub_slug) is not true then
    raise exception 'forbidden';
  end if;

  return query
    select c.case_id, c.received_at, c.amount_paise, coalesce(r.status, 'needs_review'), c.order_id
    from zooget_private.capture_refund_candidates as c
    left join zooget_private.checkout_capture_refunds as r on r.case_id = c.case_id
    where c.hub_slug = p_hub_slug
    order by coalesce(r.status in ('processed', 'failed'), false), c.received_at desc, c.case_id desc
    limit 25;
end;
$$;

create function public.staging_capture_refund_v1(p_actor_id uuid, p_case_id uuid, p_start boolean)
returns table (
  case_id uuid, amount_paise bigint, status text, provider_payment_id text, provider_refund_id text, refund_receipt text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub_slug constant text := 'ramanathapuram-city-center';
  v_capture zooget_private.capture_refund_candidates%rowtype;
  v_refund zooget_private.checkout_capture_refunds%rowtype;
begin
  if p_actor_id is null or p_case_id is null or p_start is null then
    raise exception 'invalid_request';
  end if;

  perform 1 from zooget_private.hub_staff_memberships as m
  where m.hub_slug = v_hub_slug and m.user_id = p_actor_id and m.role = 'admin' and m.active for share;
  if not found then
    raise exception 'forbidden';
  end if;

  select c.* into v_capture from zooget_private.capture_refund_candidates as c
  where c.hub_slug = v_hub_slug and c.case_id = p_case_id;
  if not found then
    return;
  end if;

  if p_start then
    insert into zooget_private.checkout_capture_refunds (case_id) values (p_case_id)
    on conflict on constraint checkout_capture_refunds_pkey do nothing;
  end if;

  select r.* into v_refund from zooget_private.checkout_capture_refunds as r where r.case_id = p_case_id;
  if not found then
    raise exception 'refund_not_started';
  end if;

  return query select v_refund.case_id, v_capture.amount_paise, v_refund.status,
    v_capture.provider_payment_id, v_refund.provider_refund_id, v_refund.refund_receipt;
end;
$$;

create function public.record_staging_capture_refund_v1(
  p_case_id uuid, p_provider_payment_id text, p_provider_refund_id text, p_amount_paise bigint, p_status text
)
returns table (
  case_id uuid, amount_paise bigint, status text, provider_payment_id text, provider_refund_id text, refund_receipt text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_capture zooget_private.capture_refund_candidates%rowtype;
  v_refund zooget_private.checkout_capture_refunds%rowtype;
begin
  if (p_status in ('pending', 'processed', 'failed')) is not true
    or (p_provider_refund_id ~ '^rfnd_[A-Za-z0-9]{1,64}$') is not true then
    raise exception 'refund_mismatch';
  end if;

  select c.* into v_capture from zooget_private.capture_refund_candidates as c
  where c.hub_slug = 'ramanathapuram-city-center' and c.case_id = p_case_id;
  if not found or v_capture.provider_payment_id is distinct from p_provider_payment_id
    or v_capture.amount_paise is distinct from p_amount_paise then
    raise exception 'refund_mismatch';
  end if;

  select r.* into v_refund from zooget_private.checkout_capture_refunds as r
  where r.case_id = p_case_id for update;
  if not found or (v_refund.provider_refund_id is not null and v_refund.provider_refund_id <> p_provider_refund_id) then
    raise exception 'refund_mismatch';
  end if;

  if v_refund.status = 'pending' then
    update zooget_private.checkout_capture_refunds as r
    set status = p_status, provider_refund_id = p_provider_refund_id
    where r.case_id = p_case_id returning r.* into v_refund;
  end if;

  return query select v_refund.case_id, v_capture.amount_paise, v_refund.status,
    v_capture.provider_payment_id, v_refund.provider_refund_id, v_refund.refund_receipt;
end;
$$;

revoke all on function public.hub_capture_refunds_v1(text), public.staging_capture_refund_v1(uuid, uuid, boolean),
  public.record_staging_capture_refund_v1(uuid, text, text, bigint, text) from public, anon, authenticated, service_role;
grant execute on function public.hub_capture_refunds_v1(text) to authenticated;
grant execute on function public.staging_capture_refund_v1(uuid, uuid, boolean),
  public.record_staging_capture_refund_v1(uuid, text, text, bigint, text) to service_role;
