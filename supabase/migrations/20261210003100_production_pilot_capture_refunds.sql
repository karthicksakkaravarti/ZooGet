create table zooget_private.pilot_capture_refunds (
  case_id uuid primary key references zooget_private.pilot_payment_review_cases (case_id),
  capture_case_id uuid not null unique references zooget_private.checkout_captures (case_id),
  attempt_id uuid not null unique,
  provider_payment_id text not null unique check (provider_payment_id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$'),
  provider_order_id text not null check (provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$'),
  amount_paise bigint not null check (amount_paise >= 100),
  currency text not null check (currency = 'INR'),
  refund_receipt text generated always as ('ZG-P-' || replace(attempt_id::text, '-', '')) stored,
  reason text not null check (char_length(reason) between 3 and 240
    and reason = regexp_replace(btrim(reason), ' +', ' ', 'g')
    and reason !~ U&'[\0001-\001F\007F-\009F\2028\2029]'),
  status text not null default 'pending' check (status in ('pending', 'processed', 'failed', 'needs_review')),
  provider_refund_id text unique check (provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  prepared_by uuid not null,
  prepared_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  check (status in ('pending', 'needs_review') or provider_refund_id is not null)
);

create table zooget_private.pilot_capture_refund_events (
  event_id uuid primary key default gen_random_uuid(),
  attempt_id uuid not null references zooget_private.pilot_capture_refunds (attempt_id),
  event text not null check (event in ('prepared', 'reconciled')),
  actor_id uuid not null,
  status text not null check (status in ('pending', 'processed', 'failed', 'needs_review')),
  provider_refund_id text check (provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  recorded_at timestamptz not null
);

create index pilot_capture_refund_events_attempt_idx
  on zooget_private.pilot_capture_refund_events (attempt_id, recorded_at);

alter table zooget_private.pilot_capture_refunds enable row level security;
alter table zooget_private.pilot_capture_refund_events enable row level security;
revoke all on table zooget_private.pilot_capture_refunds, zooget_private.pilot_capture_refund_events
  from public, anon, authenticated, service_role;

create function zooget_private.require_pilot_capture_refund_admin(p_user_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if not zooget_private.production_pilot_is_designated() then
    raise exception 'checkout_closed';
  end if;
  if p_user_id is null then
    raise exception 'invalid_request';
  end if;
  perform 1 from zooget_private.hub_staff_memberships m
  where m.hub_slug = 'ramanathapuram-city-center' and m.user_id = p_user_id and m.role = 'admin' and m.active
  for share;
  if not found then
    raise exception 'forbidden';
  end if;
end;
$$;

create function zooget_private.pilot_capture_refund_payload(
  a zooget_private.pilot_capture_refunds, p_should_submit boolean
)
returns table (
  case_id uuid, attempt_id uuid, amount_paise bigint, currency text, status text, provider_payment_id text,
  provider_order_id text, provider_refund_id text, refund_receipt text, idempotency_key text,
  should_submit boolean, reason text, updated_at timestamptz
)
language sql
stable
set search_path = ''
as $$
  select a.case_id, a.attempt_id, a.amount_paise, a.currency, a.status, a.provider_payment_id,
    a.provider_order_id, a.provider_refund_id, a.refund_receipt, a.refund_receipt,
    p_should_submit and a.status = 'pending' and a.provider_refund_id is null, a.reason, a.updated_at;
$$;

create function public.pilot_capture_refund_v1(
  p_user_id uuid, p_case_id uuid, p_action text, p_reason text, p_attempt_id uuid default null
)
returns table (
  case_id uuid, attempt_id uuid, amount_paise bigint, currency text, status text, provider_payment_id text,
  provider_order_id text, provider_refund_id text, refund_receipt text, idempotency_key text,
  should_submit boolean, reason text, updated_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_capture zooget_private.pilot_payment_review_capture%rowtype;
  v_attempt zooget_private.pilot_capture_refunds%rowtype;
  v_reason text := regexp_replace(btrim(p_reason), ' +', ' ', 'g');
  v_now timestamptz;
begin
  perform zooget_private.require_pilot_capture_refund_admin(p_user_id);
  if p_case_id is null or (p_action in ('preview', 'prepare', 'status')) is not true then
    raise exception 'invalid_request';
  end if;
  if p_action = 'prepare' then
    if p_attempt_id is null or (char_length(v_reason) between 3 and 240
      and v_reason !~ U&'[\0001-\001F\007F-\009F\2028\2029]') is not true then
      raise exception 'invalid_request';
    end if;
  elsif p_reason is not null or p_attempt_id is not null then
    raise exception 'invalid_request';
  end if;

  select c.* into v_capture from zooget_private.pilot_payment_review_capture c
  where c.case_id = p_case_id and c.disposition = 'refund_required';
  if not found then return; end if;

  if p_action = 'prepare' then
    -- An already resolved review case cannot create an untracked second attempt.
    if exists (
      select 1 from zooget_private.pilot_payment_review_cases r where r.case_id = p_case_id
        and r.refund_resolved_at is not null
    ) and not exists (
      select 1 from zooget_private.pilot_capture_refunds r where r.case_id = p_case_id
    ) then
      raise exception 'refund_conflict';
    end if;

    v_now := clock_timestamp();
    insert into zooget_private.pilot_capture_refunds (
      case_id, capture_case_id, attempt_id, provider_payment_id, provider_order_id,
      amount_paise, currency, reason, prepared_by, prepared_at, updated_at
    ) values (p_case_id, v_capture.capture_case_id, p_attempt_id, v_capture.provider_payment_id,
      v_capture.provider_order_id, v_capture.amount_paise, v_capture.currency, v_reason, p_user_id, v_now, v_now)
    on conflict do nothing returning * into v_attempt;
    if found then
      insert into zooget_private.pilot_capture_refund_events (attempt_id, event, actor_id, status, recorded_at)
      values (p_attempt_id, 'prepared', p_user_id, 'pending', v_now);
    else
      select r.* into v_attempt from zooget_private.pilot_capture_refunds r where r.case_id = p_case_id for update;
      if not found or v_attempt.attempt_id <> p_attempt_id or v_attempt.reason <> v_reason then
        raise exception 'refund_conflict';
      end if;
    end if;
  else
    select r.* into v_attempt from zooget_private.pilot_capture_refunds r where r.case_id = p_case_id;
    if not found then
      return query select p_case_id, null::uuid, v_capture.amount_paise, v_capture.currency, 'not_started'::text,
        v_capture.provider_payment_id, v_capture.provider_order_id, null::text, null::text, null::text,
        false, null::text, null::timestamptz;
      return;
    end if;
  end if;

  if v_attempt.capture_case_id <> v_capture.capture_case_id or v_attempt.provider_payment_id <> v_capture.provider_payment_id
    or v_attempt.provider_order_id <> v_capture.provider_order_id or v_attempt.amount_paise <> v_capture.amount_paise
    or v_attempt.currency <> v_capture.currency then
    raise exception 'refund_mismatch';
  end if;

  if p_action = 'prepare' and v_attempt.status = 'pending' and v_attempt.provider_refund_id is null then
    -- Wait for any conflicting replay of an existing webhook receipt before
    -- authorizing a provider submission. Reconciliation of an existing refund
    -- remains available when its exact provider evidence can be verified.
    perform 1 from zooget_private.pilot_razorpay_capture_receipts r
    where r.provider_payment_id = v_attempt.provider_payment_id for share;
    if exists (
      select 1 from zooget_private.pilot_razorpay_capture_receipt_conflicts c
      where c.provider_payment_id = v_attempt.provider_payment_id
    ) or exists (
      select 1 from zooget_private.pilot_razorpay_capture_receipts r
      where r.provider_payment_id = v_attempt.provider_payment_id
        and (r.state = 'needs_review' or r.provider_order_id <> v_attempt.provider_order_id
          or r.amount_paise <> v_attempt.amount_paise or r.currency <> v_attempt.currency)
    ) then
      raise exception 'refund_conflict';
    end if;
  end if;

  return query select * from zooget_private.pilot_capture_refund_payload(v_attempt, p_action = 'prepare');
end;
$$;

create function public.record_pilot_capture_refund_v1(
  p_user_id uuid, p_case_id uuid, p_attempt_id uuid, p_provider_payment_id text, p_provider_order_id text,
  p_provider_refund_id text, p_amount_paise bigint, p_currency text, p_refund_receipt text, p_status text
)
returns table (
  case_id uuid, attempt_id uuid, amount_paise bigint, currency text, status text, provider_payment_id text,
  provider_order_id text, provider_refund_id text, refund_receipt text, idempotency_key text,
  should_submit boolean, reason text, updated_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_capture zooget_private.pilot_payment_review_capture%rowtype;
  v_attempt zooget_private.pilot_capture_refunds%rowtype;
  v_refund_id text;
  v_now timestamptz;
begin
  perform zooget_private.require_pilot_capture_refund_admin(p_user_id);
  if p_case_id is null or p_attempt_id is null or
    ((p_status = 'needs_review' and p_provider_refund_id is null) or
      (p_status in ('pending', 'processed', 'failed')
        and p_provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$')) is not true then
    raise exception 'refund_mismatch';
  end if;

  select c.* into v_capture from zooget_private.pilot_payment_review_capture c
  where c.case_id = p_case_id and c.disposition = 'refund_required';
  if not found then raise exception 'refund_mismatch'; end if;

  -- Both prepare and reconcile serialize through this same attempt. The review
  -- registry is updated only after this lock and exact provider verification.
  select r.* into v_attempt from zooget_private.pilot_capture_refunds r where r.case_id = p_case_id for update;
  if not found or v_attempt.attempt_id <> p_attempt_id or v_attempt.capture_case_id <> v_capture.capture_case_id
    or v_attempt.provider_payment_id <> v_capture.provider_payment_id
    or v_attempt.provider_order_id <> v_capture.provider_order_id
    or v_attempt.amount_paise <> v_capture.amount_paise or v_attempt.currency <> v_capture.currency
    or v_attempt.provider_payment_id is distinct from p_provider_payment_id
    or v_attempt.provider_order_id is distinct from p_provider_order_id
    or v_attempt.amount_paise is distinct from p_amount_paise or v_attempt.currency is distinct from p_currency
    or v_attempt.refund_receipt is distinct from p_refund_receipt
    or (v_attempt.provider_refund_id is not null and p_provider_refund_id is not null
      and v_attempt.provider_refund_id <> p_provider_refund_id) then
    raise exception 'refund_mismatch';
  end if;

  v_refund_id := coalesce(v_attempt.provider_refund_id, p_provider_refund_id);
  if v_attempt.status not in ('processed', 'failed')
    and (v_attempt.status <> p_status or v_attempt.provider_refund_id is distinct from v_refund_id) then
    v_now := clock_timestamp();
    begin
      update zooget_private.pilot_capture_refunds r
      set status = p_status, provider_refund_id = v_refund_id, updated_at = v_now
      where r.case_id = p_case_id returning * into strict v_attempt;
    exception when unique_violation then
      raise exception 'refund_mismatch';
    end;
    insert into zooget_private.pilot_capture_refund_events (
      attempt_id, event, actor_id, status, provider_refund_id, recorded_at
    ) values (p_attempt_id, 'reconciled', p_user_id, v_attempt.status, v_attempt.provider_refund_id, v_now);

    if v_attempt.status = 'processed' then
      update zooget_private.pilot_payment_review_cases r set refund_resolved_at = v_now
      where r.case_id = p_case_id and r.refund_resolved_at is null;
    end if;
  end if;

  return query select * from zooget_private.pilot_capture_refund_payload(v_attempt, false);
end;
$$;

revoke all on function zooget_private.require_pilot_capture_refund_admin(uuid),
  zooget_private.pilot_capture_refund_payload(zooget_private.pilot_capture_refunds, boolean),
  public.pilot_capture_refund_v1(uuid, uuid, text, text, uuid),
  public.record_pilot_capture_refund_v1(uuid, uuid, uuid, text, text, text, bigint, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.pilot_capture_refund_v1(uuid, uuid, text, text, uuid),
  public.record_pilot_capture_refund_v1(uuid, uuid, uuid, text, text, text, bigint, text, text, text)
  to service_role;
