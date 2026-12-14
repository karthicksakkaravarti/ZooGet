-- A paid picking shortage requires its own approved disposition policy.
-- Existing policies retain exactly their prior scope. This migration approves nothing.
alter table zooget_private.pilot_safety_cancellation_policies
  drop constraint pilot_safety_cancellation_policies_authority_scope_check,
  add constraint pilot_safety_cancellation_policies_authority_scope_check
    check (authority_scope in ('lot_date', 'lot_date_before_pack', 'lot_recall', 'stock_shortage'));

create or replace function zooget_private.pilot_safety_authority_scope(p_hold_kind text, p_order_status text)
returns text language sql immutable strict set search_path = '' as $$
  select case
    when p_order_status in ('confirmed', 'picking', 'packed', 'out_for_delivery') and p_hold_kind = 'lot_recall'
      then 'lot_recall'
    when p_order_status in ('confirmed', 'picking') and p_hold_kind = 'lot_date'
      then 'lot_date_before_pack'
    when p_order_status in ('packed', 'out_for_delivery') and p_hold_kind = 'lot_date'
      then 'lot_date'
    when p_order_status = 'picking' and p_hold_kind = 'stock_shortage'
      then 'stock_shortage'
  end;
$$;

alter table zooget_private.stock_discrepancies
  add constraint stock_discrepancy_case_order unique (case_id, order_id);

alter table zooget_private.pilot_order_cancellations
  add column safety_shortage_case_id uuid,
  add column safety_shortage_reviewed_at timestamptz,
  add column safety_shortage_evidence jsonb,
  add constraint pilot_safety_shortage_case foreign key (safety_shortage_case_id, order_id)
    references zooget_private.stock_discrepancies (case_id, order_id),
  drop constraint pilot_cancellation_authority,
  add constraint pilot_cancellation_authority check (
    (
      policy_revision is not null and safety_policy_revision is null and safety_request_id is null
      and safety_incident_reference is null and safety_previous_status is null and safety_lot_evidence is null
      and safety_hold_kind is null and safety_shortage_case_id is null and safety_shortage_reviewed_at is null
      and safety_shortage_evidence is null
    ) or (
      policy_revision is null and safety_policy_revision is not null and safety_request_id is not null
      and safety_authority_scope is not null
      and (safety_incident_reference collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is true
      and safety_incident_reference = btrim(safety_incident_reference)
      and (
        (
          safety_hold_kind in ('lot_date', 'lot_recall') and safety_shortage_case_id is null
          and safety_shortage_reviewed_at is null and safety_shortage_evidence is null
          and (case when jsonb_typeof(safety_lot_evidence) = 'array'
            then jsonb_array_length(safety_lot_evidence) between 1 and 50 else false end)
          and (safety_hold_kind <> 'lot_recall'
            or safety_lot_evidence @? '$[*] ? (@.recall_id.type() == "string")')
        ) or (
          safety_hold_kind = 'stock_shortage' and safety_lot_evidence is null
          and safety_shortage_case_id is not null and isfinite(safety_shortage_reviewed_at) is true
          and (case when jsonb_typeof(safety_shortage_evidence) = 'array'
            then jsonb_array_length(safety_shortage_evidence) between 1 and 50 else false end)
          and safety_shortage_evidence @> jsonb_build_array(
            jsonb_build_object('case_id', safety_shortage_case_id, 'replacement_available', false))
        )
      )
    )
  );

create trigger guard_pilot_safety_cancellation_shortage_evidence
  before update of safety_shortage_case_id, safety_shortage_reviewed_at, safety_shortage_evidence
  on zooget_private.pilot_order_cancellations
  for each row execute function zooget_private.reject_pilot_cancellation_revision_edit();

-- Both the replacement writer and the shortage workflow use the same paid
-- eligibility rules. Their callers hold the complete basket's catalog locks.
create function zooget_private.pilot_stock_replacement_failure(
  o zooget_private.checkout_orders, d zooget_private.stock_discrepancies, p_at timestamptz
)
returns text language sql stable set search_path = '' as $$
  select case
    when not exists (
      select 1 from zooget_private.hub_catalog c
      join zooget_private.products p on p.id = c.product_id and p.enabled
      where c.hub_slug = o.hub_slug and c.product_id = d.product_id and c.enabled
        and c.available_units - zooget_private.reserved_units(o.hub_slug, d.product_id, p_at) >= d.missing_units
    ) or exists (
      select 1 from zooget_private.order_inventory_lots t
      join zooget_private.product_recalls r using (lot_id) where t.order_id = o.id
    ) or exists (
      select 1 from zooget_private.inventory_lots l
      join zooget_private.product_recalls r using (lot_id)
      where l.hub_slug = o.hub_slug and l.product_id = d.product_id
    ) or (
      exists (select 1 from zooget_private.inventory_lots l
        where l.hub_slug = o.hub_slug and l.product_id = d.product_id)
      and not exists (
        select 1 from zooget_private.order_inventory_lots t
        join zooget_private.inventory_lots l using (lot_id, product_id)
        join jsonb_to_recordset(o.items) i(product_id uuid, quantity integer)
          on i.product_id = t.product_id and i.quantity = t.quantity
        where t.order_id = o.id and t.product_id = d.product_id
          and l.hub_slug = o.hub_slug and l.retired_at is null
      )
    ) then 'insufficient_stock'
    when zooget_private.order_lot_date_held(o.id, o.hub_slug, p_at)
      or zooget_private.catalog_lot_date_available(o.hub_slug, d.product_id, p_at) is not true
    then 'lot_date_hold'
  end;
$$;

create function zooget_private.pilot_stock_shortage_snapshot(o zooget_private.checkout_orders, p_at timestamptz)
returns table (case_id uuid, case_count integer, shortage_evidence jsonb)
language sql stable set search_path = '' as $$
  with cases as materialized (
    select d.case_id, d.product_id, d.missing_units, d.reported_at,
      zooget_private.pilot_stock_replacement_failure(o, d, p_at) is null as replacement_available
    from zooget_private.stock_discrepancies d
    where o.status = 'picking' and d.order_id = o.id and d.resolved_at is null
  )
  select (array_agg(c.case_id order by c.reported_at, c.case_id) filter (where not c.replacement_available))[1],
    count(*)::integer,
    jsonb_agg(to_jsonb(c) order by c.reported_at, c.case_id)
  from cases c
  having bool_or(not c.replacement_available);
$$;

create function zooget_private.lock_pilot_shortage_reservations(p_order_id uuid, p_hub_slug text)
returns void language plpgsql set search_path = '' as $$
begin
  -- A reservation release can free stock without taking a catalog lock. Pin
  -- existing holds that support the decision after blocking new basket holds.
  -- A capture taking reservation then catalog locks may already hold one of
  -- these rows. Fail this review immediately instead of reversing lock order.
  perform 1 from zooget_private.checkout_reservations r
  where r.hub_slug = p_hub_slug and r.released_at is null and r.expires_at > clock_timestamp()
    and exists (
      select 1 from zooget_private.checkout_reservation_items i
      join zooget_private.stock_discrepancies d on d.product_id = i.product_id
      where i.reservation_id = r.id and d.order_id = p_order_id and d.resolved_at is null
    )
  order by r.id for share of r nowait;
exception when lock_not_available then
  raise exception 'not_cancellable';
end;
$$;

create function zooget_private.pilot_safety_order_cancellation(
  p_actor_id uuid, p_order_id uuid, p_action text, p_request_id uuid, p_incident_reference text,
  p_hold_kind text, p_post_pack_date_only boolean, p_stock_case_id uuid, p_expected_updated_at timestamptz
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
  v_shortage record;
  v_shortage_evidence jsonb;
  v_scope text;
begin
  if p_actor_id is null or p_order_id is null
    or (p_action in ('prepare', 'status', 'authorize', 'resume', 'authorize_resume')) is not true
    or (p_action in ('prepare', 'authorize') and (p_request_id is null
      or (p_hold_kind in ('lot_date', 'lot_recall', 'stock_shortage')) is not true
      or (v_incident collate "C" ~ '^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$') is not true))
    or (p_action in ('status', 'resume', 'authorize_resume') and (p_request_id is not null or p_incident_reference is not null or p_hold_kind is not null))
    or (case when p_hold_kind = 'stock_shortage' and p_action in ('prepare', 'authorize')
         then p_stock_case_id is null or isfinite(p_expected_updated_at) is not true
         else p_stock_case_id is not null or p_expected_updated_at is not null end)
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
    if p_action in ('prepare', 'authorize') and (
      v_attempt.safety_request_id, v_attempt.safety_incident_reference, v_attempt.safety_hold_kind,
      v_attempt.safety_shortage_case_id, v_attempt.safety_shortage_reviewed_at
    ) is distinct from (p_request_id, v_incident, p_hold_kind, p_stock_case_id, p_expected_updated_at) then raise exception 'request_conflict'; end if;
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
  if p_hold_kind = 'stock_shortage' then
    -- Untraced lines can also be missing, so lock every SKU on this basket.
    perform 1 from jsonb_to_recordset(v_order.items) i(product_id uuid)
    join zooget_private.hub_catalog c on c.product_id = i.product_id and c.hub_slug = v_order.hub_slug
    join zooget_private.products p on p.id = c.product_id
    order by c.product_id for share of c, p;
    perform zooget_private.lock_pilot_shortage_reservations(p_order_id, v_order.hub_slug);
  else
    perform zooget_private.lock_traced_order_catalog(p_order_id, v_order.hub_slug);
  end if;
  select b.* into v_basis from zooget_private.pilot_order_cancellation_basis b where b.order_id = p_order_id;
  if not found or zooget_private.pilot_safety_capture_uncontested(v_basis) is not true then
    raise exception 'refund_conflict';
  end if;

  v_now := clock_timestamp();
  select snapshot.* into v_hold
  from zooget_private.pilot_held_order_safety_snapshot(p_order_id, v_order.hub_slug, v_now) snapshot;
  if p_hold_kind = 'stock_shortage' then
    if found or coalesce(v_order.fulfillment_updated_at, v_order.created_at) is distinct from p_expected_updated_at then
      raise exception 'not_cancellable';
    end if;
    select s.* into v_shortage from zooget_private.pilot_stock_shortage_snapshot(v_order, v_now) s;
    if not found or v_shortage.case_id is distinct from p_stock_case_id then raise exception 'not_cancellable'; end if;
    v_shortage_evidence := v_shortage.shortage_evidence;
  elsif not found or v_hold.hold_kind is distinct from p_hold_kind then
    raise exception 'not_cancellable';
  end if;

  select p.revision into v_policy from zooget_private.pilot_safety_cancellation_policies p
  where p.hub_slug = v_order.hub_slug and p.authority_scope = v_scope
    and p.active and p.approved_at <= v_now for share;
  if not found then raise exception 'cancellation_disabled'; end if;

  insert into zooget_private.pilot_order_cancellations (
    order_id, capture_case_id, safety_policy_revision, safety_request_id, safety_incident_reference,
    safety_previous_status, safety_hold_kind, safety_lot_evidence, cancelled_at, cancelled_by,
    safety_shortage_case_id, safety_shortage_reviewed_at, safety_shortage_evidence, provider_payment_id, provider_order_id, amount_paise, currency, updated_at
  ) values (
    p_order_id, v_basis.capture_case_id, v_policy, p_request_id, v_incident, v_order.status, p_hold_kind, v_hold.lot_evidence, v_now, p_actor_id,
    p_stock_case_id, p_expected_updated_at, v_shortage_evidence, v_basis.provider_payment_id, v_basis.provider_order_id, v_basis.amount_paise, v_basis.currency, v_now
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

create or replace function zooget_private.pilot_safety_order_cancellation(
  p_actor_id uuid, p_order_id uuid, p_action text, p_request_id uuid, p_incident_reference text,
  p_hold_kind text, p_post_pack_date_only boolean
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql set search_path = '' as $$
  select * from zooget_private.pilot_safety_order_cancellation(p_actor_id, p_order_id, p_action, p_request_id,
    p_incident_reference, p_hold_kind, p_post_pack_date_only, null, null);
$$;

create function public.pilot_safety_order_cancellation_v3(
  p_actor_id uuid, p_order_id uuid, p_action text, p_request_id uuid default null,
  p_incident_reference text default null, p_hold_kind text default null, p_stock_case_id uuid default null,
  p_expected_updated_at timestamptz default null
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql security definer set search_path = '' as $$
  select * from zooget_private.pilot_safety_order_cancellation(p_actor_id, p_order_id, p_action,
    p_request_id, p_incident_reference, p_hold_kind, false, p_stock_case_id, p_expected_updated_at);
$$;

create function public.hub_pilot_safety_held_orders_v3(p_hub_slug text)
returns table (order_id uuid, status text, updated_at timestamptz, amount_paise bigint, currency text,
  policy_eligible boolean, hold_kind text, stock_case_id uuid, stock_case_count integer)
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
      ), held.hold_kind, shortage.case_id, shortage.case_count
    from zooget_private.checkout_orders o
    left join lateral zooget_private.pilot_held_order_safety_snapshot(o.id, p_hub_slug, statement_timestamp()) lot on true
    left join lateral zooget_private.pilot_stock_shortage_snapshot(o, statement_timestamp()) shortage
      on lot.hold_kind is null
    cross join lateral (select coalesce(lot.hold_kind,
      case when shortage.case_id is not null then 'stock_shortage' end) as hold_kind) held
    left join zooget_private.pilot_order_cancellation_basis b on b.order_id = o.id
    cross join lateral (select zooget_private.pilot_safety_capture_uncontested(b) as uncontested) evidence
    where o.hub_slug = p_hub_slug and o.status in ('confirmed', 'picking', 'packed', 'out_for_delivery')
      and held.hold_kind is not null and zooget_private.pilot_fulfillment_order_is_eligible(o.id)
    order by coalesce(o.fulfillment_updated_at, o.created_at), o.id limit 50;
end;
$$;

create or replace function zooget_private.resolve_stock_discrepancy(p_case_id uuid, p_pilot boolean)
returns setof zooget_private.stock_discrepancy_summary
language plpgsql
set search_path = ''
as $$
declare
  v_hub_slug constant text := 'ramanathapuram-city-center';
  v_order zooget_private.checkout_orders%rowtype;
  v_case zooget_private.stock_discrepancies%rowtype;
  v_before integer;
  v_after integer;
  v_now timestamptz;
  v_failure text;
begin
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'fulfillment_disabled';
  end if;
  perform zooget_private.lock_admin_membership(v_hub_slug);
  if p_case_id is null then
    raise exception 'invalid_request';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Stock reconciliation requires READ COMMITTED isolation';
  end if;

  select o.* into v_order from zooget_private.checkout_orders o
  join zooget_private.stock_discrepancies d on d.order_id = o.id
  where d.case_id = p_case_id and o.hub_slug = v_hub_slug
  for update of o;
  if not found or (p_pilot and not zooget_private.pilot_fulfillment_order_is_eligible(v_order.id)) then
    raise exception 'forbidden';
  end if;

  select d.* into strict v_case from zooget_private.stock_discrepancies d where d.case_id = p_case_id;
  if v_case.resolved_at is null then
    if v_order.status <> 'picking' then
      raise exception 'stale_transition';
    end if;

    -- Both environments must check the complete traced order before deducting
    -- replacement units. Reload the current lot after these catalog locks.
    perform 1 from jsonb_to_recordset(v_order.items) i(product_id uuid)
    join zooget_private.hub_catalog c on c.hub_slug = v_hub_slug and c.product_id = i.product_id
    order by c.product_id for update of c;

    select c.available_units into v_before
    from zooget_private.hub_catalog c
    where c.hub_slug = v_hub_slug and c.product_id = v_case.product_id
    for update;
    v_now := clock_timestamp();
    if p_pilot then
      v_failure := zooget_private.pilot_stock_replacement_failure(v_order, v_case, v_now);
      if v_failure is not null then raise exception using message = v_failure; end if;
    else
      if not found or v_before - zooget_private.reserved_units(v_hub_slug, v_case.product_id, v_now) < v_case.missing_units
        or exists (
          select 1 from zooget_private.inventory_lots l join zooget_private.product_recalls r using (lot_id)
          where l.hub_slug = v_hub_slug and l.product_id = v_case.product_id
        ) then
        raise exception 'insufficient_stock';
      end if;
      if zooget_private.order_lot_date_held(v_order.id, v_hub_slug, v_now)
        or zooget_private.catalog_lot_date_available(v_hub_slug, v_case.product_id, v_now) is not true then
        raise exception 'lot_date_hold';
      end if;
    end if;

    update zooget_private.hub_catalog c
    set available_units = c.available_units - v_case.missing_units
    where c.hub_slug = v_hub_slug and c.product_id = v_case.product_id
    returning c.available_units into v_after;

    update zooget_private.stock_discrepancies d
    set resolved_at = v_now, resolved_by = auth.uid(), stock_before_units = v_before, stock_after_units = v_after
    where d.case_id = p_case_id;

    update zooget_private.checkout_orders o
    set fulfillment_updated_at = v_now
    where o.id = v_order.id;
  end if;
  return query select s.* from zooget_private.stock_discrepancy_summary s where s.case_id = p_case_id;
end;
$$;

create or replace function zooget_private.hub_stock_discrepancies(p_hub_slug text, p_pilot boolean)
returns setof zooget_private.stock_discrepancy_summary
language plpgsql
stable
set search_path = ''
as $$
declare
  v_admin boolean := public.admin_hub_access_v1(p_hub_slug);
  v_actor_id uuid := auth.uid();
begin
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'fulfillment_disabled';
  end if;
  if p_hub_slug is distinct from 'ramanathapuram-city-center' or
    (not v_admin and not exists (
      select 1 from zooget_private.hub_staff_memberships m
      where m.hub_slug = p_hub_slug and m.user_id = v_actor_id and m.role = 'picker' and m.active
    )) then
    raise exception 'forbidden';
  end if;

  return query
    select s.case_id, s.order_id, s.product_id, s.name_en, s.name_ta, s.missing_units,
      s.status, s.reported_at, s.resolved_at, s.stock_before_units, s.stock_after_units
    from zooget_private.stock_discrepancy_summary s
    join zooget_private.checkout_orders o on o.id = s.order_id
    where o.hub_slug = p_hub_slug and (v_admin or o.status = 'picking')
      and (not p_pilot or (
        zooget_private.pilot_fulfillment_order_is_eligible(o.id) and not exists (
          select 1 from zooget_private.pilot_order_cancellations a
          where a.order_id = o.id and a.safety_hold_kind = 'stock_shortage'
        )
      ))
    order by s.resolved_at is not null, s.reported_at desc, s.case_id desc
    limit 50;
end;
$$;

revoke all on function zooget_private.pilot_stock_replacement_failure(
    zooget_private.checkout_orders, zooget_private.stock_discrepancies, timestamptz),
  zooget_private.pilot_stock_shortage_snapshot(zooget_private.checkout_orders,timestamptz),
  zooget_private.lock_pilot_shortage_reservations(uuid,text),
  zooget_private.pilot_safety_order_cancellation(uuid,uuid,text,uuid,text,text,boolean,uuid,timestamptz),
  public.pilot_safety_order_cancellation_v3(uuid,uuid,text,uuid,text,text,uuid,timestamptz),
  public.hub_pilot_safety_held_orders_v3(text)
from public, anon, authenticated, service_role;
grant execute on function public.pilot_safety_order_cancellation_v3(uuid,uuid,text,uuid,text,text,uuid,timestamptz)
  to service_role;
grant execute on function public.hub_pilot_safety_held_orders_v3(text) to authenticated;
