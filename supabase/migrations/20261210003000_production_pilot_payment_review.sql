-- Give each provider payment one private mapping to an opaque staff case across both evidence sources.
create table zooget_private.pilot_payment_review_cases (
  case_id uuid primary key default gen_random_uuid(),
  provider_payment_id text not null unique check (provider_payment_id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$'),
  refund_resolved_at timestamptz check (isfinite(refund_resolved_at))
);

create table zooget_private.pilot_payment_replay_audit (
  actor_id uuid not null,
  request_id uuid not null,
  case_id uuid not null references zooget_private.pilot_payment_review_cases (case_id),
  reason text not null check (reason = 'binding_checked'),
  attempted_at timestamptz not null,
  outcome text not null check (outcome in ('unmatched', 'needs_review', 'refund_required', 'resolved')),
  primary key (actor_id, request_id)
);

create index pilot_payment_replay_audit_latest_idx
  on zooget_private.pilot_payment_replay_audit (case_id, attempted_at desc, request_id desc);

alter table zooget_private.pilot_payment_review_cases enable row level security;
alter table zooget_private.pilot_payment_replay_audit enable row level security;
revoke all on table zooget_private.pilot_payment_review_cases, zooget_private.pilot_payment_replay_audit
  from public, anon, authenticated, service_role;

-- Canonical paid-pilot capture evidence also includes direct Edge confirmation, with or without a webhook.
create view zooget_private.pilot_payment_capture_evidence as
  select c.case_id as capture_case_id, c.provider_payment_id, p.provider_order_id, c.reservation_id,
    c.amount_paise, c.currency, c.disposition, c.received_at
  from zooget_private.checkout_captures c
  join zooget_private.checkout_payments p on p.reservation_id = c.reservation_id
  join zooget_private.pilot_checkout_quotes q on q.quote_id = p.pilot_quote_id and q.reservation_id = p.reservation_id
  where zooget_private.production_pilot_is_designated()
    and p.hub_slug = 'ramanathapuram-city-center' and not p.razorpay_test and q.accepted_at is not null
    and q.payable_paise = p.amount_paise and c.amount_paise = p.amount_paise and c.currency = p.currency
    and p.currency = 'INR' and p.provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$'
    and c.provider_payment_id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$';

create view zooget_private.pilot_payment_review_capture as
  select k.case_id, c.capture_case_id, c.provider_payment_id, c.provider_order_id, c.reservation_id,
    c.amount_paise, c.currency, c.disposition, c.received_at
  from zooget_private.pilot_payment_review_cases k
  join zooget_private.pilot_payment_capture_evidence c using (provider_payment_id);

revoke all on zooget_private.pilot_payment_capture_evidence, zooget_private.pilot_payment_review_capture
  from public, anon, authenticated, service_role;

create function zooget_private.register_pilot_payment_review_case()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not zooget_private.production_pilot_is_designated() then return new; end if;
  if tg_table_name = 'checkout_captures' and not exists (
    select 1 from zooget_private.pilot_payment_capture_evidence c where c.provider_payment_id = new.provider_payment_id
  ) then return new; end if;

  insert into zooget_private.pilot_payment_review_cases (provider_payment_id)
  values (new.provider_payment_id)
  on conflict (provider_payment_id) do nothing;
  return new;
end;
$$;

-- A webhook can wait on a simultaneous app capture's owner lock. Register its
-- receipt at commit so it cannot hold the case's unique key while waiting.
create constraint trigger register_pilot_payment_receipt_case
  after insert on zooget_private.pilot_razorpay_capture_receipts deferrable initially deferred
  for each row execute function zooget_private.register_pilot_payment_review_case();
create trigger register_pilot_payment_case after insert on zooget_private.checkout_captures
  for each row execute function zooget_private.register_pilot_payment_review_case();

insert into zooget_private.pilot_payment_review_cases (provider_payment_id)
select r.provider_payment_id from zooget_private.pilot_razorpay_capture_receipts r
where zooget_private.production_pilot_is_designated()
union
select c.provider_payment_id from zooget_private.pilot_payment_capture_evidence c
on conflict (provider_payment_id) do nothing;

create view zooget_private.pilot_payment_review_summary as
  select k.case_id, decision.status,
    case when c.provider_payment_id is null then 'webhook'
      when r.provider_payment_id is null then 'capture' else 'both' end as source,
    coalesce(c.amount_paise, r.amount_paise) as amount_paise, coalesce(c.currency, r.currency) as currency,
    least(r.received_at, c.received_at) as received_at,
    case when decision.status = 'resolved' then coalesce(k.refund_resolved_at, r.finalized_at, c.received_at) end as resolved_at,
    audit.last_retry_at, faults.conflict_count,
    decision.status = 'unmatched' as can_retry,
    coalesce(c.disposition = 'refund_required' and k.refund_resolved_at is null, false) as can_refund
  from zooget_private.pilot_payment_review_cases k
  left join zooget_private.pilot_razorpay_capture_receipts r using (provider_payment_id)
  left join zooget_private.pilot_payment_review_capture c on c.case_id = k.case_id
  cross join lateral (
    select count(*)::integer as conflict_count from zooget_private.pilot_razorpay_capture_receipt_conflicts f
    where f.provider_payment_id = k.provider_payment_id
  ) faults
  cross join lateral (
    select max(a.attempted_at) as last_retry_at from zooget_private.pilot_payment_replay_audit a
    where a.case_id = k.case_id
  ) audit
  cross join lateral (
    select case
      when faults.conflict_count > 0 or r.state = 'needs_review' or (
        r.provider_payment_id is not null and c.provider_payment_id is not null and
        (r.provider_order_id, r.amount_paise, r.currency) is distinct from (c.provider_order_id, c.amount_paise, c.currency)
      ) then 'needs_review'
      when k.refund_resolved_at is not null or c.disposition = 'confirmed' or r.state = 'acknowledged' then 'resolved'
      when c.disposition = 'refund_required' or r.state = 'refund_required' then 'refund_required'
      else 'unmatched'
    end as status
  ) decision
  where r.provider_payment_id is not null or c.provider_payment_id is not null;

revoke all on zooget_private.pilot_payment_review_summary from public, anon, authenticated, service_role;

create function public.hub_pilot_payment_cases_v1(
  p_hub_slug text, p_offset integer default 0, p_include_resolved boolean default false
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'checkout_closed'; end if;
  if not public.admin_hub_access_v1(p_hub_slug) then raise exception 'forbidden'; end if;
  if p_offset is null or p_offset < 0 or p_include_resolved is null then raise exception 'invalid_request'; end if;

  return (
    with rows as materialized (
      select s.* from zooget_private.pilot_payment_review_summary s
      where p_include_resolved or s.status <> 'resolved'
      order by s.received_at desc, s.case_id desc
      limit 26 offset p_offset
    ), page as (
      select r.* from rows r order by r.received_at desc, r.case_id desc limit 25
    )
    select jsonb_build_object('cases', coalesce(jsonb_agg(to_jsonb(p) order by p.received_at desc, p.case_id desc), '[]'),
      'has_more', (select count(*) > 25 from rows))
    from page p
  );
end;
$$;

create function public.hub_pilot_payment_case_v1(p_hub_slug text, p_case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_case jsonb;
  v_payment_id text;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'checkout_closed'; end if;
  if not public.admin_hub_access_v1(p_hub_slug) then raise exception 'forbidden'; end if;
  select to_jsonb(s), k.provider_payment_id into v_case, v_payment_id
  from zooget_private.pilot_payment_review_summary s
  join zooget_private.pilot_payment_review_cases k using (case_id)
  where s.case_id = p_case_id;
  if not found then raise exception 'forbidden'; end if;

  return (
    with conflicts as materialized (
      select f.amount_paise, f.currency, f.received_at, f.provider_order_id
      from zooget_private.pilot_razorpay_capture_receipt_conflicts f
      where f.provider_payment_id = v_payment_id
      order by f.received_at desc, f.provider_order_id desc, f.amount_paise desc, f.currency desc limit 21
    ), conflict_page as (
      select c.* from conflicts c
      order by c.received_at desc, c.provider_order_id desc, c.amount_paise desc, c.currency desc limit 20
    )
    select jsonb_build_object(
      'case', v_case,
      'receipt', (select jsonb_build_object('state', r.state, 'amount_paise', r.amount_paise,
          'currency', r.currency, 'received_at', r.received_at)
        from zooget_private.pilot_razorpay_capture_receipts r where r.provider_payment_id = v_payment_id),
      'capture', (select jsonb_build_object('state', c.disposition, 'amount_paise', c.amount_paise,
          'currency', c.currency, 'received_at', c.received_at)
        from zooget_private.pilot_payment_review_capture c where c.case_id = p_case_id),
      'conflicts', coalesce((select jsonb_agg(jsonb_build_object('state', 'conflict', 'amount_paise', c.amount_paise,
          'currency', c.currency, 'received_at', c.received_at)
        order by c.received_at desc, c.provider_order_id desc, c.amount_paise desc, c.currency desc)
        from conflict_page c), '[]'),
      'has_more_conflicts', (select count(*) > 20 from conflicts),
      'replays', coalesce((select jsonb_agg(jsonb_build_object('attempted_at', a.attempted_at,
          'outcome', a.outcome, 'reason', a.reason) order by a.attempted_at desc, a.request_id desc)
        from (select audit.attempted_at, audit.outcome, audit.reason, audit.request_id
          from zooget_private.pilot_payment_replay_audit audit where audit.case_id = p_case_id
          order by audit.attempted_at desc, audit.request_id desc limit 10) a), '[]')
    )
  );
end;
$$;

create function public.hub_pilot_retry_payment_case_v1(
  p_hub_slug text, p_case_id uuid, p_request_id uuid, p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_audit zooget_private.pilot_payment_replay_audit%rowtype;
  v_receipt zooget_private.pilot_razorpay_capture_receipts%rowtype;
  v_status text;
  v_attempted_at timestamptz;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'checkout_closed'; end if;
  perform zooget_private.lock_admin_membership(p_hub_slug);
  if p_case_id is null or p_request_id is null or p_reason is distinct from 'binding_checked' then
    raise exception 'invalid_request';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Payment review requires READ COMMITTED isolation';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_actor_id::text || ':' || p_request_id::text, 912639));
  select a.* into v_audit from zooget_private.pilot_payment_replay_audit a
  where a.actor_id = v_actor_id and a.request_id = p_request_id;
  if found then
    if v_audit.case_id is distinct from p_case_id or v_audit.reason is distinct from p_reason then
      raise exception 'request_conflict';
    end if;
    return jsonb_build_object('case_id', p_case_id, 'status', v_audit.outcome, 'attempted_at', v_audit.attempted_at);
  end if;

  if not exists (select 1 from zooget_private.pilot_payment_review_cases k where k.case_id = p_case_id) then
    raise exception 'forbidden';
  end if;
  -- Match the webhook lock order. A divergent signed tuple is recorded under this same receipt lock.
  select r.* into v_receipt from zooget_private.pilot_payment_review_cases k
  join zooget_private.pilot_razorpay_capture_receipts r using (provider_payment_id)
  where k.case_id = p_case_id for update of r;
  if not found or not exists (
    select 1 from zooget_private.pilot_payment_review_summary s where s.case_id = p_case_id and s.can_retry
  ) then raise exception 'case_not_retryable'; end if;

  v_attempted_at := clock_timestamp();
  -- Admins submit only an opaque case. The verified webhook tuple supplies all provider evidence.
  begin
    perform public.pilot_receive_razorpay_capture_v1(
      v_receipt.provider_order_id, v_receipt.provider_payment_id, v_receipt.amount_paise, v_receipt.currency);
  exception when others then
    -- Keep internal database errors and provider identifiers out of authenticated RPC responses.
    raise exception 'review_retry_failed';
  end;
  select s.status into strict v_status from zooget_private.pilot_payment_review_summary s where s.case_id = p_case_id;
  insert into zooget_private.pilot_payment_replay_audit (actor_id, request_id, case_id, reason, attempted_at, outcome)
  values (v_actor_id, p_request_id, p_case_id, p_reason, v_attempted_at, v_status);

  return jsonb_build_object('case_id', p_case_id, 'status', v_status, 'attempted_at', v_attempted_at);
end;
$$;

revoke all on function zooget_private.register_pilot_payment_review_case(),
  public.hub_pilot_payment_cases_v1(text, integer, boolean),
  public.hub_pilot_payment_case_v1(text, uuid),
  public.hub_pilot_retry_payment_case_v1(text, uuid, uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.hub_pilot_payment_cases_v1(text, integer, boolean),
  public.hub_pilot_payment_case_v1(text, uuid),
  public.hub_pilot_retry_payment_case_v1(text, uuid, uuid, text)
  to authenticated;
