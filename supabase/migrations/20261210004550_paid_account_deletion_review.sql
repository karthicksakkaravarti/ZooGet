-- Privacy review is separately authorized. A hub admin has no access until
-- an owner records a dedicated grant. This migration seeds no grants or policy.
create table zooget_private.pilot_account_deletion_review_entitlements (
  grant_id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  role text not null check (role in ('finance', 'operations')),
  approval_reference text not null check (char_length(approval_reference) between 3 and 200
    and approval_reference = btrim(approval_reference) and approval_reference !~ '[[:cntrl:]]'),
  granted_by uuid not null,
  granted_at timestamptz not null check (isfinite(granted_at)),
  revoked_at timestamptz check (isfinite(revoked_at) and revoked_at >= granted_at)
);
create unique index pilot_deletion_review_one_active_grant_per_role
  on zooget_private.pilot_account_deletion_review_entitlements (user_id, role) where revoked_at is null;

create function zooget_private.guard_pilot_deletion_review_grant()
returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.grant_id, new.user_id, new.role, new.approval_reference, new.granted_by, new.granted_at)
      is distinct from (old.grant_id, old.user_id, old.role, old.approval_reference, old.granted_by, old.granted_at)
    or (old.revoked_at is not null and new.revoked_at is distinct from old.revoked_at) then
    raise exception 'deletion_policy_immutable';
  end if;
  return new;
end;
$$;

create trigger guard_pilot_deletion_review_grant before update on zooget_private.pilot_account_deletion_review_entitlements
  for each row execute function zooget_private.guard_pilot_deletion_review_grant();

-- Intake policy approval does not authorize review disposition or erasure.
create table zooget_private.pilot_account_deletion_disposition_policies (
  revision uuid primary key default gen_random_uuid(),
  approval_reference text not null check (char_length(approval_reference) between 3 and 200
    and approval_reference = btrim(approval_reference) and approval_reference !~ '[[:cntrl:]]'),
  finance_evidence_max_age_seconds integer not null check (finance_evidence_max_age_seconds > 0),
  disposition_reference text not null check (char_length(disposition_reference) between 3 and 512
    and disposition_reference = btrim(disposition_reference) and disposition_reference !~ '[[:cntrl:]]'),
  approved_by uuid not null,
  approved_at timestamptz not null check (isfinite(approved_at)),
  active boolean not null default false
);
create unique index pilot_deletion_one_active_disposition_policy
  on zooget_private.pilot_account_deletion_disposition_policies (active) where active;
create trigger guard_pilot_deletion_disposition_policy_terms before update of revision, approval_reference,
  disposition_reference, finance_evidence_max_age_seconds, approved_by, approved_at on zooget_private.pilot_account_deletion_disposition_policies
  for each row execute function zooget_private.reject_pilot_account_deletion_policy_edit();

create table zooget_private.pilot_account_deletion_reviews (
  request_id uuid primary key references zooget_private.pilot_account_deletion_requests (request_id),
  updated_at timestamptz not null check (isfinite(updated_at)),
  state text not null default 'under_review' check (state in ('under_review','ready_for_erasure')),
  finance_grant_id uuid references zooget_private.pilot_account_deletion_review_entitlements (grant_id),
  finance_reviewed_at timestamptz,
  finance_verified_at timestamptz check (isfinite(finance_verified_at)),
  finance_revision text check (finance_revision collate "C" ~ '^[a-f0-9]{64}$'),
  dispute_status text check (dispute_status in ('clear','open','unknown')),
  settlement_status text check (settlement_status in ('clear','open','unknown')),
  recall_followup_status text check (recall_followup_status in ('clear','open','unknown')),
  operations_grant_id uuid references zooget_private.pilot_account_deletion_review_entitlements (grant_id),
  operations_reviewed_at timestamptz,
  operations_revision text check (operations_revision collate "C" ~ '^[a-f0-9]{64}$'),
  ready_at timestamptz,
  ready_snapshot_revision text check (ready_snapshot_revision collate "C" ~ '^[a-f0-9]{64}$'),
  disposition_policy_revision uuid references zooget_private.pilot_account_deletion_disposition_policies (revision),
  check (num_nonnulls(finance_grant_id, finance_reviewed_at, finance_verified_at, finance_revision, dispute_status, settlement_status) in (0,6)),
  check (num_nonnulls(operations_grant_id, operations_reviewed_at, operations_revision, recall_followup_status) in (0,4)),
  check ((state = 'ready_for_erasure' and num_nonnulls(ready_at, ready_snapshot_revision, disposition_policy_revision) = 3)
    or (state = 'under_review' and num_nonnulls(ready_at, ready_snapshot_revision, disposition_policy_revision) = 0))
);

create index pilot_account_deletion_request_queue
  on zooget_private.pilot_account_deletion_requests (requested_at desc, request_id desc);

create table zooget_private.pilot_account_deletion_review_events (
  request_id uuid not null references zooget_private.pilot_account_deletion_requests (request_id),
  operation_id uuid not null,
  actor_grant_id uuid not null references zooget_private.pilot_account_deletion_review_entitlements (grant_id),
  action text not null check (action in ('start_review','record_finance','record_operations','mark_ready')),
  expected_updated_at timestamptz not null,
  expected_snapshot_revision text not null check (expected_snapshot_revision collate "C" ~ '^[a-f0-9]{64}$'),
  evidence_reference text,
  dispute_status text,
  settlement_status text,
  evidence_verified_at timestamptz,
  recall_followup_status text,
  resulting_state text not null check (resulting_state in ('under_review','ready_for_erasure')),
  finance_revision text not null check (finance_revision collate "C" ~ '^[a-f0-9]{64}$'),
  operations_revision text not null check (operations_revision collate "C" ~ '^[a-f0-9]{64}$'),
  disposition_policy_revision uuid references zooget_private.pilot_account_deletion_disposition_policies (revision),
  recorded_at timestamptz not null check (isfinite(recorded_at)),
  primary key (request_id, operation_id)
);

alter table zooget_private.pilot_account_deletion_review_entitlements enable row level security;
alter table zooget_private.pilot_account_deletion_disposition_policies enable row level security;
alter table zooget_private.pilot_account_deletion_reviews enable row level security;
alter table zooget_private.pilot_account_deletion_review_events enable row level security;
revoke all on table zooget_private.pilot_account_deletion_review_entitlements,
  zooget_private.pilot_account_deletion_disposition_policies, zooget_private.pilot_account_deletion_reviews,
  zooget_private.pilot_account_deletion_review_events from public, anon, authenticated, service_role;

-- Derive a coherent operational snapshot without copying names, addresses,
-- phone numbers or provider payloads into the privacy review ledger.
create function zooget_private.pilot_account_deletion_review_snapshot(p_user_id uuid, p_at timestamptz)
returns table (finance_revision text, operations_revision text, blockers jsonb)
language sql stable set search_path = '' set timezone = 'UTC' as $$
  with reservations as materialized (
    select r.id, r.expires_at, r.released_at, r.released_at is null and r.expires_at > p_at as open
    from zooget_private.checkout_reservations r
    where r.user_id = p_user_id
  ), payments as materialized (
    select p.reservation_id, p.provider_order_id, p.pilot_quote_id, p.amount_paise, p.currency, p.razorpay_test
    from reservations r join zooget_private.checkout_payments p on p.reservation_id = r.id
  ), captures as materialized (
    select c.case_id, c.reservation_id, c.provider_payment_id, p.provider_order_id, c.amount_paise, c.currency, c.disposition,
      evidence.capture_case_id is not null as verified
    from payments p join zooget_private.checkout_captures c using (reservation_id)
    left join zooget_private.pilot_payment_capture_evidence evidence
      on evidence.provider_payment_id = c.provider_payment_id and evidence.capture_case_id = c.case_id
  ), receipts as materialized (
    select r.provider_payment_id, r.provider_order_id, r.reservation_id, r.amount_paise, r.currency, r.state
    from zooget_private.pilot_razorpay_capture_receipts r
    where exists (select 1 from payments p where r.provider_order_id = p.provider_order_id or r.reservation_id = p.reservation_id)
      or exists (select 1 from captures c where r.provider_payment_id = c.provider_payment_id)
      or exists (
        select 1 from zooget_private.pilot_razorpay_capture_receipt_conflicts f
        join payments p on p.provider_order_id = f.provider_order_id where f.provider_payment_id = r.provider_payment_id
      )
  ), cases as materialized (
    select e.provider_payment_id, k.case_id, k.refund_resolved_at, s.status, s.conflict_count
    from (
      select r.provider_payment_id from receipts r union select c.provider_payment_id from captures c
    ) e
    left join zooget_private.pilot_payment_review_cases k using (provider_payment_id)
    left join zooget_private.pilot_payment_review_summary s on s.case_id = k.case_id
  ), orders as materialized (
    select o.id, o.reservation_id, o.status, o.fulfillment_updated_at,
      zooget_private.pilot_fulfillment_order_is_eligible(o.id) as canonical,
      exists (select 1 from zooget_private.order_delivery_challenges d where d.order_id = o.id) as live_challenge
    from reservations r join zooget_private.checkout_orders o on o.reservation_id = r.id
  ), recalls as materialized (
    select distinct o.id as order_id, recall.recall_id
    from orders o join zooget_private.order_inventory_lots t on t.order_id = o.id
    join zooget_private.product_recalls recall using (lot_id)
  ), refunds as materialized (
    select 'late_capture'::text as ledger, f.attempt_id, f.provider_payment_id, f.provider_refund_id, f.amount_paise,
      f.currency, f.status, f.updated_at, f.provider_order_id, f.capture_case_id, f.case_id as review_case_id,
      null::uuid as order_id, null::bigint as captured_amount_paise
    from cases k join zooget_private.pilot_capture_refunds f on f.case_id = k.case_id
    union all
    select 'cancelled_order', f.attempt_id, f.provider_payment_id, f.provider_refund_id, f.amount_paise,
      f.currency, f.refund_status, f.updated_at, f.provider_order_id, f.capture_case_id, null, f.order_id, null
    from orders o join zooget_private.pilot_order_cancellations f on f.order_id = o.id
    union all
    select 'order_item', f.attempt_id, f.provider_payment_id, f.provider_refund_id, f.amount_paise,
      f.currency, f.refund_status, f.updated_at, f.provider_order_id, f.capture_case_id, null, f.order_id, f.captured_amount_paise
    from orders o join zooget_private.pilot_item_refunds f on f.order_id = o.id
  ), refund_evidence as materialized (
    select f.*, coalesce(b.provider_refund_id is not null and c.verified and
      case f.ledger when 'late_capture' then c.disposition = 'refund_required' and c.amount_paise = f.amount_paise
        and k.case_id = f.review_case_id and k.refund_resolved_at is not null
      when 'cancelled_order' then c.disposition = 'confirmed' and c.amount_paise = f.amount_paise
        and o.canonical and o.status = 'cancelled' and o.reservation_id = c.reservation_id
      when 'order_item' then c.disposition = 'confirmed' and c.amount_paise = f.captured_amount_paise
        and f.amount_paise <= c.amount_paise and o.canonical and o.status = 'delivered' and o.reservation_id = c.reservation_id
      end, false) as verified_binding
    from refunds f left join zooget_private.pilot_provider_refund_bindings b on b.provider_refund_id = f.provider_refund_id
      and b.ledger = f.ledger and b.attempt_id = f.attempt_id
    left join cases k on k.provider_payment_id = f.provider_payment_id
    left join captures c on (c.case_id,c.provider_payment_id,c.provider_order_id,c.currency)
      = (f.capture_case_id,f.provider_payment_id,f.provider_order_id,f.currency)
    left join orders o on o.id = f.order_id
  ), tickets as materialized (
    select t.ticket_id, t.order_id, t.category, t.resolved_at
    from orders o join zooget_private.order_support_tickets t on t.order_id = o.id
  ), staff as materialized (
    select 'membership'::text as kind, m.hub_slug as reference, m.role, m.active
    from zooget_private.hub_staff_memberships m where m.user_id = p_user_id
    union all
    select 'rider', r.id::text, 'rider', true from zooget_private.checkout_orders r where r.rider_id = p_user_id
  ), counts as (
    select jsonb_build_object(
      'open_holds', (select count(*) from reservations r where r.open),
      'unbound_payments', (select count(*) from payments p where p.provider_order_id is null),
      'bound_payments_without_capture', (select count(*) from payments p where p.provider_order_id is not null
        and not exists (select 1 from captures c where c.reservation_id = p.reservation_id and c.verified)),
      'ambiguous_captures', (select count(*) from cases k where k.status is null or k.status in ('unmatched','needs_review')
        or exists (select 1 from captures c where c.provider_payment_id = k.provider_payment_id and (
          not c.verified or (c.disposition = 'confirmed' and not exists (
            select 1 from orders o where o.reservation_id = c.reservation_id and o.canonical
          ))
        ))
        or exists (select 1 from receipts r where r.provider_payment_id = k.provider_payment_id and not exists (
          select 1 from captures c where c.provider_payment_id = r.provider_payment_id and c.verified
        ))),
      'unresolved_refunds', (select count(*) from refund_evidence f where f.status <> 'processed' or not f.verified_binding)
        + (select count(*) from captures c where c.disposition = 'refund_required'
          and not exists (select 1 from refund_evidence f where f.ledger = 'late_capture'
            and f.provider_payment_id = c.provider_payment_id))
        + (select count(*) from orders o where o.status = 'cancelled'
          and not exists (select 1 from zooget_private.pilot_order_cancellations a where a.order_id = o.id)),
      'open_fulfillment', (select count(*) from orders o
        where o.status not in ('delivered','cancelled') or not o.canonical or o.live_challenge),
      'recall_followup_holds', (select count(*) from recalls),
      'open_support', (select count(*) from tickets t where t.resolved_at is null),
      'staff_conflicts', (select count(*) from staff)
    ) as blockers
  )
  select encode(sha256(convert_to(jsonb_build_array(
      (select jsonb_agg(to_jsonb(p) order by p.reservation_id) from payments p),
      (select jsonb_agg(to_jsonb(c) order by c.case_id) from captures c),
      (select jsonb_agg(to_jsonb(r) order by r.provider_payment_id) from receipts r),
      (select jsonb_agg(to_jsonb(k) order by k.provider_payment_id) from cases k),
      (select jsonb_agg(to_jsonb(f) order by f.attempt_id) from refund_evidence f)
    )::text,'UTF8')),'hex'),
    encode(sha256(convert_to(jsonb_build_array(
      (select jsonb_agg(to_jsonb(r) order by r.id) from reservations r),
      (select jsonb_agg(to_jsonb(o) order by o.id) from orders o),
      (select jsonb_agg(to_jsonb(c) order by c.order_id,c.recall_id) from recalls c),
      (select jsonb_agg(to_jsonb(t) order by t.ticket_id) from tickets t),
      (select jsonb_agg(to_jsonb(s) order by s.kind,s.reference,s.role) from staff s)
    )::text,'UTF8')),'hex'),
    counts.blockers
  from counts;
$$;

create function zooget_private.pilot_deletion_review_grant_is_current(p_grant_id uuid, p_role text, p_at timestamptz)
returns boolean language sql stable set search_path = '' as $$
  select exists (
    select 1 from zooget_private.pilot_account_deletion_review_entitlements g
    join zooget_private.hub_staff_memberships m on m.user_id = g.user_id and m.role = 'admin' and m.active
      and m.hub_slug = 'ramanathapuram-city-center'
    where g.grant_id = p_grant_id and g.role = p_role and g.granted_at <= p_at and g.revoked_at is null
  );
$$;

create function public.hub_pilot_account_deletion_review_access_v1(p_hub_slug text)
returns table (finance boolean, operations boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'deletion_unavailable'; end if;
  if p_hub_slug is distinct from 'ramanathapuram-city-center' then raise insufficient_privilege using message = 'forbidden'; end if;
  perform zooget_private.require_pilot_staff_mfa();
  if public.admin_hub_access_v1(p_hub_slug) is not true then raise insufficient_privilege using message = 'forbidden'; end if;

  return query select coalesce(bool_or(g.role = 'finance'),false), coalesce(bool_or(g.role = 'operations'),false)
  from zooget_private.pilot_account_deletion_review_entitlements g
  where g.user_id = auth.uid() and g.granted_at <= statement_timestamp() and g.revoked_at is null;
end;
$$;

create function zooget_private.pilot_account_deletion_review_row(
  d zooget_private.pilot_account_deletion_requests, p_at timestamptz
)
returns table (request_id uuid, status text, requested_at timestamptz, updated_at timestamptz,
  snapshot_revision text, finance_reviewed_at timestamptz, operations_reviewed_at timestamptz, blockers jsonb)
language sql stable set search_path = '' as $$
  select d.request_id, case
    when review.request_id is null then 'requested'
    when review.state = 'ready_for_erasure' and readiness.no_blockers
      and review.ready_snapshot_revision = current_revision.id and review.disposition_policy_revision = policy.revision
      then 'ready_for_erasure'
    else 'under_review'
  end, d.requested_at, coalesce(review.updated_at,d.requested_at), current_revision.id,
  review.finance_reviewed_at, review.operations_reviewed_at, reasons.blockers
  from zooget_private.pilot_account_deletion_review_snapshot(d.user_id, p_at) facts
  left join zooget_private.pilot_account_deletion_reviews review on review.request_id = d.request_id
  left join zooget_private.pilot_account_deletion_review_entitlements f on f.grant_id = review.finance_grant_id
  left join zooget_private.pilot_account_deletion_review_entitlements o on o.grant_id = review.operations_grant_id
  left join lateral (
    select p.revision, p.finance_evidence_max_age_seconds from zooget_private.pilot_account_deletion_disposition_policies p
    where p.active and p.approved_at <= p_at
  ) policy on true
  cross join lateral (
    select encode(sha256(convert_to(jsonb_build_array(d.request_id, facts.finance_revision,
      facts.operations_revision, policy.revision)::text,'UTF8')),'hex') as id,
      (review.finance_revision = facts.finance_revision and review.finance_verified_at <= p_at
        and p_at < review.finance_verified_at + make_interval(secs => policy.finance_evidence_max_age_seconds)
        and zooget_private.pilot_deletion_review_grant_is_current(review.finance_grant_id,'finance',p_at)) is true as finance_current,
      (review.operations_revision = facts.operations_revision and
        zooget_private.pilot_deletion_review_grant_is_current(review.operations_grant_id,'operations',p_at)) is true as operations_current
  ) current_revision
  cross join lateral (
    select facts.blockers || jsonb_build_object(
      'dispute_holds', case when current_revision.finance_current and review.dispute_status = 'clear' then 0 else 1 end,
      'settlement_holds', case when current_revision.finance_current and review.settlement_status = 'clear' then 0 else 1 end,
      'recall_followup_holds', case
        when current_revision.operations_current and review.recall_followup_status = 'clear' then 0
        when review.recall_followup_status in ('open','unknown') then greatest(1,(facts.blockers->>'recall_followup_holds')::bigint)
        else (facts.blockers->>'recall_followup_holds')::bigint end,
      'finance_review_required', case when current_revision.finance_current then 0 else 1 end,
      'operations_review_required', case when current_revision.operations_current and f.user_id is distinct from o.user_id then 0 else 1 end,
      'disposition_approval_missing', case when policy.revision is null then 1 else 0 end
    ) as blockers
  ) reasons
  cross join lateral (
    select not exists (select 1 from jsonb_each_text(reasons.blockers) b where b.value::bigint <> 0) as no_blockers
  ) readiness;
$$;

create function public.hub_pilot_account_deletion_reviews_v1(
  p_hub_slug text, p_before_requested_at timestamptz default null, p_before_request_id uuid default null
)
returns table (request_id uuid, status text, requested_at timestamptz, updated_at timestamptz,
  snapshot_revision text, finance_reviewed_at timestamptz, operations_reviewed_at timestamptz, blockers jsonb)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (
    select 1 from public.hub_pilot_account_deletion_review_access_v1(p_hub_slug) a where a.finance or a.operations
  ) then raise insufficient_privilege using message = 'forbidden'; end if;

  if (p_before_requested_at is null) <> (p_before_request_id is null)
    or (p_before_requested_at is not null and not isfinite(p_before_requested_at)) then
    raise exception 'invalid_request';
  end if;

  return query
    with reviews as materialized (
      select r.request_id from zooget_private.pilot_account_deletion_requests r
      where p_before_requested_at is null or (r.requested_at,r.request_id) < (p_before_requested_at,p_before_request_id)
      order by r.requested_at desc, r.request_id desc limit 25
    )
    select s.* from reviews ids join zooget_private.pilot_account_deletion_requests r using (request_id)
    cross join lateral zooget_private.pilot_account_deletion_review_row(r,statement_timestamp()) s
    order by s.requested_at desc, s.request_id desc;
end;
$$;

create function public.review_pilot_account_deletion_v1(
  p_request_id uuid, p_action text, p_operation_id uuid, p_expected_updated_at timestamptz, p_expected_snapshot_revision text,
  p_evidence_reference text default null, p_dispute_status text default null, p_settlement_status text default null,
  p_evidence_verified_at timestamptz default null, p_recall_followup_status text default null
)
returns table (request_id uuid, status text, requested_at timestamptz, updated_at timestamptz,
  snapshot_revision text, finance_reviewed_at timestamptz, operations_reviewed_at timestamptz, blockers jsonb)
language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_access record;
  v_grant uuid;
  v_request zooget_private.pilot_account_deletion_requests;
  v_review zooget_private.pilot_account_deletion_reviews;
  v_event zooget_private.pilot_account_deletion_review_events;
  v_current record;
  v_facts record;
  v_policy uuid;
  v_evidence text := btrim(p_evidence_reference);
  v_now timestamptz;
  v_updated_at timestamptz;
begin
  if p_request_id is null or p_operation_id is null or isfinite(p_expected_updated_at) is not true
    or (p_expected_snapshot_revision collate "C" ~ '^[a-f0-9]{64}$') is not true
    or (p_action in ('start_review','record_finance','record_operations','mark_ready')) is not true
    or (case when p_action in ('record_finance','record_operations')
      then (v_evidence collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true
      else p_evidence_reference is not null end)
    or (case when p_action = 'record_finance' then (p_dispute_status in ('clear','open','unknown')) is not true
      or (p_settlement_status in ('clear','open','unknown')) is not true or isfinite(p_evidence_verified_at) is not true
      else p_dispute_status is not null or p_settlement_status is not null or p_evidence_verified_at is not null end)
    or (case when p_action = 'record_operations' then (p_recall_followup_status in ('clear','open','unknown')) is not true
      else p_recall_followup_status is not null end)
    then raise exception 'invalid_request';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Privacy review requires READ COMMITTED isolation';
  end if;

  select * into strict v_access from public.hub_pilot_account_deletion_review_access_v1('ramanathapuram-city-center');
  select g.grant_id into v_grant from zooget_private.pilot_account_deletion_review_entitlements g
  join zooget_private.hub_staff_memberships m on m.user_id = g.user_id and m.role = 'admin' and m.active
    and m.hub_slug = 'ramanathapuram-city-center'
  where g.user_id = v_actor and g.granted_at <= clock_timestamp() and g.revoked_at is null
    and (case when p_action = 'record_finance' then v_access.finance and g.role = 'finance'
      when p_action in ('record_operations','mark_ready') then v_access.operations and g.role = 'operations'
      else (v_access.finance and g.role = 'finance') or (v_access.operations and g.role = 'operations') end)
  order by g.role limit 1 for share of g, m;
  if not found then raise insufficient_privilege using message = 'forbidden'; end if;

  select r.* into v_request from zooget_private.pilot_account_deletion_requests r where r.request_id = p_request_id;
  if not found then raise exception 'request_not_found'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_request.user_id::text,912610));
  perform 1 from zooget_private.pilot_account_deletion_requests r where r.request_id = p_request_id for update;
  if not found then raise exception 'request_not_found'; end if;

  select e.* into v_event from zooget_private.pilot_account_deletion_review_events e
  where e.request_id = p_request_id and e.operation_id = p_operation_id;
  if found then
    if (v_event.actor_grant_id,v_event.action,v_event.expected_updated_at,v_event.expected_snapshot_revision,
        v_event.evidence_reference,v_event.dispute_status,v_event.settlement_status,v_event.evidence_verified_at,v_event.recall_followup_status)
      is distinct from (v_grant,p_action,p_expected_updated_at,p_expected_snapshot_revision,v_evidence,p_dispute_status,
        p_settlement_status,p_evidence_verified_at,p_recall_followup_status)
      then raise exception 'request_conflict';
    end if;
    return query select s.* from zooget_private.pilot_account_deletion_review_row(v_request,clock_timestamp()) s;
    return;
  end if;

  -- Stabilize buyer-owned orders against concurrent support, fulfillment and
  -- order-refund writes. Provider evidence still proceeds. Any evidence change
  -- invalidates readiness, and future erasure must check eligibility again.
  perform 1 from zooget_private.checkout_orders o join zooget_private.checkout_reservations r on r.id = o.reservation_id
  where r.user_id = v_request.user_id order by o.id for share of o;

  v_now := clock_timestamp();
  if p_action = 'record_finance' and not (p_evidence_verified_at between v_request.requested_at and v_now) then
    raise exception 'invalid_request';
  end if;
  select p.revision into v_policy from zooget_private.pilot_account_deletion_disposition_policies p
  where p.active and p.approved_at <= v_now for share;
  select * into strict v_current from zooget_private.pilot_account_deletion_review_row(v_request,v_now);
  if (v_current.updated_at,v_current.snapshot_revision) is distinct from (p_expected_updated_at,p_expected_snapshot_revision)
    then raise exception 'stale_review';
  end if;
  if (p_action = 'start_review' and v_current.status <> 'requested')
    or (p_action <> 'start_review' and v_current.status <> 'under_review') then raise exception 'review_blocked';
  end if;

  -- Audit exactly the financial and operational snapshots against which the
  -- reviewer asserted evidence, even if both still have work outstanding.
  select * into strict v_facts from zooget_private.pilot_account_deletion_review_snapshot(v_request.user_id,v_now);
  if v_current.snapshot_revision is distinct from encode(sha256(convert_to(jsonb_build_array(v_request.request_id,
      v_facts.finance_revision,v_facts.operations_revision,v_policy)::text,'UTF8')),'hex') then
    raise exception 'stale_review';
  end if;
  v_updated_at := greatest(clock_timestamp(),v_current.updated_at + interval '1 microsecond');

  if p_action = 'start_review' then
    insert into zooget_private.pilot_account_deletion_reviews as r (request_id,updated_at)
    values (p_request_id,v_updated_at) returning * into v_review;
  elsif p_action = 'mark_ready' then
    if v_policy is null or exists (select 1 from jsonb_each_text(v_current.blockers) b where b.value::bigint <> 0) then
      raise exception 'review_blocked';
    end if;
    update zooget_private.pilot_account_deletion_reviews r
    set updated_at = v_updated_at, state = 'ready_for_erasure', ready_at = v_updated_at,
      ready_snapshot_revision = v_current.snapshot_revision, disposition_policy_revision = v_policy
    where r.request_id = p_request_id returning * into v_review;
  elsif p_action = 'record_finance' then
    update zooget_private.pilot_account_deletion_reviews r
    set updated_at = v_updated_at, state = 'under_review', ready_at = null, ready_snapshot_revision = null,
      disposition_policy_revision = null, finance_grant_id = v_grant, finance_reviewed_at = v_updated_at,
      finance_revision = v_facts.finance_revision, finance_verified_at = p_evidence_verified_at,
      dispute_status = p_dispute_status, settlement_status = p_settlement_status
    where r.request_id = p_request_id returning * into v_review;
  else
    update zooget_private.pilot_account_deletion_reviews r
    set updated_at = v_updated_at, state = 'under_review', ready_at = null, ready_snapshot_revision = null,
      disposition_policy_revision = null, operations_grant_id = v_grant, operations_reviewed_at = v_updated_at,
      operations_revision = v_facts.operations_revision, recall_followup_status = p_recall_followup_status
    where r.request_id = p_request_id returning * into v_review;
  end if;

  insert into zooget_private.pilot_account_deletion_review_events (request_id, operation_id, actor_grant_id, action,
    expected_updated_at, expected_snapshot_revision, evidence_reference, dispute_status, settlement_status, evidence_verified_at,
    recall_followup_status, resulting_state, finance_revision, operations_revision, disposition_policy_revision, recorded_at)
  values (p_request_id,p_operation_id,v_grant,p_action,p_expected_updated_at,p_expected_snapshot_revision,v_evidence,
    p_dispute_status,p_settlement_status,p_evidence_verified_at,p_recall_followup_status,v_review.state,v_facts.finance_revision,
    v_facts.operations_revision,v_review.disposition_policy_revision,v_updated_at);

  return query select s.* from zooget_private.pilot_account_deletion_review_row(v_request,clock_timestamp()) s;
end;
$$;

-- The proof-only reader can report progress. The request writer still emits
-- 'requested' for both a new acceptance and an exact acceptance replay.
create or replace function public.pilot_account_deletion_request_status_v1(p_request_id uuid, p_receipt_hash text)
returns table (status text, requested_at timestamptz)
language sql stable security definer set search_path = '' as $$
  with receipt as materialized (
    select r.request_id from zooget_private.pilot_account_deletion_requests r
    where zooget_private.production_pilot_is_designated() and r.request_id = p_request_id
      and r.receipt_hash = p_receipt_hash and p_receipt_hash collate "C" ~ '^[a-f0-9]{64}$'
  )
  select s.status, s.requested_at from receipt ids join zooget_private.pilot_account_deletion_requests r using (request_id)
  cross join lateral zooget_private.pilot_account_deletion_review_row(r,statement_timestamp()) s;
$$;

-- Reference-only drilldown is separate from the queue and proof status.
create function public.hub_pilot_account_deletion_review_detail_v1(
  p_hub_slug text, p_request_id uuid, p_kind text, p_offset integer default 0
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_access record;
  v_buyer uuid;
begin
  select * into strict v_access from public.hub_pilot_account_deletion_review_access_v1(p_hub_slug);
  if not (v_access.finance or v_access.operations) then raise insufficient_privilege using message = 'forbidden'; end if;
  if p_request_id is null or (p_kind in ('order','support_case','recall','provider_order','provider_payment','provider_receipt')) is not true
    or p_offset is null or p_offset < 0 then raise exception 'invalid_request';
  end if;
  if p_kind in ('provider_order','provider_payment','provider_receipt') and not v_access.finance then
    raise insufficient_privilege using message = 'forbidden';
  end if;
  select r.user_id into v_buyer from zooget_private.pilot_account_deletion_requests r where r.request_id = p_request_id;
  if not found then raise exception 'request_not_found'; end if;

  return (
    with reservations as materialized (
      select r.id from zooget_private.checkout_reservations r where r.user_id = v_buyer
    ), orders as materialized (
      select o.id from reservations r join zooget_private.checkout_orders o on o.reservation_id = r.id
    ), payments as materialized (
      select p.reservation_id, p.provider_order_id, p.receipt
      from reservations r join zooget_private.checkout_payments p on p.reservation_id = r.id
    ), refs as (
      select o.id::text as ref from orders o where p_kind = 'order'
      union
      select t.ticket_id::text from orders o join zooget_private.order_support_tickets t on t.order_id = o.id
      where p_kind = 'support_case' and t.resolved_at is null
      union
      select recall.recall_id::text from orders o join zooget_private.order_inventory_lots t on t.order_id = o.id
      join zooget_private.product_recalls recall using (lot_id) where p_kind = 'recall'
      union
      select p.provider_order_id from payments p where p_kind = 'provider_order' and p.provider_order_id is not null
      union
      select p.receipt from payments p where p_kind = 'provider_receipt' and p.receipt collate "C" ~ '^ZG-[a-f0-9]{32}$'
      union
      select c.provider_payment_id from payments p join zooget_private.checkout_captures c using (reservation_id)
      where p_kind = 'provider_payment'
      union
      select r.provider_payment_id from zooget_private.pilot_razorpay_capture_receipts r where p_kind = 'provider_payment'
      and exists (select 1 from payments p where p.provider_order_id = r.provider_order_id or p.reservation_id = r.reservation_id)
      union
      select f.provider_payment_id from zooget_private.pilot_razorpay_capture_receipt_conflicts f where p_kind = 'provider_payment'
      and exists (select 1 from payments p where p.provider_order_id = f.provider_order_id)
    ), page as materialized (
      select r.ref from refs r order by r.ref offset p_offset limit 26
    )
    select jsonb_build_object('references', coalesce((
      select jsonb_agg(r.ref order by r.ref) from (select s.ref from page s order by s.ref limit 25) r
    ),'[]'::jsonb), 'has_more', (select count(*) = 26 from page))
  );
end;
$$;

revoke all on function zooget_private.guard_pilot_deletion_review_grant(),
  zooget_private.pilot_account_deletion_review_snapshot(uuid,timestamptz),
  zooget_private.pilot_deletion_review_grant_is_current(uuid,text,timestamptz),
  zooget_private.pilot_account_deletion_review_row(zooget_private.pilot_account_deletion_requests,timestamptz),
  public.hub_pilot_account_deletion_review_access_v1(text), public.hub_pilot_account_deletion_reviews_v1(text,timestamptz,uuid),
  public.review_pilot_account_deletion_v1(uuid,text,uuid,timestamptz,text,text,text,text,timestamptz,text),
  public.hub_pilot_account_deletion_review_detail_v1(text,uuid,text,integer)
from public, anon, authenticated, service_role;
grant execute on function public.hub_pilot_account_deletion_review_access_v1(text),
  public.hub_pilot_account_deletion_reviews_v1(text,timestamptz,uuid), public.review_pilot_account_deletion_v1(uuid,text,uuid,timestamptz,text,text,text,text,timestamptz,text),
  public.hub_pilot_account_deletion_review_detail_v1(text,uuid,text,integer)
to authenticated;
