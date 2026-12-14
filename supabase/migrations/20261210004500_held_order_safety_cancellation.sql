-- Staff safety authority is approved independently of the cancellation terms
-- attached to a customer's original quote. This migration approves nothing.
create table zooget_private.pilot_safety_cancellation_policies (
  revision uuid primary key default gen_random_uuid(),
  hub_slug text not null default 'ramanathapuram-city-center' references zooget_private.hubs (slug)
    check (hub_slug = 'ramanathapuram-city-center'),
  approval_reference text not null check (char_length(approval_reference) between 3 and 200
    and approval_reference = btrim(approval_reference) and approval_reference !~ '[[:cntrl:]]'),
  approved_by uuid not null,
  approved_at timestamptz not null check (isfinite(approved_at)),
  active boolean not null default false
);

create unique index pilot_safety_one_active_policy
  on zooget_private.pilot_safety_cancellation_policies (hub_slug) where active;

alter table zooget_private.pilot_safety_cancellation_policies enable row level security;
revoke all on zooget_private.pilot_safety_cancellation_policies from public, anon, authenticated, service_role;

create trigger guard_pilot_safety_cancellation_policy_terms
  before update of revision, hub_slug, approval_reference, approved_by, approved_at
  on zooget_private.pilot_safety_cancellation_policies
  for each row execute function zooget_private.reject_pilot_cancellation_revision_edit();

alter table zooget_private.pilot_order_cancellations
  alter column policy_revision drop not null,
  add column safety_policy_revision uuid references zooget_private.pilot_safety_cancellation_policies (revision),
  add column safety_request_id uuid,
  add column safety_incident_reference text,
  add column safety_previous_status text,
  add column safety_lot_evidence jsonb,
  add constraint pilot_cancellation_authority check (
    (policy_revision is not null and safety_policy_revision is null and safety_request_id is null
      and safety_incident_reference is null and safety_previous_status is null and safety_lot_evidence is null)
    or (policy_revision is null and safety_policy_revision is not null and safety_request_id is not null
      and (safety_incident_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is true
      and safety_incident_reference = btrim(safety_incident_reference)
      and (safety_previous_status in ('packed', 'out_for_delivery')) is true
      and (case when jsonb_typeof(safety_lot_evidence) = 'array'
        then jsonb_array_length(safety_lot_evidence) between 1 and 50 else false end))
  );

create trigger guard_pilot_order_cancellation_provenance
  before update of order_id, attempt_id, capture_case_id, policy_revision, safety_policy_revision, safety_request_id,
    safety_incident_reference, safety_previous_status, safety_lot_evidence, cancelled_at, cancelled_by,
    provider_payment_id, provider_order_id, amount_paise, currency
  on zooget_private.pilot_order_cancellations
  for each row execute function zooget_private.reject_pilot_cancellation_revision_edit();

alter table zooget_private.pilot_order_cancellation_stock
  drop constraint pilot_order_cancellation_stock_outcome_check,
  add constraint pilot_order_cancellation_stock_outcome_check check (
    outcome in ('restored', 'missing_lot', 'quantity_mismatch', 'lot_retired', 'lot_recalled',
      'catalog_disabled', 'capacity_conflict', 'lot_date_hold', 'safety_withheld'));

alter table zooget_private.pilot_order_refund_events
  add column event_kind text not null default 'refund_status'
    check (event_kind in ('refund_status', 'safety_authorized', 'safety_resume_authorized'));

create function zooget_private.require_pilot_safety_cancellation_staff(p_actor_id uuid)
returns void language plpgsql set search_path = '' as $$
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'cancellation_disabled'; end if;
  -- Only the service Edge endpoint can call the writer, after verifying its
  -- same-project AAL2 actor. Recheck the actor's current hub role in SQL.
  perform 1 from zooget_private.hub_staff_memberships m
  where m.hub_slug = 'ramanathapuram-city-center' and m.user_id = p_actor_id and m.role = 'admin' and m.active
  for share;
  if not found then raise insufficient_privilege using message = 'forbidden'; end if;
end;
$$;

create function zooget_private.require_pilot_safety_cancellation_reader(p_hub_slug text)
returns void language plpgsql stable set search_path = '' as $$
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'cancellation_disabled'; end if;
  if p_hub_slug is distinct from 'ramanathapuram-city-center' then raise insufficient_privilege using message = 'forbidden'; end if;
  perform zooget_private.require_pilot_staff_mfa();
  if public.admin_hub_access_v1(p_hub_slug) is not true then raise insufficient_privilege using message = 'forbidden'; end if;
end;
$$;

create function zooget_private.pilot_safety_capture_uncontested(b zooget_private.pilot_order_cancellation_basis)
returns boolean language sql stable set search_path = '' as $$
  select b.capture_uncontested is true
    and not exists (
      select 1 from zooget_private.pilot_item_refunds i
      where i.order_id = b.order_id or i.capture_case_id = b.capture_case_id or i.provider_payment_id = b.provider_payment_id
    ) and not exists (
      select 1 from zooget_private.pilot_capture_refunds f
      where f.capture_case_id = b.capture_case_id or f.provider_payment_id = b.provider_payment_id
    );
$$;

create function zooget_private.pilot_safety_capture_matches(
  a zooget_private.pilot_order_cancellations, b zooget_private.pilot_order_cancellation_basis
)
returns boolean language sql stable set search_path = '' as $$
  select a.safety_policy_revision is not null and b.status = 'cancelled'
    and (b.order_id, b.capture_case_id, b.provider_payment_id, b.provider_order_id, b.amount_paise, b.currency)
      = (a.order_id, a.capture_case_id, a.provider_payment_id, a.provider_order_id, a.amount_paise, a.currency)
    and exists (
      select 1 from zooget_private.pilot_safety_cancellation_policies p
      where p.revision = a.safety_policy_revision and p.approved_at <= a.cancelled_at
    );
$$;

create or replace function zooget_private.block_fulfillment_during_stock_review()
returns trigger language plpgsql set search_path = '' as $$
begin
  -- A same-transaction safety cancellation can retire the delivery without
  -- misrecording a physical shortage as resolved or deducting replacement stock.
  if new.status = 'cancelled' and exists (
    select 1 from zooget_private.pilot_order_cancellations a where a.order_id = old.id
      and a.safety_policy_revision is not null and a.safety_previous_status = old.status
      and a.cancelled_at = new.fulfillment_updated_at
  ) then return new; end if;
  if exists (select 1 from zooget_private.stock_discrepancies d where d.order_id = old.id and d.resolved_at is null) then
    raise exception 'stock_discrepancy_open';
  end if;
  return new;
end;
$$;

create function public.pilot_safety_order_cancellation_v1(
  p_actor_id uuid, p_order_id uuid, p_action text, p_request_id uuid default null, p_incident_reference text default null
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language plpgsql security definer set search_path = '' as $$
declare
  v_order zooget_private.checkout_orders;
  v_attempt zooget_private.pilot_order_cancellations;
  v_basis zooget_private.pilot_order_cancellation_basis;
  v_incident text := btrim(p_incident_reference);
  v_policy uuid;
  v_now timestamptz;
  v_lots jsonb;
begin
  if p_actor_id is null or p_order_id is null
    or (p_action in ('prepare', 'status', 'authorize', 'resume', 'authorize_resume')) is not true
    or (p_action in ('prepare', 'authorize') and (p_request_id is null
      or (v_incident collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true))
    or (p_action in ('status', 'resume', 'authorize_resume') and (p_request_id is not null or p_incident_reference is not null))
  then raise exception 'invalid_request'; end if;
  perform zooget_private.require_pilot_safety_cancellation_staff(p_actor_id);
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Paid safety cancellation requires READ COMMITTED isolation';
  end if;

  select o.* into v_order from zooget_private.checkout_orders o
  where o.id = p_order_id and o.hub_slug = 'ramanathapuram-city-center' for update;
  if not found then raise exception 'order_not_found'; end if;

  select a.* into v_attempt from zooget_private.pilot_order_cancellations a where a.order_id = p_order_id for update;
  if found then
    if v_attempt.safety_policy_revision is null then
      if p_action = 'prepare' then raise exception 'not_cancellable'; end if;
      raise exception 'not_cancelled';
    end if;
    if v_order.status <> 'cancelled' then raise exception 'refund_conflict'; end if;
    if p_action in ('prepare', 'authorize') and (v_attempt.safety_request_id, v_attempt.safety_incident_reference)
      is distinct from (p_request_id, v_incident) then raise exception 'request_conflict'; end if;
    if p_action = 'status' or v_attempt.refund_status <> 'pending' or v_attempt.provider_refund_id is not null then
      return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, false);
      return;
    end if;

    if p_action in ('authorize', 'authorize_resume') then
      perform 1 from zooget_private.pilot_razorpay_capture_receipts r
      where r.provider_payment_id = v_attempt.provider_payment_id for share;
    end if;
    select b.* into v_basis from zooget_private.pilot_order_cancellation_basis b where b.order_id = p_order_id;
    if not found or zooget_private.pilot_safety_capture_matches(v_attempt, v_basis) is not true
      or zooget_private.pilot_safety_capture_uncontested(v_basis) is not true then
      v_now := greatest(clock_timestamp(), v_attempt.updated_at);
      update zooget_private.pilot_order_cancellations a set refund_status = 'needs_review', updated_at = v_now
      where a.order_id = p_order_id returning * into v_attempt;
      insert into zooget_private.pilot_order_refund_events (attempt_id, actor_id, refund_status, recorded_at)
      values (v_attempt.attempt_id, p_actor_id, 'needs_review', v_now);
      return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, false);
      return;
    end if;
    if p_action in ('authorize', 'authorize_resume') then
      insert into zooget_private.pilot_order_refund_events (attempt_id, actor_id, refund_status, event_kind, recorded_at)
      values (v_attempt.attempt_id, p_actor_id, 'pending',
        case when p_action = 'authorize' then 'safety_authorized' else 'safety_resume_authorized' end,
        clock_timestamp());
    end if;
    return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, true);
    return;
  end if;

  if p_action <> 'prepare' then raise exception 'not_cancelled'; end if;
  if v_order.status not in ('packed','out_for_delivery') or
    not zooget_private.order_lot_date_held(p_order_id, v_order.hub_slug, clock_timestamp()) then
    raise exception 'not_cancellable';
  end if;

  select p.revision into v_policy from zooget_private.pilot_safety_cancellation_policies p
  where p.hub_slug = v_order.hub_slug and p.active and p.approved_at <= clock_timestamp() for share;
  if not found then raise exception 'cancellation_disabled'; end if;

  -- The capture receipt precedes catalog locks in the webhook path. Collect
  -- and lock it first, then refresh the evidence after the catalog locks.
  select b.* into v_basis from zooget_private.pilot_order_cancellation_basis b where b.order_id = p_order_id;
  if not found then raise exception 'refund_conflict'; end if;
  perform 1 from zooget_private.pilot_razorpay_capture_receipts r
  where r.provider_payment_id = v_basis.provider_payment_id for share;
  perform zooget_private.lock_traced_order_catalog(p_order_id, v_order.hub_slug);
  select b.* into v_basis from zooget_private.pilot_order_cancellation_basis b where b.order_id = p_order_id;
  if not found or zooget_private.pilot_safety_capture_uncontested(v_basis) is not true then
    raise exception 'refund_conflict';
  end if;

  v_now := clock_timestamp();
  select jsonb_agg(jsonb_build_object(
    'product_id', t.product_id, 'lot_id', l.lot_id, 'sell_through_on', l.sell_through_on,
    'date_quarantined_at', l.date_quarantined_at) order by t.product_id) into v_lots
  from zooget_private.order_inventory_lots t
  join zooget_private.inventory_lots l using (lot_id, product_id)
  where t.order_id = p_order_id and l.hub_slug = v_order.hub_slug and l.sell_through_on is not null
    and zooget_private.lot_date_saleable(l, v_now) is not true;
  if v_lots is null or exists (
    select 1 from zooget_private.order_inventory_lots t
    join zooget_private.product_recalls r using (lot_id) where t.order_id = p_order_id
  ) then raise exception 'not_cancellable'; end if;

  insert into zooget_private.pilot_order_cancellations (
    order_id, capture_case_id, safety_policy_revision, safety_request_id, safety_incident_reference,
    safety_previous_status, safety_lot_evidence, cancelled_at, cancelled_by,
    provider_payment_id, provider_order_id, amount_paise, currency, updated_at
  ) values (
    p_order_id, v_basis.capture_case_id, v_policy, p_request_id, v_incident, v_order.status, v_lots, v_now, p_actor_id,
    v_basis.provider_payment_id, v_basis.provider_order_id, v_basis.amount_paise, v_basis.currency, v_now
  ) returning * into v_attempt;

  -- Packed and dispatched units require physical disposition. Never return
  -- them automatically to the sellable counts, even for another order line.
  insert into zooget_private.pilot_order_cancellation_stock (order_id, product_id, quantity, original_lot_id, outcome)
  select p_order_id, i.product_id, i.quantity, t.lot_id, 'safety_withheld'
  from jsonb_to_recordset(v_order.items) i(product_id uuid, quantity integer)
  left join zooget_private.order_inventory_lots t on t.order_id = p_order_id and t.product_id = i.product_id;
  delete from zooget_private.order_delivery_challenges c where c.order_id = p_order_id;
  update zooget_private.checkout_orders o set status = 'cancelled', fulfillment_updated_at = v_now where o.id = p_order_id;
  insert into zooget_private.pilot_order_refund_events (attempt_id, actor_id, refund_status, recorded_at)
  values (v_attempt.attempt_id, p_actor_id, 'pending', v_now);
  return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, true);
end;
$$;

-- Keep owner-only commands fenced from the shared safety refund attempt.
create or replace function public.pilot_order_cancellation_v1(p_user_id uuid, p_order_id uuid, p_action text)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language plpgsql security definer set search_path = '' as $$
declare
  v_order zooget_private.checkout_orders;
  v_attempt zooget_private.pilot_order_cancellations;
  v_basis zooget_private.pilot_order_cancellation_basis;
  v_now timestamptz;
begin
  if p_user_id is null or p_order_id is null or (p_action in ('prepare', 'status', 'authorize')) is not true then
    raise exception 'invalid_request';
  end if;
  if not zooget_private.production_pilot_is_designated() then raise exception 'cancellation_disabled'; end if;

  -- The owner and fulfillment compete for the same lock before any side effect.
  select o.* into v_order
  from zooget_private.checkout_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  where o.id = p_order_id and r.user_id = p_user_id and o.hub_slug = 'ramanathapuram-city-center'
  for update of o;
  if not found then raise exception 'order_not_found'; end if;

  select a.* into v_attempt from zooget_private.pilot_order_cancellations a where a.order_id = p_order_id for update;
  if found then
    if v_attempt.safety_policy_revision is not null then raise exception 'safety_cancellation'; end if;
    if v_order.status <> 'cancelled' then raise exception 'refund_conflict'; end if;
    if p_action = 'status' or v_attempt.refund_status <> 'pending' or v_attempt.provider_refund_id is not null then
      return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, false);
      return;
    end if;

    -- Before the provider call, recheck current webhook evidence in a fresh transaction.
    -- The historical approval remains attached to the accepted quote.
    if p_action = 'authorize' then
      perform 1 from zooget_private.pilot_razorpay_capture_receipts r
      where r.provider_payment_id = v_attempt.provider_payment_id for share;
    end if;
    select b.* into v_basis from zooget_private.pilot_order_cancellation_basis b where b.order_id = p_order_id;
    if not found or (
      v_basis.capture_case_id, v_basis.cancellation_policy_revision, v_basis.provider_payment_id,
      v_basis.provider_order_id, v_basis.amount_paise, v_basis.currency
    ) is distinct from (
      v_attempt.capture_case_id, v_attempt.policy_revision, v_attempt.provider_payment_id,
      v_attempt.provider_order_id, v_attempt.amount_paise, v_attempt.currency
    ) then raise exception 'refund_conflict'; end if;
    if not v_basis.capture_uncontested then
      v_now := greatest(clock_timestamp(), v_attempt.updated_at);
      update zooget_private.pilot_order_cancellations a
      set refund_status = 'needs_review', updated_at = v_now
      where a.order_id = p_order_id returning * into v_attempt;
      insert into zooget_private.pilot_order_refund_events
        (attempt_id, actor_id, refund_status, recorded_at)
      values (v_attempt.attempt_id, p_user_id, 'needs_review', v_now);
      return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, false);
      return;
    end if;
    return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, true);
    return;
  end if;

  if p_action <> 'prepare' then raise exception 'not_cancelled'; end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Paid cancellation requires READ COMMITTED isolation';
  end if;
  if v_order.status <> 'confirmed' or exists (
    select 1 from zooget_private.order_inventory_lots t where t.order_id = p_order_id and t.picked_at is not null
  ) then raise exception 'not_cancellable'; end if;
  select b.* into v_basis from zooget_private.pilot_order_cancellation_basis b where b.order_id = p_order_id;
  if not found then raise exception 'not_cancellable'; end if;
  if v_basis.cancellation_policy_revision is null then raise exception 'cancellation_disabled'; end if;
  if not v_basis.capture_uncontested then raise exception 'refund_conflict'; end if;

  v_now := clock_timestamp();
  insert into zooget_private.pilot_order_cancellations
    (order_id, capture_case_id, policy_revision, cancelled_at, cancelled_by,
      provider_payment_id, provider_order_id, amount_paise, currency, updated_at)
  values (p_order_id, v_basis.capture_case_id, v_basis.cancellation_policy_revision, v_now, p_user_id,
    v_basis.provider_payment_id, v_basis.provider_order_id, v_basis.amount_paise, v_basis.currency, v_now)
  returning * into v_attempt;
  perform zooget_private.restore_pilot_cancelled_stock(v_order);
  update zooget_private.checkout_orders o set status = 'cancelled', fulfillment_updated_at = v_now where o.id = p_order_id;
  insert into zooget_private.pilot_order_refund_events (attempt_id, actor_id, refund_status, recorded_at)
  values (v_attempt.attempt_id, p_user_id, 'pending', v_now);
  return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, true);
end;
$$;

create function zooget_private.record_pilot_order_refund(
  p_actor_id uuid, p_order_id uuid, p_attempt_id uuid, p_provider_payment_id text, p_provider_order_id text,
  p_provider_refund_id text, p_refund_receipt text, p_amount_paise bigint, p_currency text, p_status text, p_safety boolean
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language plpgsql set search_path = '' as $$
declare
  v_attempt zooget_private.pilot_order_cancellations;
  v_refund_id text;
  v_now timestamptz;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'cancellation_disabled'; end if;
  if p_actor_id is null or p_order_id is null or p_attempt_id is null
    or (p_status in ('pending', 'processed', 'failed', 'needs_review')) is not true
    or (case when p_status = 'needs_review' then p_provider_refund_id is null
      else p_provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$' end) is not true
  then raise exception 'invalid_request'; end if;
  if p_safety then perform zooget_private.require_pilot_safety_cancellation_staff(p_actor_id); end if;
  perform 1 from zooget_private.checkout_orders o
    join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
    where o.id = p_order_id and (p_safety or r.user_id = p_actor_id) and o.hub_slug = 'ramanathapuram-city-center'
      and o.status = 'cancelled' for update of o;
  if not found then raise exception 'order_not_found'; end if;

  select a.* into v_attempt from zooget_private.pilot_order_cancellations a where a.order_id = p_order_id for update;
  if found and not p_safety and v_attempt.safety_policy_revision is not null then
    raise exception 'safety_cancellation';
  end if;
  if not found or p_safety is distinct from (v_attempt.safety_policy_revision is not null) or (
    v_attempt.attempt_id, v_attempt.provider_payment_id, v_attempt.provider_order_id,
    v_attempt.refund_receipt, v_attempt.amount_paise, v_attempt.currency
  ) is distinct from (
    p_attempt_id, p_provider_payment_id, p_provider_order_id, p_refund_receipt, p_amount_paise, p_currency
  ) or (v_attempt.provider_refund_id is not null and p_provider_refund_id is not null
    and v_attempt.provider_refund_id <> p_provider_refund_id)
  then raise exception 'refund_conflict'; end if;

  v_refund_id := coalesce(v_attempt.provider_refund_id, p_provider_refund_id);
  if v_attempt.refund_status in ('processed', 'failed') then
    if p_status in ('processed', 'failed') and p_status <> v_attempt.refund_status then
      raise exception 'refund_conflict';
    end if;
  elsif (v_attempt.refund_status, v_attempt.provider_refund_id) is distinct from (p_status, v_refund_id) then
    v_now := greatest(clock_timestamp(), v_attempt.updated_at);
    update zooget_private.pilot_order_cancellations a
    set refund_status = p_status, provider_refund_id = v_refund_id, updated_at = v_now
    where a.order_id = p_order_id returning * into v_attempt;
    insert into zooget_private.pilot_order_refund_events
      (attempt_id, actor_id, refund_status, provider_refund_id, recorded_at)
    values (v_attempt.attempt_id, p_actor_id, p_status, v_refund_id, v_now);
  end if;

  return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, false);
end;
$$;

create or replace function public.record_pilot_order_refund_v1(
  p_user_id uuid, p_order_id uuid, p_attempt_id uuid, p_provider_payment_id text, p_provider_order_id text,
  p_provider_refund_id text, p_refund_receipt text, p_amount_paise bigint, p_currency text, p_status text
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql security definer set search_path = '' as $$
  select * from zooget_private.record_pilot_order_refund(
    p_user_id, p_order_id, p_attempt_id, p_provider_payment_id, p_provider_order_id,
    p_provider_refund_id, p_refund_receipt, p_amount_paise, p_currency, p_status, false
  );
$$;

create function public.record_pilot_safety_order_refund_v1(
  p_actor_id uuid, p_order_id uuid, p_attempt_id uuid, p_provider_payment_id text, p_provider_order_id text,
  p_provider_refund_id text, p_refund_receipt text, p_amount_paise bigint, p_currency text, p_status text
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql security definer set search_path = '' as $$
  select * from zooget_private.record_pilot_order_refund(
    p_actor_id, p_order_id, p_attempt_id, p_provider_payment_id, p_provider_order_id,
    p_provider_refund_id, p_refund_receipt, p_amount_paise, p_currency, p_status, true
  );
$$;

-- The original customer may reconcile the existing refund without receiving
-- provider identifiers, a refund receipt, or permission to submit a refund.
create function public.pilot_safety_order_cancellation_owner_status_v1(p_user_id uuid, p_order_id uuid)
returns table (order_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint)
language sql stable security definer set search_path = '' as $$
  select a.order_id, a.cancelled_at, a.refund_status, a.amount_paise
  from zooget_private.pilot_order_cancellations a
  join zooget_private.checkout_orders o on o.id = a.order_id and o.hub_slug = 'ramanathapuram-city-center'
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  where a.order_id = p_order_id and r.user_id = p_user_id and o.status = 'cancelled'
    and a.safety_policy_revision is not null and zooget_private.production_pilot_is_designated();
$$;

create function public.hub_pilot_safety_held_orders_v1(p_hub_slug text)
returns table (order_id uuid, status text, updated_at timestamptz, amount_paise bigint, currency text, policy_eligible boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform zooget_private.require_pilot_safety_cancellation_reader(p_hub_slug);
  return query
    select o.id, o.status, coalesce(o.fulfillment_updated_at, o.created_at),
      case when evidence.uncontested then b.amount_paise end,
      case when evidence.uncontested then b.currency end,
      evidence.uncontested and exists (
        select 1 from zooget_private.pilot_safety_cancellation_policies p
        where p.hub_slug = p_hub_slug and p.active and p.approved_at <= statement_timestamp()
      ) and not exists (
        select 1 from zooget_private.order_inventory_lots t join zooget_private.product_recalls r using (lot_id)
        where t.order_id = o.id
      )
    from zooget_private.checkout_orders o
    left join zooget_private.pilot_order_cancellation_basis b on b.order_id = o.id
    cross join lateral (select zooget_private.pilot_safety_capture_uncontested(b) as uncontested) evidence
    where o.hub_slug = p_hub_slug and o.status in ('packed', 'out_for_delivery')
      and zooget_private.order_lot_date_held(o.id, p_hub_slug, statement_timestamp())
    order by coalesce(o.fulfillment_updated_at, o.created_at), o.id limit 50;
end;
$$;

create function public.hub_pilot_safety_refund_recovery_v1(p_hub_slug text)
returns table (order_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  safety_cancellation boolean, retryable boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform zooget_private.require_pilot_safety_cancellation_reader(p_hub_slug);
  return query
    select a.order_id, a.cancelled_at, a.refund_status, a.amount_paise, true,
      a.refund_status = 'pending' and a.provider_refund_id is null
        and zooget_private.pilot_safety_capture_matches(a, b) is true
        and zooget_private.pilot_safety_capture_uncontested(b)
    from zooget_private.pilot_order_cancellations a
    join zooget_private.checkout_orders o on o.id = a.order_id and o.hub_slug = p_hub_slug and o.status = 'cancelled'
    left join zooget_private.pilot_order_cancellation_basis b on b.order_id = a.order_id
    where a.safety_policy_revision is not null
    order by 6 desc, a.cancelled_at desc, a.order_id desc limit 25;
end;
$$;

create or replace function public.pilot_settlement_evidence_v1(p_user_id uuid, p_payment_ids text[], p_refund_ids text[])
returns table (
  kind text, provider_id text, provider_payment_id text, provider_order_id text, case_id uuid,
  amount_paise bigint, currency text, verified boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.pilot_settlement_access_v1(p_user_id) then
    raise insufficient_privilege using message = 'forbidden';
  end if;
  if p_payment_ids is null or p_refund_ids is null or
    cardinality(p_payment_ids) > 100 or cardinality(p_refund_ids) > 100 or
    array_ndims(p_payment_ids) > 1 or array_ndims(p_refund_ids) > 1 then
    raise exception 'invalid_request';
  end if;
  if exists (select 1 from unnest(p_payment_ids) as p(id) where (p.id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$') is not true) or
    exists (select 1 from unnest(p_refund_ids) as r(id) where (r.id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$') is not true) or
    cardinality(p_payment_ids) <> (select count(distinct p.id) from unnest(p_payment_ids) as p(id)) or
    cardinality(p_refund_ids) <> (select count(distinct r.id) from unnest(p_refund_ids) as r(id)) then
    raise exception 'invalid_request';
  end if;

  return query
    with refunds as materialized (
      select a.case_id, a.capture_case_id, a.provider_refund_id, a.provider_payment_id,
        a.provider_order_id, a.amount_paise, a.currency, a.status, 'late_capture'::text as ledger, true as in_scope
      from zooget_private.pilot_capture_refunds a
      where a.provider_refund_id = any(p_refund_ids)
      union all
      select k.case_id, a.capture_case_id, a.provider_refund_id, a.provider_payment_id,
        a.provider_order_id, a.amount_paise, a.currency, a.refund_status, 'cancelled_order',
        exists (
          select 1 from zooget_private.pilot_order_cancellation_basis b
          where b.order_id = a.order_id and b.status = 'cancelled' and (
            (
              a.safety_policy_revision is null and (
                b.capture_case_id, b.cancellation_policy_revision, b.provider_payment_id, b.provider_order_id, b.amount_paise, b.currency
              ) = (a.capture_case_id, a.policy_revision, a.provider_payment_id, a.provider_order_id, a.amount_paise, a.currency)
            ) or (
              a.safety_policy_revision is not null and zooget_private.pilot_safety_capture_matches(a, b)
                and zooget_private.pilot_safety_capture_uncontested(b)
            )
          )
        )
      from zooget_private.pilot_order_cancellations a
      join zooget_private.pilot_payment_review_cases k using (provider_payment_id)
      where a.provider_refund_id = any(p_refund_ids)
      union all
      select k.case_id, a.capture_case_id, a.provider_refund_id, a.provider_payment_id,
        a.provider_order_id, a.amount_paise, a.currency, a.refund_status, 'order_item',
        exists (
          select 1 from zooget_private.pilot_item_refund_basis b
          cross join lateral zooget_private.pilot_item_refund_prices(b.order_id) i
          where b.order_id = a.order_id and b.capture_uncontested
            and (b.capture_case_id, b.policy_revision, b.provider_payment_id, b.provider_order_id, b.captured_paise, b.currency)
              = (a.capture_case_id, a.policy_revision, a.provider_payment_id, a.provider_order_id, a.captured_amount_paise, a.currency)
            and i.product_id = a.product_id and a.quantity <= i.quantity and a.reason = any(i.refund_reasons)
            and a.amount_paise = a.quantity * i.refund_unit_price_paise
        )
      from zooget_private.pilot_item_refunds a
      join zooget_private.pilot_payment_review_cases k using (provider_payment_id)
      where a.provider_refund_id = any(p_refund_ids)
    ), requested_payments as (
      select unnest(p_payment_ids) as payment_id
      union
      select a.provider_payment_id from refunds a
    ), payments as materialized (
      select k.case_id, k.refund_resolved_at, k.provider_payment_id, c.capture_case_id, c.disposition,
        coalesce(c.provider_order_id, r.provider_order_id) as provider_order_id,
        coalesce(c.amount_paise, r.amount_paise) as amount_paise,
        coalesce(c.currency, r.currency) as currency,
        c.capture_case_id is not null
          and not exists (
            select 1 from zooget_private.pilot_razorpay_capture_receipt_conflicts f
            where f.provider_payment_id = k.provider_payment_id
          )
          and (r.provider_payment_id is null or (
            r.state <> 'needs_review'
            and (r.provider_order_id, r.amount_paise, r.currency) = (c.provider_order_id, c.amount_paise, c.currency)
            and (r.reservation_id is null or r.reservation_id = c.reservation_id)
            and (r.state = 'unmatched' or (r.state = 'acknowledged') = (c.disposition = 'confirmed'))
          )) as verified
      from requested_payments i
      join zooget_private.pilot_payment_review_cases k on k.provider_payment_id = i.payment_id
      left join zooget_private.pilot_payment_capture_evidence c using (provider_payment_id)
      left join zooget_private.pilot_razorpay_capture_receipts r using (provider_payment_id)
      where c.provider_payment_id is not null or r.provider_payment_id is not null
    )
    select 'payment'::text, p.provider_payment_id, p.provider_payment_id, p.provider_order_id,
      p.case_id, p.amount_paise, p.currency, p.verified
    from payments p
    where p.provider_payment_id = any(p_payment_ids)
    union all
    select 'refund'::text, a.provider_refund_id, a.provider_payment_id, a.provider_order_id,
      a.case_id, a.amount_paise, a.currency,
      coalesce(a.status = 'processed' and a.in_scope and p.verified
        and case a.ledger when 'late_capture' then p.refund_resolved_at is not null and p.disposition = 'refund_required'
          else p.disposition = 'confirmed' end
        and (a.capture_case_id, a.provider_order_id, a.currency) =
          (p.capture_case_id, p.provider_order_id, p.currency)
        and case when a.ledger = 'order_item' then a.amount_paise <= p.amount_paise
          else a.amount_paise = p.amount_paise end, false)
    from refunds a
    left join payments p on p.case_id = a.case_id and p.provider_payment_id = a.provider_payment_id;
end;
$$;

revoke all on function zooget_private.require_pilot_safety_cancellation_staff(uuid),
  zooget_private.require_pilot_safety_cancellation_reader(text),
  zooget_private.pilot_safety_capture_uncontested(zooget_private.pilot_order_cancellation_basis),
  zooget_private.pilot_safety_capture_matches(zooget_private.pilot_order_cancellations, zooget_private.pilot_order_cancellation_basis),
  zooget_private.record_pilot_order_refund(uuid,uuid,uuid,text,text,text,text,bigint,text,text,boolean),
  public.pilot_safety_order_cancellation_v1(uuid,uuid,text,uuid,text),
  public.record_pilot_safety_order_refund_v1(uuid,uuid,uuid,text,text,text,text,bigint,text,text),
  public.pilot_safety_order_cancellation_owner_status_v1(uuid,uuid),
  public.hub_pilot_safety_held_orders_v1(text), public.hub_pilot_safety_refund_recovery_v1(text)
  from public, anon, authenticated, service_role;

grant execute on function public.pilot_safety_order_cancellation_v1(uuid,uuid,text,uuid,text),
  public.record_pilot_safety_order_refund_v1(uuid,uuid,uuid,text,text,text,text,bigint,text,text),
  public.pilot_safety_order_cancellation_owner_status_v1(uuid,uuid) to service_role;
grant execute on function public.hub_pilot_safety_held_orders_v1(text),
  public.hub_pilot_safety_refund_recovery_v1(text) to authenticated;
