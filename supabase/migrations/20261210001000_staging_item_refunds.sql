create table zooget_private.checkout_order_item_refunds (
  refund_id uuid primary key default gen_random_uuid(),
  order_id uuid not null references zooget_private.checkout_orders (id),
  request_id uuid not null,
  actor_id uuid not null,
  product_id uuid not null,
  quantity integer not null check (quantity > 0),
  reason text not null check (reason in ('missing', 'damaged')),
  status text not null default 'pending' check (status in ('pending', 'processed', 'failed')),
  amount_paise bigint not null check (amount_paise >= 100),
  provider_payment_id text not null references zooget_private.checkout_captures (provider_payment_id),
  provider_refund_id text unique check (provider_refund_id ~ '^rfnd_[A-Za-z0-9]{1,64}$'),
  refund_receipt text generated always as ('ZG-I-' || replace(refund_id::text, '-', '')) stored,
  created_at timestamptz not null default clock_timestamp(),
  unique (order_id, request_id),
  check (status = 'pending' or provider_refund_id is not null)
);

create unique index checkout_order_item_refunds_one_pending
  on zooget_private.checkout_order_item_refunds (order_id) where status = 'pending';

alter table zooget_private.checkout_order_item_refunds enable row level security;
revoke all on zooget_private.checkout_order_item_refunds from public, anon, authenticated, service_role;

create function public.staging_hub_item_refund_v1(
  p_actor_id uuid, p_order_id uuid, p_request_id uuid, p_product_id uuid, p_quantity integer, p_reason text
)
returns table (
  refund_id uuid, order_id uuid, request_id uuid, product_id uuid, quantity integer, reason text, status text,
  amount_paise bigint, provider_payment_id text, provider_refund_id text, refund_receipt text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub_slug constant text := 'ramanathapuram-city-center';
  v_read_only boolean := p_product_id is null and p_quantity is null and p_reason is null;
  v_order zooget_private.checkout_orders%rowtype;
  v_refund zooget_private.checkout_order_item_refunds%rowtype;
  v_capture record;
  v_ordered_quantity integer;
  v_unit_price bigint;
  v_amount bigint;
  v_claimed_quantity bigint;
  v_claimed_amount numeric;
begin
  if p_actor_id is null or p_order_id is null or p_request_id is null
    or (not v_read_only and (p_product_id is null or (p_quantity > 0) is not true
      or (p_reason in ('missing', 'damaged')) is not true)) then
    raise exception 'invalid_request';
  end if;

  -- A fresh snapshot after the row lock is needed when a competing refund has just settled.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Item refunds require READ COMMITTED isolation';
  end if;

  perform 1 from zooget_private.hub_staff_memberships as m
  where m.hub_slug = v_hub_slug and m.user_id = p_actor_id and m.role = 'admin' and m.active for share;
  if not found then
    raise exception 'forbidden';
  end if;

  select o.* into v_order from zooget_private.checkout_orders as o
  where o.id = p_order_id and o.hub_slug = v_hub_slug and o.status = 'delivered'
  for update;
  if not found then
    raise exception 'not_refundable';
  end if;

  select r.* into v_refund from zooget_private.checkout_order_item_refunds as r
  where r.order_id = p_order_id and r.request_id = p_request_id;
  if found then
    if not v_read_only and (v_refund.product_id is distinct from p_product_id
      or v_refund.quantity is distinct from p_quantity or v_refund.reason is distinct from p_reason) then
      raise exception 'request_conflict';
    end if;
  else
    if v_read_only then
      raise exception 'refund_not_found';
    end if;

    select m.* into v_capture
    from zooget_private.staging_order_cancel_method(v_order.reservation_id, v_order.subtotal_paise) as m
    where not m.is_simulated;
    if not found then
      raise exception 'not_refundable';
    end if;

    if exists (
      select 1 from zooget_private.checkout_order_item_refunds as r
      where r.order_id = p_order_id and r.status = 'pending'
    ) then
      raise exception 'refund_in_progress';
    end if;

    select i.quantity, i.unit_price_paise into v_ordered_quantity, v_unit_price
    from jsonb_to_recordset(v_order.items) as i(product_id uuid, quantity integer, unit_price_paise bigint)
    where i.product_id = p_product_id;
    if not found then
      raise exception 'refund_quantity_exceeded';
    end if;

    select coalesce(sum(r.quantity) filter (where r.product_id = p_product_id), 0),
      coalesce(sum(r.amount_paise), 0)
    into v_claimed_quantity, v_claimed_amount
    from zooget_private.checkout_order_item_refunds as r
    where r.order_id = p_order_id and r.status <> 'failed';
    if p_quantity > v_ordered_quantity - v_claimed_quantity then
      raise exception 'refund_quantity_exceeded';
    end if;

    v_amount := p_quantity * v_unit_price;
    if v_amount < 100 then
      raise exception 'refund_amount_too_small';
    end if;
    if v_amount >= v_order.subtotal_paise or v_claimed_amount + v_amount > v_capture.refund_amount_paise then
      raise exception 'refund_amount_exceeded';
    end if;

    insert into zooget_private.checkout_order_item_refunds (
      order_id, request_id, actor_id, product_id, quantity, reason, amount_paise, provider_payment_id
    ) values (
      p_order_id, p_request_id, p_actor_id, p_product_id, p_quantity, p_reason, v_amount, v_capture.provider_payment_id
    ) returning * into v_refund;
  end if;

  return query select v_refund.refund_id, v_refund.order_id, v_refund.request_id, v_refund.product_id,
    v_refund.quantity, v_refund.reason, v_refund.status, v_refund.amount_paise, v_refund.provider_payment_id,
    v_refund.provider_refund_id, v_refund.refund_receipt;
end;
$$;

create function public.record_staging_item_refund_v1(
  p_refund_id uuid, p_provider_payment_id text, p_provider_refund_id text, p_amount_paise bigint, p_status text
)
returns table (
  refund_id uuid, order_id uuid, request_id uuid, product_id uuid, quantity integer, reason text, status text,
  amount_paise bigint, provider_payment_id text, provider_refund_id text, refund_receipt text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_refund zooget_private.checkout_order_item_refunds%rowtype;
begin
  if (p_status in ('pending', 'processed', 'failed')) is not true
    or (p_provider_refund_id ~ '^rfnd_[A-Za-z0-9]{1,64}$') is not true then
    raise exception 'refund_mismatch';
  end if;

  -- Use the same lock order as the claim so a new claim sees an updated budget.
  perform 1 from zooget_private.checkout_orders as o
  join zooget_private.checkout_order_item_refunds as r on r.order_id = o.id
  where r.refund_id = p_refund_id for update of o;

  select r.* into v_refund from zooget_private.checkout_order_item_refunds as r
  where r.refund_id = p_refund_id for update;
  if not found or v_refund.provider_payment_id is distinct from p_provider_payment_id
    or v_refund.amount_paise is distinct from p_amount_paise
    or (v_refund.provider_refund_id is not null and v_refund.provider_refund_id <> p_provider_refund_id) then
    raise exception 'refund_mismatch';
  end if;

  if v_refund.status = 'pending' then
    update zooget_private.checkout_order_item_refunds as r
    set status = p_status, provider_refund_id = p_provider_refund_id
    where r.refund_id = p_refund_id returning r.* into v_refund;
  end if;

  return query select v_refund.refund_id, v_refund.order_id, v_refund.request_id, v_refund.product_id,
    v_refund.quantity, v_refund.reason, v_refund.status, v_refund.amount_paise, v_refund.provider_payment_id,
    v_refund.provider_refund_id, v_refund.refund_receipt;
end;
$$;

create function public.hub_item_refund_orders_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_hub_slug is distinct from 'ramanathapuram-city-center' or not public.admin_hub_access_v1(p_hub_slug) then
    raise exception 'forbidden';
  end if;

  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'order_id', o.id, 'created_at', o.created_at, 'subtotal_paise', o.subtotal_paise, 'items', o.items,
      'item_refunds', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'refund_id', r.refund_id, 'request_id', r.request_id, 'product_id', r.product_id,
          'quantity', r.quantity, 'reason', r.reason, 'status', r.status, 'amount_paise', r.amount_paise
        ) order by r.created_at, r.refund_id), '[]'::jsonb)
        from zooget_private.checkout_order_item_refunds as r where r.order_id = o.id
      )
    ) order by o.created_at desc, o.id desc), '[]'::jsonb)
    from (
      select o.id, o.created_at, o.subtotal_paise, o.items
      from zooget_private.checkout_orders as o
      where o.hub_slug = p_hub_slug and o.status = 'delivered'
        and exists (
          select 1 from zooget_private.staging_order_cancel_method(o.reservation_id, o.subtotal_paise) as m
          where not m.is_simulated
        )
      order by o.created_at desc, o.id desc
      limit 25
    ) as o
  );
end;
$$;

create function public.customer_orders_v5()
returns table (
  order_id uuid, reservation_id uuid, status text, subtotal_paise bigint, created_at timestamptz, items jsonb,
  delivery_address jsonb, can_cancel boolean, refund_status text, refund_amount_paise bigint, item_refunds jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  select o.*, (
    select coalesce(jsonb_agg(jsonb_build_object(
      'refund_id', r.refund_id, 'product_id', r.product_id, 'quantity', r.quantity,
      'status', r.status, 'amount_paise', r.amount_paise
    ) order by r.created_at, r.refund_id), '[]'::jsonb)
    from zooget_private.checkout_order_item_refunds as r where r.order_id = o.order_id
  )
  from public.customer_orders_v4() as o
  order by o.created_at desc, o.order_id desc;
$$;

revoke all on function public.staging_hub_item_refund_v1(uuid, uuid, uuid, uuid, integer, text),
  public.record_staging_item_refund_v1(uuid, text, text, bigint, text),
  public.hub_item_refund_orders_v1(text), public.customer_orders_v5()
  from public, anon, authenticated, service_role;
grant execute on function public.staging_hub_item_refund_v1(uuid, uuid, uuid, uuid, integer, text),
  public.record_staging_item_refund_v1(uuid, text, text, bigint, text) to service_role;
grant execute on function public.hub_item_refund_orders_v1(text),
  public.customer_orders_v5() to authenticated;
