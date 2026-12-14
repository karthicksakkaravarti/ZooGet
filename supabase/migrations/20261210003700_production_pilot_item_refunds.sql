-- Owners approve eligible reasons before quotes can offer paid item remedies.
create table zooget_private.pilot_item_refund_policies (
  revision uuid primary key default gen_random_uuid(),
  hub_slug text not null default 'ramanathapuram-city-center' references zooget_private.hubs (slug)
    check (hub_slug = 'ramanathapuram-city-center'),
  approval_reference text not null check (char_length(approval_reference) between 3 and 200
    and approval_reference = btrim(approval_reference) and approval_reference !~ '[[:cntrl:]]'),
  approved_by uuid not null,
  approved_at timestamptz not null check (isfinite(approved_at)),
  allow_missing boolean not null default false,
  allow_damaged boolean not null default false,
  allow_recalled boolean not null default false,
  active boolean not null default false,
  check (allow_missing or allow_damaged or allow_recalled)
);
create unique index pilot_item_refund_one_active_policy
  on zooget_private.pilot_item_refund_policies (hub_slug) where active;

alter table zooget_private.pilot_item_refund_policies enable row level security;
revoke all on zooget_private.pilot_item_refund_policies from public, anon, authenticated, service_role;

alter table zooget_private.pilot_checkout_quotes add column item_refund_policy_revision uuid
  references zooget_private.pilot_item_refund_policies (revision);
create index pilot_quote_item_refund_policy_revision
  on zooget_private.pilot_checkout_quotes (item_refund_policy_revision) where item_refund_policy_revision is not null;

create function zooget_private.reject_pilot_item_refund_policy_edit()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'item_refund_policy_immutable';
end;
$$;

create trigger guard_pilot_item_refund_policy_terms
  before update of revision, hub_slug, approval_reference, approved_by, approved_at, allow_missing, allow_damaged, allow_recalled
  on zooget_private.pilot_item_refund_policies for each row
  execute function zooget_private.reject_pilot_item_refund_policy_edit();
create trigger guard_pilot_quote_item_refund_policy
  before update of item_refund_policy_revision on zooget_private.pilot_checkout_quotes for each row
  execute function zooget_private.reject_pilot_item_refund_policy_edit();

create function zooget_private.pin_pilot_item_refund_policy()
returns trigger language plpgsql set search_path = '' as $$
begin
  select p.revision into new.item_refund_policy_revision
  from zooget_private.pilot_item_refund_policies p
  where zooget_private.production_pilot_is_designated() and p.hub_slug = 'ramanathapuram-city-center'
    and p.active and p.approved_at <= clock_timestamp()
  for share;
  return new;
end;
$$;

create trigger pin_pilot_quote_item_refund_policy
  before insert on zooget_private.pilot_checkout_quotes for each row
  execute function zooget_private.pin_pilot_item_refund_policy();

create table zooget_private.pilot_item_refunds (
  attempt_id uuid primary key default gen_random_uuid(),
  order_id uuid not null references zooget_private.checkout_orders (id),
  request_id uuid not null,
  product_id uuid not null,
  quantity integer not null check (quantity between 1 and 99),
  reason text not null check (reason in ('missing', 'damaged', 'recalled')),
  requested_by uuid not null,
  policy_revision uuid not null references zooget_private.pilot_item_refund_policies (revision),
  capture_case_id uuid not null references zooget_private.checkout_captures (case_id),
  provider_payment_id text not null check (provider_payment_id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$'),
  provider_order_id text not null check (provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$'),
  amount_paise bigint not null check (amount_paise between 100 and 9007199254740991),
  captured_amount_paise bigint not null check (captured_amount_paise between amount_paise and 9007199254740991),
  currency text not null check (currency = 'INR'),
  refund_receipt text generated always as ('ZG-I-' || replace(attempt_id::text, '-', '')) stored unique,
  refund_status text not null default 'pending' check (refund_status in ('pending', 'processed', 'failed', 'needs_review')),
  provider_refund_id text unique check (provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  created_at timestamptz not null default clock_timestamp() check (isfinite(created_at)),
  updated_at timestamptz not null default clock_timestamp() check (isfinite(updated_at) and updated_at >= created_at),
  unique (order_id, request_id),
  check (refund_status in ('pending', 'needs_review') or provider_refund_id is not null)
);
create unique index pilot_item_refunds_one_unresolved
  on zooget_private.pilot_item_refunds (order_id) where refund_status in ('pending', 'needs_review');

create table zooget_private.pilot_item_refund_events (
  event_id uuid primary key default gen_random_uuid(),
  attempt_id uuid not null references zooget_private.pilot_item_refunds (attempt_id),
  actor_id uuid not null,
  refund_status text not null check (refund_status in ('pending', 'processed', 'failed', 'needs_review')),
  provider_refund_id text check (provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  recorded_at timestamptz not null check (isfinite(recorded_at))
);
create index pilot_item_refund_events_by_attempt on zooget_private.pilot_item_refund_events (attempt_id, recorded_at);

alter table zooget_private.pilot_item_refunds enable row level security;
alter table zooget_private.pilot_item_refund_events enable row level security;
revoke all on zooget_private.pilot_item_refunds, zooget_private.pilot_item_refund_events
  from public, anon, authenticated, service_role;

alter table zooget_private.pilot_provider_refund_bindings
  drop constraint pilot_provider_refund_bindings_ledger_check,
  add constraint pilot_provider_refund_bindings_ledger_check check (ledger in ('late_capture', 'cancelled_order', 'order_item'));
create trigger bind_pilot_item_refund_identity before insert or update of provider_refund_id
  on zooget_private.pilot_item_refunds for each row execute function zooget_private.bind_pilot_refund_identity('order_item');

-- Match the original delivered order, accepted quote and uncontested confirmed capture.
create view zooget_private.pilot_item_refund_basis as
  select b.order_id, b.reservation_id, b.capture_case_id, b.provider_payment_id, b.provider_order_id, b.currency,
    b.amount_paise as captured_paise, b.capture_uncontested, o.hub_slug, q.item_refund_policy_revision as policy_revision,
    q.items, q.payable_paise - q.delivery_fee_paise - q.delivery_additional_tax_paise as merchandise_and_tax_paise
  from zooget_private.pilot_order_cancellation_basis b
  join zooget_private.checkout_orders o on o.id = b.order_id
  join zooget_private.pilot_checkout_quotes q on q.reservation_id = b.reservation_id
  where b.status = 'delivered' and q.item_refund_policy_revision is not null
    and not exists (select 1 from zooget_private.pilot_order_cancellations c where c.order_id = b.order_id);

-- Quote line taxes are stored as quantity times the original tax per unit.
create function zooget_private.pilot_item_refund_prices(p_order_id uuid)
returns table (product_id uuid, quantity integer, refund_unit_price_paise bigint, refund_reasons text[])
language sql
stable
set search_path = ''
as $$
  select i.product_id, i.quantity,
    i.unit_price_paise + (i.additional_tax_paise / nullif(i.quantity, 0)),
    array_remove(array[
      case when policy.allow_missing then 'missing'::text end,
      case when policy.allow_damaged then 'damaged'::text end,
      case when policy.allow_recalled and exists (
        select 1 from zooget_private.order_inventory_lots pick
        join zooget_private.inventory_lots l using (lot_id, product_id)
        join zooget_private.product_recalls recall using (lot_id)
        where pick.order_id = b.order_id and pick.product_id = i.product_id and pick.quantity = i.quantity
          and pick.picked_at is not null and l.hub_slug = b.hub_slug
      ) then 'recalled'::text end
    ], null::text)
  from zooget_private.pilot_item_refund_basis b
  join zooget_private.pilot_item_refund_policies policy on policy.revision = b.policy_revision and policy.hub_slug = b.hub_slug
  cross join lateral jsonb_to_recordset(b.items) i(product_id uuid, quantity integer,
    unit_price_paise bigint, additional_tax_paise bigint)
  where b.order_id = p_order_id and i.quantity between 1 and 99 and i.unit_price_paise > 0
    and i.additional_tax_paise >= 0 and mod(i.additional_tax_paise, nullif(i.quantity, 0)) = 0;
$$;

create function zooget_private.pilot_item_refund_receipt_rows(p_order_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'refund_id', a.attempt_id, 'request_id', a.request_id, 'product_id', a.product_id,
    'quantity', a.quantity, 'reason', a.reason, 'status', a.refund_status, 'amount_paise', a.amount_paise
  ) order by a.created_at, a.attempt_id), '[]'::jsonb)
  from zooget_private.pilot_item_refunds a where a.order_id = p_order_id;
$$;

create function zooget_private.pilot_item_refund_payload(a zooget_private.pilot_item_refunds, p_may_submit boolean)
returns table (attempt_id uuid, order_id uuid, request_id uuid, product_id uuid, quantity integer, reason text,
  refund_status text, amount_paise bigint, captured_amount_paise bigint, currency text, provider_payment_id text,
  provider_order_id text, provider_refund_id text, refund_receipt text, should_submit boolean, prior_refunds jsonb)
language sql stable set search_path = '' as $$
  select a.attempt_id, a.order_id, a.request_id, a.product_id, a.quantity, a.reason,
    a.refund_status, a.amount_paise, a.captured_amount_paise, a.currency, a.provider_payment_id, a.provider_order_id,
    a.provider_refund_id, a.refund_receipt,
    p_may_submit and a.refund_status = 'pending' and a.provider_refund_id is null,
    (select coalesce(jsonb_agg(jsonb_build_object(
      'provider_refund_id', r.provider_refund_id, 'refund_receipt', r.refund_receipt,
      'amount_paise', r.amount_paise, 'refund_status', r.refund_status
    ) order by r.created_at, r.attempt_id), '[]'::jsonb)
    from zooget_private.pilot_item_refunds r
    where r.order_id = a.order_id and r.capture_case_id = a.capture_case_id and r.attempt_id <> a.attempt_id
      and r.refund_status in ('processed', 'failed') and r.provider_refund_id is not null);
$$;

create function public.pilot_item_refund_v1(
  p_user_id uuid, p_order_id uuid, p_request_id uuid, p_action text,
  p_product_id uuid, p_quantity integer, p_reason text
)
returns table (attempt_id uuid, order_id uuid, request_id uuid, product_id uuid, quantity integer, reason text,
  refund_status text, amount_paise bigint, captured_amount_paise bigint, currency text, provider_payment_id text,
  provider_order_id text, provider_refund_id text, refund_receipt text, should_submit boolean, prior_refunds jsonb)
language plpgsql security definer set search_path = '' as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
  v_attempt zooget_private.pilot_item_refunds;
  v_basis zooget_private.pilot_item_refund_basis;
  v_item record;
  v_claimed_quantity bigint;
  v_claimed_amount numeric;
  v_amount bigint;
  v_now timestamptz;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'item_refund_disabled'; end if;
  if p_user_id is null or p_order_id is null or p_request_id is null
    or (p_action in ('prepare', 'status', 'authorize')) is not true
    or (p_action = 'prepare' and (p_product_id is null or (p_quantity between 1 and 99) is not true
      or (p_reason in ('missing', 'damaged', 'recalled')) is not true))
    or (p_action <> 'prepare' and (p_product_id is not null or p_quantity is not null or p_reason is not null))
  then raise exception 'invalid_request'; end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Paid item refunds require READ COMMITTED isolation';
  end if;

  perform 1 from zooget_private.hub_staff_memberships m
    where m.user_id = p_user_id and m.hub_slug = v_hub and m.role = 'admin' and m.active for share;
  if not found then raise insufficient_privilege using message = 'forbidden'; end if;
  -- The order lock serializes all claims and results for its original capture.
  perform 1 from zooget_private.checkout_orders o
    where o.id = p_order_id and o.hub_slug = v_hub and o.status = 'delivered' for update;
  if not found then raise exception 'not_refundable'; end if;

  select a.* into v_attempt from zooget_private.pilot_item_refunds a
    where a.order_id = p_order_id and a.request_id = p_request_id for update;
  if found then
    if p_action = 'prepare' and (v_attempt.product_id, v_attempt.quantity, v_attempt.reason) is distinct from
      (p_product_id, p_quantity, p_reason) then raise exception 'request_conflict'; end if;
    if p_action = 'status' or v_attempt.refund_status <> 'pending' or v_attempt.provider_refund_id is not null then
      return query select * from zooget_private.pilot_item_refund_payload(v_attempt, false);
      return;
    end if;

    -- Only fresh authorization may submit a still-unbound pending attempt.
    if p_action = 'authorize' then
      perform 1 from zooget_private.pilot_razorpay_capture_receipts c
        where c.provider_payment_id = v_attempt.provider_payment_id for share;
    end if;
    select b.* into v_basis from zooget_private.pilot_item_refund_basis b where b.order_id = p_order_id;
    if not found or (v_basis.capture_case_id, v_basis.policy_revision, v_basis.provider_payment_id,
      v_basis.provider_order_id, v_basis.captured_paise, v_basis.currency) is distinct from (v_attempt.capture_case_id,
      v_attempt.policy_revision, v_attempt.provider_payment_id, v_attempt.provider_order_id, v_attempt.captured_amount_paise,
      v_attempt.currency)
    then raise exception 'refund_conflict'; end if;
    if not v_basis.capture_uncontested then
      v_now := greatest(clock_timestamp(), v_attempt.updated_at);
      update zooget_private.pilot_item_refunds a set refund_status = 'needs_review', updated_at = v_now
        where a.attempt_id = v_attempt.attempt_id returning * into v_attempt;
      insert into zooget_private.pilot_item_refund_events (attempt_id, actor_id, refund_status, recorded_at)
        values (v_attempt.attempt_id, p_user_id, 'needs_review', v_now);
    end if;
    return query select * from zooget_private.pilot_item_refund_payload(v_attempt, true);
    return;
  end if;

  if p_action <> 'prepare' then raise exception 'refund_not_found'; end if;
  select b.* into v_basis from zooget_private.pilot_item_refund_basis b where b.order_id = p_order_id;
  if not found then raise exception 'not_refundable'; end if;
  if not v_basis.capture_uncontested then raise exception 'refund_conflict'; end if;
  if exists (select 1 from zooget_private.pilot_item_refunds a where a.order_id = p_order_id
    and a.refund_status in ('pending', 'needs_review')) then raise exception 'refund_in_progress'; end if;

  select i.* into v_item from zooget_private.pilot_item_refund_prices(p_order_id) i where i.product_id = p_product_id;
  if not found then raise exception 'refund_quantity_exceeded'; end if;
  if (p_reason = any(v_item.refund_reasons)) is not true then raise exception 'not_refundable'; end if;

  select coalesce(sum(a.quantity) filter (where a.product_id = p_product_id), 0), coalesce(sum(a.amount_paise), 0)
    into v_claimed_quantity, v_claimed_amount from zooget_private.pilot_item_refunds a
    where a.order_id = p_order_id and a.refund_status <> 'failed';
  if p_quantity > v_item.quantity - v_claimed_quantity then raise exception 'refund_quantity_exceeded'; end if;

  v_amount := p_quantity * v_item.refund_unit_price_paise;
  if v_amount < 100 then raise exception 'refund_amount_too_small'; end if;
  if v_claimed_amount + v_amount > least(v_basis.captured_paise, v_basis.merchandise_and_tax_paise) then
    raise exception 'refund_amount_exceeded';
  end if;
  v_now := clock_timestamp();
  insert into zooget_private.pilot_item_refunds (order_id, request_id, product_id, quantity, reason,
    requested_by, policy_revision, capture_case_id, provider_payment_id, provider_order_id, amount_paise,
    captured_amount_paise, currency, created_at, updated_at)
  values (p_order_id, p_request_id, p_product_id, p_quantity, p_reason, p_user_id, v_basis.policy_revision,
    v_basis.capture_case_id, v_basis.provider_payment_id, v_basis.provider_order_id, v_amount, v_basis.captured_paise, v_basis.currency,
    v_now, v_now)
  returning * into v_attempt;
  insert into zooget_private.pilot_item_refund_events (attempt_id, actor_id, refund_status, recorded_at)
    values (v_attempt.attempt_id, p_user_id, 'pending', v_now);
  return query select * from zooget_private.pilot_item_refund_payload(v_attempt, true);
end;
$$;

create function public.record_pilot_item_refund_v1(
  p_user_id uuid, p_order_id uuid, p_request_id uuid, p_attempt_id uuid, p_provider_payment_id text,
  p_provider_order_id text, p_provider_refund_id text, p_refund_receipt text, p_amount_paise bigint,
  p_currency text, p_status text
)
returns table (attempt_id uuid, order_id uuid, request_id uuid, product_id uuid, quantity integer, reason text,
  refund_status text, amount_paise bigint, captured_amount_paise bigint, currency text, provider_payment_id text,
  provider_order_id text, provider_refund_id text, refund_receipt text, should_submit boolean, prior_refunds jsonb)
language plpgsql security definer set search_path = '' as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
  v_attempt zooget_private.pilot_item_refunds;
  v_provider_refund_id text;
  v_now timestamptz;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'item_refund_disabled'; end if;
  if p_user_id is null or p_order_id is null or p_request_id is null or p_attempt_id is null
    or (p_status in ('pending', 'processed', 'failed', 'needs_review')) is not true
    or (case when p_status = 'needs_review' then p_provider_refund_id is null
      else p_provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$' end) is not true
  then raise exception 'invalid_request'; end if;

  perform 1 from zooget_private.hub_staff_memberships m
    where m.user_id = p_user_id and m.hub_slug = v_hub and m.role = 'admin' and m.active for share;
  if not found then raise insufficient_privilege using message = 'forbidden'; end if;
  perform 1 from zooget_private.checkout_orders o
    where o.id = p_order_id and o.hub_slug = v_hub and o.status = 'delivered' for update;
  if not found then raise exception 'not_refundable'; end if;

  select a.* into v_attempt from zooget_private.pilot_item_refunds a
    where a.order_id = p_order_id and a.request_id = p_request_id for update;
  if not found or (v_attempt.attempt_id, v_attempt.provider_payment_id, v_attempt.provider_order_id,
    v_attempt.refund_receipt, v_attempt.amount_paise, v_attempt.currency) is distinct from
    (p_attempt_id, p_provider_payment_id, p_provider_order_id, p_refund_receipt, p_amount_paise, p_currency)
    or (v_attempt.provider_refund_id is not null and p_provider_refund_id is not null
      and v_attempt.provider_refund_id <> p_provider_refund_id)
  then raise exception 'refund_conflict'; end if;
  v_provider_refund_id := coalesce(v_attempt.provider_refund_id, p_provider_refund_id);

  if v_attempt.refund_status in ('processed', 'failed') then
    -- A slow response must not undo a terminal provider result already recorded.
    if p_status in ('processed', 'failed') and p_status <> v_attempt.refund_status then
      raise exception 'refund_conflict';
    end if;
    return query select * from zooget_private.pilot_item_refund_payload(v_attempt, false);
    return;
  end if;

  if (p_status, v_provider_refund_id) is distinct from (v_attempt.refund_status, v_attempt.provider_refund_id) then
    v_now := greatest(clock_timestamp(), v_attempt.updated_at);
    update zooget_private.pilot_item_refunds a set provider_refund_id = v_provider_refund_id,
      refund_status = p_status, updated_at = v_now where a.attempt_id = v_attempt.attempt_id returning * into v_attempt;
    insert into zooget_private.pilot_item_refund_events
      (attempt_id, actor_id, refund_status, provider_refund_id, recorded_at)
    values (v_attempt.attempt_id, p_user_id, p_status, v_provider_refund_id, v_now);
  end if;
  return query select * from zooget_private.pilot_item_refund_payload(v_attempt, false);
end;
$$;

create function public.hub_pilot_item_refund_orders_v1(p_hub_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'item_refund_disabled'; end if;
  if not public.admin_hub_access_v1(p_hub_slug) then raise insufficient_privilege using message = 'forbidden'; end if;

  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'order_id', page.id, 'created_at', page.created_at, 'subtotal_paise', page.subtotal_paise,
      'paid_total_paise', page.captured_paise,
      'items', (
        select coalesce(jsonb_agg(l.value || jsonb_build_object(
          'refund_unit_price_paise', p.refund_unit_price_paise,
          'refund_reasons', case when page.capture_uncontested then coalesce(p.refund_reasons, array[]::text[])
            else array[]::text[] end
        ) order by l.ordinality), '[]'::jsonb)
        from jsonb_array_elements(page.items) with ordinality l
        left join zooget_private.pilot_item_refund_prices(page.id) p on p.product_id = (l.value->>'product_id')::uuid
      ),
      'item_refunds', zooget_private.pilot_item_refund_receipt_rows(page.id)
    ) order by page.has_unresolved desc, page.created_at desc, page.id desc), '[]'::jsonb)
    from (
      select o.id, o.created_at, o.subtotal_paise, o.items, b.captured_paise, b.capture_uncontested,
        exists (select 1 from zooget_private.pilot_item_refunds a
          where a.order_id = o.id and a.refund_status in ('pending', 'needs_review')) as has_unresolved
      from zooget_private.pilot_item_refund_basis b join zooget_private.checkout_orders o on o.id = b.order_id
      where b.hub_slug = p_hub_slug and (b.capture_uncontested or exists (
        select 1 from zooget_private.pilot_item_refunds a where a.order_id = o.id
      ))
      order by has_unresolved desc, o.created_at desc, o.id desc
      limit 25
    ) page
  );
end;
$$;

revoke all on zooget_private.pilot_item_refund_basis from public, anon, authenticated, service_role;
revoke all on function zooget_private.reject_pilot_item_refund_policy_edit(),
  zooget_private.pin_pilot_item_refund_policy(), zooget_private.pilot_item_refund_prices(uuid),
  zooget_private.pilot_item_refund_receipt_rows(uuid),
  zooget_private.pilot_item_refund_payload(zooget_private.pilot_item_refunds, boolean),
  public.hub_pilot_item_refund_orders_v1(text),
  public.pilot_item_refund_v1(uuid,uuid,uuid,text,uuid,integer,text),
  public.record_pilot_item_refund_v1(uuid,uuid,uuid,uuid,text,text,text,text,bigint,text,text)
  from public, anon, authenticated, service_role;
grant execute on function public.hub_pilot_item_refund_orders_v1(text) to authenticated;
grant execute on function public.pilot_item_refund_v1(uuid,uuid,uuid,text,uuid,integer,text),
  public.record_pilot_item_refund_v1(uuid,uuid,uuid,uuid,text,text,text,text,bigint,text,text) to service_role;

-- Item-level refunds reconcile on their own verified amount against the original capture.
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
            b.capture_case_id, b.cancellation_policy_revision, b.provider_payment_id, b.provider_order_id, b.amount_paise, b.currency
          ) = (a.capture_case_id, a.policy_revision, a.provider_payment_id, a.provider_order_id, a.amount_paise, a.currency)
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
