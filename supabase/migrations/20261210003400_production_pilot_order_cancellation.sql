-- A financial owner publishes an approved revision before new quotes can offer full cancellation.
create table zooget_private.pilot_order_cancellation_policies (
  revision uuid primary key default gen_random_uuid(),
  hub_slug text not null default 'ramanathapuram-city-center' references zooget_private.hubs (slug)
    check (hub_slug = 'ramanathapuram-city-center'),
  approval_reference text not null check (char_length(btrim(approval_reference)) between 3 and 200
    and approval_reference = btrim(approval_reference) and approval_reference !~ '[[:cntrl:]]'),
  approved_by uuid not null,
  approved_at timestamptz not null check (isfinite(approved_at)),
  active boolean not null default false
);
create unique index pilot_order_cancel_one_active_policy
  on zooget_private.pilot_order_cancellation_policies (hub_slug) where active;

alter table zooget_private.pilot_checkout_quotes add column cancellation_policy_revision uuid
  references zooget_private.pilot_order_cancellation_policies (revision);
create index pilot_quote_cancellation_policy_revision
  on zooget_private.pilot_checkout_quotes (cancellation_policy_revision) where cancellation_policy_revision is not null;

create function zooget_private.reject_pilot_cancellation_revision_edit()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'cancellation_policy_immutable';
end;
$$;

create trigger guard_pilot_cancellation_policy_terms
  before update of revision, hub_slug, approval_reference, approved_by, approved_at
  on zooget_private.pilot_order_cancellation_policies
  for each row execute function zooget_private.reject_pilot_cancellation_revision_edit();

create trigger guard_pilot_quote_cancellation_policy
  before update of cancellation_policy_revision on zooget_private.pilot_checkout_quotes
  for each row execute function zooget_private.reject_pilot_cancellation_revision_edit();

create function zooget_private.pin_pilot_cancellation_policy()
returns trigger language plpgsql set search_path = '' as $$
begin
  -- Retry reads the stored policy; a later activation does not change accepted terms.
  select p.revision into new.cancellation_policy_revision
  from zooget_private.pilot_order_cancellation_policies p
  where zooget_private.production_pilot_is_designated()
    and p.hub_slug = 'ramanathapuram-city-center' and p.active
    and p.approved_at <= clock_timestamp()
  for share;
  return new;
end;
$$;

create trigger pin_pilot_quote_cancellation_policy
  before insert on zooget_private.pilot_checkout_quotes
  for each row execute function zooget_private.pin_pilot_cancellation_policy();

create or replace function zooget_private.pilot_quote_payload(q zooget_private.pilot_checkout_quotes)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'quote_id', q.quote_id, 'reservation_id', q.reservation_id, 'pricing_revision', q.pricing_revision,
    'merchandise_paise', q.merchandise_paise, 'delivery_fee_paise', q.delivery_fee_paise,
    'included_tax_paise', q.included_tax_paise, 'additional_tax_paise', q.additional_tax_paise,
    'payable_paise', q.payable_paise, 'currency', 'INR', 'expires_at', q.expires_at, 'accepted_at', q.accepted_at
  ) || case when q.cancellation_policy_revision is null then '{}'::jsonb
    else jsonb_build_object('cancellation_policy_revision', q.cancellation_policy_revision,
      'full_cancellation_before_picking', true) end;
$$;

create table zooget_private.pilot_order_cancellations (
  order_id uuid primary key references zooget_private.checkout_orders (id),
  attempt_id uuid not null unique default gen_random_uuid(),
  capture_case_id uuid not null unique references zooget_private.checkout_captures (case_id),
  policy_revision uuid not null references zooget_private.pilot_order_cancellation_policies (revision),
  cancelled_at timestamptz not null check (isfinite(cancelled_at)),
  cancelled_by uuid not null,
  provider_payment_id text not null unique check (provider_payment_id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$'),
  provider_order_id text not null check (provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$'),
  amount_paise bigint not null check (amount_paise between 100 and 9007199254740991),
  currency text not null check (currency = 'INR'),
  refund_receipt text generated always as ('ZG-C-' || replace(attempt_id::text, '-', '')) stored unique,
  refund_status text not null default 'pending' check (refund_status in ('pending', 'processed', 'failed', 'needs_review')),
  provider_refund_id text unique check (provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  updated_at timestamptz not null check (isfinite(updated_at) and updated_at >= cancelled_at),
  check (refund_status in ('pending', 'needs_review') or provider_refund_id is not null)
);

create table zooget_private.pilot_order_cancellation_stock (
  order_id uuid not null references zooget_private.pilot_order_cancellations (order_id),
  product_id uuid not null,
  quantity integer not null check (quantity between 1 and 99),
  original_lot_id uuid,
  outcome text not null check (outcome in ('restored', 'missing_lot', 'quantity_mismatch',
    'lot_retired', 'lot_recalled', 'catalog_disabled', 'capacity_conflict')),
  primary key (order_id, product_id)
);

create table zooget_private.pilot_order_refund_events (
  event_id uuid primary key default gen_random_uuid(),
  attempt_id uuid not null references zooget_private.pilot_order_cancellations (attempt_id),
  actor_id uuid not null,
  refund_status text not null check (refund_status in ('pending', 'processed', 'failed', 'needs_review')),
  provider_refund_id text check (provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  recorded_at timestamptz not null check (isfinite(recorded_at))
);
create index pilot_order_refund_events_by_attempt on zooget_private.pilot_order_refund_events (attempt_id, recorded_at);

-- One provider refund ID can belong to only one attempt across both paid ledgers.
create table zooget_private.pilot_provider_refund_bindings (
  provider_refund_id text primary key check (provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  ledger text not null check (ledger in ('late_capture', 'cancelled_order')),
  attempt_id uuid not null,
  unique (ledger, attempt_id)
);

insert into zooget_private.pilot_provider_refund_bindings (provider_refund_id, ledger, attempt_id)
  select r.provider_refund_id, 'late_capture', r.attempt_id
  from zooget_private.pilot_capture_refunds r where r.provider_refund_id is not null;

create function zooget_private.bind_pilot_refund_identity()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.provider_refund_id is null then return new; end if;
  insert into zooget_private.pilot_provider_refund_bindings (provider_refund_id, ledger, attempt_id)
  values (new.provider_refund_id, TG_ARGV[0], new.attempt_id)
  on conflict (provider_refund_id) do nothing;
  if not found and not exists (
    select 1 from zooget_private.pilot_provider_refund_bindings b
    where b.provider_refund_id = new.provider_refund_id and b.ledger = TG_ARGV[0] and b.attempt_id = new.attempt_id
  ) then
    raise exception '%', case when TG_ARGV[0] = 'late_capture' then 'refund_mismatch' else 'refund_conflict' end;
  end if;
  return new;
end;
$$;

create trigger bind_pilot_late_refund_identity before insert or update of provider_refund_id
  on zooget_private.pilot_capture_refunds for each row execute function zooget_private.bind_pilot_refund_identity('late_capture');
create trigger bind_pilot_order_refund_identity before insert or update of provider_refund_id
  on zooget_private.pilot_order_cancellations for each row execute function zooget_private.bind_pilot_refund_identity('cancelled_order');

alter table zooget_private.pilot_order_cancellation_policies enable row level security;
alter table zooget_private.pilot_order_cancellations enable row level security;
alter table zooget_private.pilot_order_cancellation_stock enable row level security;
alter table zooget_private.pilot_order_refund_events enable row level security;
alter table zooget_private.pilot_provider_refund_bindings enable row level security;
revoke all on zooget_private.pilot_order_cancellation_policies, zooget_private.pilot_order_cancellations,
  zooget_private.pilot_order_cancellation_stock, zooget_private.pilot_order_refund_events,
  zooget_private.pilot_provider_refund_bindings from public, anon, authenticated, service_role;

create view zooget_private.pilot_order_cancellation_basis as
  select o.order_id, o.reservation_id, o.status, o.payable_paise as amount_paise, o.currency,
    q.cancellation_policy_revision, c.capture_case_id, c.provider_payment_id, c.provider_order_id,
    not exists (
      select 1 from zooget_private.pilot_razorpay_capture_receipt_conflicts f
      where f.provider_payment_id = c.provider_payment_id
    ) and not exists (
      select 1 from zooget_private.pilot_razorpay_capture_receipts r
      where r.provider_payment_id = c.provider_payment_id
        and (r.state not in ('unmatched', 'acknowledged') or r.provider_order_id <> c.provider_order_id
          or r.amount_paise <> c.amount_paise or r.currency <> c.currency
          or (r.reservation_id is not null and r.reservation_id <> c.reservation_id))
    ) as capture_uncontested
  from zooget_private.pilot_receipt_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug and r.items = o.items
  join zooget_private.pilot_payment_capture_evidence c on c.reservation_id = o.reservation_id and c.disposition = 'confirmed'
  join zooget_private.pilot_checkout_quotes q on q.reservation_id = o.reservation_id;

revoke all on zooget_private.pilot_order_cancellation_basis from public, anon, authenticated, service_role;

create function zooget_private.pilot_order_cancellation_payload(
  a zooget_private.pilot_order_cancellations, p_should_submit boolean
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language sql stable set search_path = '' as $$
  select a.order_id, a.attempt_id, a.cancelled_at, a.refund_status, a.amount_paise, a.currency,
    a.provider_payment_id, a.provider_order_id, a.provider_refund_id, a.refund_receipt,
    p_should_submit and a.refund_status = 'pending' and a.provider_refund_id is null;
$$;

create function zooget_private.restore_pilot_cancelled_stock(o zooget_private.checkout_orders)
returns void language plpgsql volatile set search_path = '' as $$
begin
  -- Lot receipt and recall serialize on these same catalog rows.
  perform c.product_id
  from jsonb_to_recordset(o.items) i(product_id uuid, quantity integer)
  join zooget_private.hub_catalog c on c.hub_slug = o.hub_slug and c.product_id = i.product_id
  order by c.product_id for update of c;

  insert into zooget_private.pilot_order_cancellation_stock (order_id, product_id, quantity, original_lot_id, outcome)
  select o.id, i.product_id, i.quantity, t.lot_id,
    case
      when l.lot_id is null then 'missing_lot'
      when t.quantity <> i.quantity then 'quantity_mismatch'
      when l.retired_at is not null then 'lot_retired'
      when recall.recall_id is not null then 'lot_recalled'
      when not coalesce(c.enabled and p.enabled, false) then 'catalog_disabled'
      when c.available_units::bigint + i.quantity > l.received_units then 'capacity_conflict'
      else 'restored'
    end
  from jsonb_to_recordset(o.items) i(product_id uuid, quantity integer)
  left join zooget_private.order_inventory_lots t on t.order_id = o.id and t.product_id = i.product_id
  left join zooget_private.inventory_lots l on l.lot_id = t.lot_id and l.product_id = i.product_id and l.hub_slug = o.hub_slug
  left join zooget_private.product_recalls recall on recall.lot_id = l.lot_id
  left join zooget_private.hub_catalog c on c.hub_slug = o.hub_slug and c.product_id = i.product_id
  left join zooget_private.products p on p.id = i.product_id;

  update zooget_private.hub_catalog c set available_units = c.available_units + decision.quantity
  from zooget_private.pilot_order_cancellation_stock decision
  where decision.order_id = o.id and decision.outcome = 'restored'
    and c.hub_slug = o.hub_slug and c.product_id = decision.product_id;
end;
$$;

create function public.pilot_order_cancellation_v1(p_user_id uuid, p_order_id uuid, p_action text)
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

create function public.record_pilot_order_refund_v1(
  p_user_id uuid, p_order_id uuid, p_attempt_id uuid, p_provider_payment_id text, p_provider_order_id text,
  p_provider_refund_id text, p_refund_receipt text, p_amount_paise bigint, p_currency text, p_status text
)
returns table (order_id uuid, attempt_id uuid, cancelled_at timestamptz, refund_status text, amount_paise bigint,
  currency text, provider_payment_id text, provider_order_id text, provider_refund_id text, refund_receipt text,
  should_submit boolean)
language plpgsql security definer set search_path = '' as $$
declare
  v_attempt zooget_private.pilot_order_cancellations;
  v_refund_id text;
  v_now timestamptz;
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'cancellation_disabled'; end if;
  if p_user_id is null or p_order_id is null or p_attempt_id is null
    or (p_status in ('pending', 'processed', 'failed', 'needs_review')) is not true
    or (case when p_status = 'needs_review' then p_provider_refund_id is null
      else p_provider_refund_id collate "C" ~ '^rfnd_[A-Za-z0-9]{1,64}$' end) is not true
  then raise exception 'invalid_request'; end if;
  perform 1 from zooget_private.checkout_orders o
    join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
    where o.id = p_order_id and r.user_id = p_user_id and o.hub_slug = 'ramanathapuram-city-center'
      and o.status = 'cancelled' for update of o;
  if not found then raise exception 'order_not_found'; end if;

  select a.* into v_attempt from zooget_private.pilot_order_cancellations a where a.order_id = p_order_id for update;
  if not found or (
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
    values (v_attempt.attempt_id, p_user_id, p_status, v_refund_id, v_now);
  end if;

  return query select * from zooget_private.pilot_order_cancellation_payload(v_attempt, false);
end;
$$;

create function public.customer_pilot_orders_v1()
returns table (order_id uuid, reservation_id uuid, status text, subtotal_paise bigint, created_at timestamptz, items jsonb,
  delivery_address jsonb, can_cancel boolean, refund_status text, refund_amount_paise bigint, full_refund_amount_paise bigint)
language sql stable security definer set search_path = '' as $$
  select o.id, o.reservation_id, o.status, o.subtotal_paise, o.created_at, o.items,
    case when address.reservation_id is not null
      then jsonb_build_object('address_line', address.address_line, 'landmark', address.landmark) end,
    eligible.allowed, a.refund_status, a.amount_paise, case when eligible.allowed then b.amount_paise end
  from zooget_private.checkout_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  join zooget_private.pilot_order_cancellation_basis b on b.order_id = o.id
  left join zooget_private.checkout_delivery_addresses address on address.reservation_id = o.reservation_id
  left join zooget_private.pilot_order_cancellations a on a.order_id = o.id
  cross join lateral (select o.status = 'confirmed' and a.order_id is null and b.cancellation_policy_revision is not null
    and coalesce(b.capture_uncontested, false) and not exists (
      select 1 from zooget_private.order_inventory_lots t where t.order_id = o.id and t.picked_at is not null
    ) as allowed) eligible
  where zooget_private.production_pilot_is_designated() and r.user_id = auth.uid()
  order by o.created_at desc, o.id desc limit 25;
$$;

create function public.hub_pilot_cancellation_refunds_v1(p_hub_slug text)
returns table (order_id uuid, cancelled_at timestamptz, refund_status text, refund_amount_paise bigint, withheld_items jsonb)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not zooget_private.production_pilot_is_designated() then raise exception 'cancellation_disabled'; end if;
  if p_hub_slug is distinct from 'ramanathapuram-city-center' or public.admin_hub_access_v1(p_hub_slug) is not true then
    raise insufficient_privilege using message = 'forbidden';
  end if;
  return query select a.order_id, a.cancelled_at, a.refund_status, a.amount_paise,
    coalesce((
      select jsonb_agg(jsonb_build_object('product_id', s.product_id, 'quantity', s.quantity,
        'reason', s.outcome) order by s.product_id)
      from zooget_private.pilot_order_cancellation_stock s
      where s.order_id = a.order_id and s.outcome <> 'restored'
    ), '[]'::jsonb)
  from zooget_private.pilot_order_cancellations a
  join zooget_private.checkout_orders o on o.id = a.order_id and o.hub_slug = p_hub_slug
  order by a.cancelled_at desc, a.order_id desc limit 25;
end;
$$;

create or replace function public.customer_pilot_order_receipt_v1(p_order_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'order_id', o.order_id, 'created_at', o.created_at, 'status', o.status, 'kind', 'razorpay_live',
    'subtotal_paise', o.subtotal_paise, 'items', o.items, 'delivery_fee_paise', o.delivery_fee_paise,
    'included_tax_paise', o.included_tax_paise, 'additional_tax_paise', o.additional_tax_paise,
    'paid_total_paise', o.payable_paise, 'currency', o.currency,
    'processed_refund_paise', case when a.refund_status = 'processed' then a.amount_paise else 0 end,
    'pending_refund_paise', case when a.refund_status = 'pending' then a.amount_paise else 0 end,
    'failed_refund_paise', case when a.refund_status = 'failed' then a.amount_paise else 0 end,
    'tickets', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc, t.ticket_id desc), '[]'::jsonb)
      from zooget_private.order_support_ticket_summary t where t.order_id = o.order_id
    )
  )
  from zooget_private.pilot_receipt_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  left join zooget_private.pilot_order_cancellations a on a.order_id = o.order_id
  where o.order_id = p_order_id and r.user_id = auth.uid() and r.items = o.items;
$$;

revoke all on function zooget_private.reject_pilot_cancellation_revision_edit(), zooget_private.pin_pilot_cancellation_policy(),
  zooget_private.bind_pilot_refund_identity(), zooget_private.restore_pilot_cancelled_stock(zooget_private.checkout_orders),
  zooget_private.pilot_order_cancellation_payload(zooget_private.pilot_order_cancellations, boolean)
  from public, anon, authenticated, service_role;
revoke all on function public.pilot_order_cancellation_v1(uuid,uuid,text),
  public.record_pilot_order_refund_v1(uuid,uuid,uuid,text,text,text,text,bigint,text,text),
  public.customer_pilot_orders_v1(), public.hub_pilot_cancellation_refunds_v1(text)
  from public, anon, authenticated, service_role;
grant execute on function public.pilot_order_cancellation_v1(uuid,uuid,text),
  public.record_pilot_order_refund_v1(uuid,uuid,uuid,text,text,text,text,bigint,text,text) to service_role;
grant execute on function public.customer_pilot_orders_v1(), public.hub_pilot_cancellation_refunds_v1(text) to authenticated;

-- Preserve separate provenance for a returned late capture and a cancelled paid order.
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
        and (a.capture_case_id, a.provider_order_id, a.amount_paise, a.currency) =
          (p.capture_case_id, p.provider_order_id, p.amount_paise, p.currency), false)
    from refunds a
    left join payments p on p.case_id = a.case_id and p.provider_payment_id = a.provider_payment_id;
end;
$$;
