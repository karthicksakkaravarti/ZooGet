-- Each approval governs its own physical disposition. Existing date
-- approvals keep their original post-packing scope.
alter table zooget_private.pilot_safety_cancellation_policies
  add column authority_scope text not null default 'lot_date'
    check (authority_scope in ('lot_date', 'lot_date_before_pack', 'lot_recall')),
  add constraint pilot_safety_policy_revision_scope unique (revision, authority_scope);

create unique index pilot_safety_one_active_policy_per_scope
  on zooget_private.pilot_safety_cancellation_policies (hub_slug, authority_scope) where active;
drop index zooget_private.pilot_safety_one_active_policy;

drop trigger guard_pilot_safety_cancellation_policy_terms on zooget_private.pilot_safety_cancellation_policies;
create trigger guard_pilot_safety_cancellation_policy_terms
  before update of revision, hub_slug, approval_reference, approved_by, approved_at, authority_scope
  on zooget_private.pilot_safety_cancellation_policies
  for each row execute function zooget_private.reject_pilot_cancellation_revision_edit();

create function zooget_private.pilot_safety_authority_scope(p_hold_kind text, p_order_status text)
returns text language sql immutable strict set search_path = '' as $$
  select case
    when p_order_status in ('confirmed', 'picking', 'packed', 'out_for_delivery') and p_hold_kind = 'lot_recall'
      then 'lot_recall'
    when p_order_status in ('confirmed', 'picking') and p_hold_kind = 'lot_date'
      then 'lot_date_before_pack'
    when p_order_status in ('packed', 'out_for_delivery') and p_hold_kind = 'lot_date'
      then 'lot_date'
  end;
$$;

alter table zooget_private.pilot_order_cancellations add column safety_hold_kind text;
update zooget_private.pilot_order_cancellations set safety_hold_kind = 'lot_date'
where safety_policy_revision is not null;

alter table zooget_private.pilot_order_cancellations
  add column safety_authority_scope text generated always as
    (zooget_private.pilot_safety_authority_scope(safety_hold_kind, safety_previous_status)) stored,
  add constraint pilot_safety_cancellation_approved_scope
    foreign key (safety_policy_revision, safety_authority_scope)
    references zooget_private.pilot_safety_cancellation_policies (revision, authority_scope),
  drop constraint pilot_cancellation_authority,
  add constraint pilot_cancellation_authority check (
    (policy_revision is not null and safety_policy_revision is null and safety_request_id is null
      and safety_incident_reference is null and safety_previous_status is null and safety_lot_evidence is null
      and safety_hold_kind is null)
    or (policy_revision is null and safety_policy_revision is not null and safety_request_id is not null
      and safety_authority_scope is not null
      and (safety_incident_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is true
      and safety_incident_reference = btrim(safety_incident_reference)
      and (case when jsonb_typeof(safety_lot_evidence) = 'array'
        then jsonb_array_length(safety_lot_evidence) between 1 and 50 else false end)
      and (safety_hold_kind <> 'lot_recall'
        or safety_lot_evidence @? '$[*] ? (@.recall_id.type() == "string")'))
  );

create trigger guard_pilot_safety_cancellation_hold_kind
  before update of safety_hold_kind on zooget_private.pilot_order_cancellations
  for each row execute function zooget_private.reject_pilot_cancellation_revision_edit();

-- The held lot is the immutable trace on the order. In a mixed incident, the
-- verified recall is the primary authority and both reasons remain evidence.
create function zooget_private.pilot_held_order_safety_snapshot(p_order_id uuid, p_hub_slug text, p_at timestamptz)
returns table (hold_kind text, lot_evidence jsonb)
language sql stable set search_path = '' as $$
  with held as (
    select t.product_id, l.lot_id, l.sell_through_on, l.date_quarantined_at, r.recall_id
    from zooget_private.order_inventory_lots t
    join zooget_private.inventory_lots l using (lot_id, product_id)
    left join zooget_private.product_recalls r using (lot_id)
    where t.order_id = p_order_id and l.hub_slug = p_hub_slug
      and (r.recall_id is not null or (
        l.sell_through_on is not null and zooget_private.lot_date_saleable(l, p_at) is not true))
  )
  select case when bool_or(h.recall_id is not null) then 'lot_recall' else 'lot_date' end,
    jsonb_agg(jsonb_build_object('product_id', h.product_id, 'lot_id', h.lot_id,
      'sell_through_on', h.sell_through_on, 'date_quarantined_at', h.date_quarantined_at)
      || case when h.recall_id is null then '{}'::jsonb else jsonb_build_object('recall_id', h.recall_id) end
      order by h.product_id, h.lot_id)
  from held h
  having count(*) > 0;
$$;

create function zooget_private.pilot_safety_order_cancellation(
  p_actor_id uuid, p_order_id uuid, p_action text, p_request_id uuid, p_incident_reference text,
  p_hold_kind text, p_post_pack_date_only boolean
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language plpgsql set search_path = '' as $$
declare
  v_order zooget_private.checkout_orders;
  v_attempt zooget_private.pilot_order_cancellations;
  v_basis zooget_private.pilot_order_cancellation_basis;
  v_incident text := btrim(p_incident_reference);
  v_policy uuid;
  v_now timestamptz;
  v_hold record;
  v_scope text;
begin
  if p_actor_id is null or p_order_id is null
    or (p_action in ('prepare', 'status', 'authorize', 'resume', 'authorize_resume')) is not true
    or (p_action in ('prepare', 'authorize') and (p_request_id is null
      or (p_hold_kind in ('lot_date', 'lot_recall')) is not true
      or (v_incident collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true))
    or (p_action in ('status', 'resume', 'authorize_resume') and (p_request_id is not null or p_incident_reference is not null or p_hold_kind is not null))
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
    if p_action in ('prepare', 'authorize') and (v_attempt.safety_request_id, v_attempt.safety_incident_reference, v_attempt.safety_hold_kind)
      is distinct from (p_request_id, v_incident, p_hold_kind) then raise exception 'request_conflict'; end if;
    if p_post_pack_date_only and p_action in ('prepare', 'authorize')
      and v_attempt.safety_authority_scope is distinct from 'lot_date' then
      raise exception 'not_cancellable';
    end if;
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
  v_scope := zooget_private.pilot_safety_authority_scope(p_hold_kind, v_order.status);
  if v_scope is null or (p_post_pack_date_only and v_scope <> 'lot_date') then raise exception 'not_cancellable'; end if;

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
  select snapshot.* into v_hold
  from zooget_private.pilot_held_order_safety_snapshot(p_order_id, v_order.hub_slug, v_now) snapshot;
  if not found or v_hold.hold_kind is distinct from p_hold_kind then raise exception 'not_cancellable'; end if;

  select p.revision into v_policy from zooget_private.pilot_safety_cancellation_policies p
  where p.hub_slug = v_order.hub_slug and p.authority_scope = v_scope
    and p.active and p.approved_at <= v_now for share;
  if not found then raise exception 'cancellation_disabled'; end if;

  insert into zooget_private.pilot_order_cancellations (
    order_id, capture_case_id, safety_policy_revision, safety_request_id, safety_incident_reference,
    safety_previous_status, safety_hold_kind, safety_lot_evidence, cancelled_at, cancelled_by,
    provider_payment_id, provider_order_id, amount_paise, currency, updated_at
  ) values (
    p_order_id, v_basis.capture_case_id, v_policy, p_request_id, v_incident, v_order.status, v_hold.hold_kind, v_hold.lot_evidence, v_now, p_actor_id,
    v_basis.provider_payment_id, v_basis.provider_order_id, v_basis.amount_paise, v_basis.currency, v_now
  ) returning * into v_attempt;

  -- Keep the original order inventory uncredited until staff have reconciled
  -- its physical disposition. A healthy companion SKU is still on this order.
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

-- Legacy clients keep the original new-cancellation scope. Existing safety
-- attempts retain the same order-scoped, provider-idempotent recovery path.
create or replace function public.pilot_safety_order_cancellation_v1(
  p_actor_id uuid, p_order_id uuid, p_action text, p_request_id uuid default null, p_incident_reference text default null
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql security definer set search_path = '' as $$
  select * from zooget_private.pilot_safety_order_cancellation(p_actor_id, p_order_id, p_action,
    p_request_id, p_incident_reference,
    case when p_action in ('prepare', 'authorize') then 'lot_date' end, true);
$$;

create function public.pilot_safety_order_cancellation_v2(
  p_actor_id uuid, p_order_id uuid, p_action text, p_request_id uuid default null,
  p_incident_reference text default null, p_hold_kind text default null
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql security definer set search_path = '' as $$
  select * from zooget_private.pilot_safety_order_cancellation(p_actor_id, p_order_id, p_action,
    p_request_id, p_incident_reference, p_hold_kind, false);
$$;

create function public.hub_pilot_safety_held_orders_v2(p_hub_slug text)
returns table (order_id uuid, status text, updated_at timestamptz, amount_paise bigint, currency text,
  policy_eligible boolean, hold_kind text)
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
          and p.authority_scope = zooget_private.pilot_safety_authority_scope(held.hold_kind, o.status)
      ), held.hold_kind
    from zooget_private.checkout_orders o
    cross join lateral zooget_private.pilot_held_order_safety_snapshot(o.id, p_hub_slug, statement_timestamp()) held
    left join zooget_private.pilot_order_cancellation_basis b on b.order_id = o.id
    cross join lateral (select zooget_private.pilot_safety_capture_uncontested(b) as uncontested) evidence
    where o.hub_slug = p_hub_slug and o.status in ('confirmed', 'picking', 'packed', 'out_for_delivery')
      and zooget_private.pilot_fulfillment_order_is_eligible(o.id)
    order by coalesce(o.fulfillment_updated_at, o.created_at), o.id limit 50;
end;
$$;

-- Keep the old result and the old authority check. Mixed lots remain visible
-- as in v1 but require a deliberate recall review in the newer workflow.
create or replace function public.hub_pilot_safety_held_orders_v1(p_hub_slug text)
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
          and p.authority_scope = 'lot_date'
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

revoke all on function zooget_private.pilot_safety_authority_scope(text,text),
  zooget_private.pilot_held_order_safety_snapshot(uuid,text,timestamptz),
  zooget_private.pilot_safety_order_cancellation(uuid,uuid,text,uuid,text,text,boolean),
  public.pilot_safety_order_cancellation_v2(uuid,uuid,text,uuid,text,text),
  public.hub_pilot_safety_held_orders_v2(text)
from public, anon, authenticated, service_role;
grant execute on function public.pilot_safety_order_cancellation_v2(uuid,uuid,text,uuid,text,text) to service_role;
grant execute on function public.hub_pilot_safety_held_orders_v2(text) to authenticated;
