create table zooget_private.order_support_tickets (
  ticket_id uuid primary key default gen_random_uuid(),
  order_id uuid not null references zooget_private.checkout_orders (id),
  request_id uuid not null,
  category text not null check (category in ('missing_or_damaged', 'delivery', 'payment', 'other')),
  created_at timestamptz not null default clock_timestamp(),
  resolved_at timestamptz,
  resolved_by uuid,
  unique (order_id, request_id),
  check ((resolved_at is null and resolved_by is null)
    or (resolved_at is not null and resolved_by is not null and resolved_at >= created_at))
);

create unique index order_support_open_category_idx
  on zooget_private.order_support_tickets (order_id, category) where resolved_at is null;

alter table zooget_private.order_support_tickets enable row level security;
revoke all on zooget_private.order_support_tickets from public, anon, authenticated, service_role;

-- An accepted order remains tied to its original confirmed capture after cancellation or other refunds.
create view zooget_private.staging_receipt_orders as
  select o.id as order_id, o.reservation_id, o.hub_slug, o.created_at, o.status, c.kind,
    o.subtotal_paise, o.items, c.case_id, c.provider_payment_id
  from zooget_private.checkout_orders o
  join zooget_private.reconciliation_captures c
    on c.reservation_id = o.reservation_id and c.hub_slug = o.hub_slug
  where o.hub_slug = 'ramanathapuram-city-center' and c.disposition = 'confirmed'
    and c.amount_paise = o.subtotal_paise and c.amount_paise = c.payment_amount_paise
    and c.currency = 'INR' and c.currency = c.payment_currency;

create view zooget_private.order_support_ticket_summary as
  select t.ticket_id, t.order_id, t.category,
    case when t.resolved_at is null then 'open' else 'resolved' end as status,
    t.created_at, t.resolved_at
  from zooget_private.order_support_tickets t;

revoke all on zooget_private.staging_receipt_orders, zooget_private.order_support_ticket_summary
  from public, anon, authenticated, service_role;

create function public.customer_order_receipt_v1(p_order_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'order_id', o.order_id, 'created_at', o.created_at, 'status', o.status, 'kind', o.kind,
    'subtotal_paise', o.subtotal_paise, 'items', o.items,
    'processed_refund_paise', refunds.processed, 'pending_refund_paise', refunds.pending,
    'failed_refund_paise', refunds.failed,
    'tickets', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc, t.ticket_id desc), '[]'::jsonb)
      from zooget_private.order_support_ticket_summary t where t.order_id = o.order_id
    )
  )
  from zooget_private.staging_receipt_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  cross join lateral (
    select coalesce(sum(refund.amount_paise) filter (where refund.status = 'processed'), 0) as processed,
      coalesce(sum(refund.amount_paise) filter (where refund.status = 'pending'), 0) as pending,
      coalesce(sum(refund.amount_paise) filter (where refund.status = 'failed'), 0) as failed
    from (
      select min(e.amount_paise) as amount_paise, min(e.status) as status
      from zooget_private.reconciliation_refunds(o.case_id, o.provider_payment_id, o.subtotal_paise) e
      left join zooget_private.checkout_order_cancellations cancellation on cancellation.provider_refund_id = e.refund_id
      left join zooget_private.checkout_order_item_refunds item on item.provider_refund_id = e.refund_id
      left join zooget_private.checkout_capture_refunds late on late.provider_refund_id = e.refund_id
      where o.kind = 'razorpay_test'
      group by coalesce('provider:' || e.refund_id, 'receipt:' || e.receipt)
      having min(e.amount_paise) = max(e.amount_paise) and min(e.status) = max(e.status)
        and not bool_or(
          (cancellation.provider_payment_id is not null and cancellation.provider_payment_id <> o.provider_payment_id)
          or (item.provider_payment_id is not null and item.provider_payment_id <> o.provider_payment_id)
          or (late.case_id is not null and late.case_id <> o.case_id)
        )
    ) refund
  ) refunds
  where o.order_id = p_order_id and r.user_id = auth.uid();
$$;

create function public.customer_open_order_support_v1(p_order_id uuid, p_category text, p_request_id uuid)
returns table (ticket_id uuid, order_id uuid, category text, status text, created_at timestamptz, resolved_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ticket zooget_private.order_support_tickets%rowtype;
  v_actor_id uuid := auth.uid();
begin
  if v_actor_id is null then
    raise exception 'forbidden';
  end if;
  if p_order_id is null or p_request_id is null
    or (p_category in ('missing_or_damaged', 'delivery', 'payment', 'other')) is not true then
    raise exception 'invalid_request';
  end if;

  -- Serialize opens for this order so request and category checks see prior writes.
  perform 1
  from zooget_private.checkout_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  where o.id = p_order_id and r.user_id = v_actor_id
    and exists (
      select 1 from zooget_private.staging_receipt_orders eligible where eligible.order_id = o.id
    )
  for no key update of o;
  if not found then
    raise exception 'forbidden';
  end if;

  select t.* into v_ticket from zooget_private.order_support_tickets t
  where t.order_id = p_order_id and t.request_id = p_request_id;
  if found then
    if v_ticket.category <> p_category then
      raise exception 'request_conflict';
    end if;
  else
    if exists (
      select 1 from zooget_private.order_support_tickets t
      where t.order_id = p_order_id and t.category = p_category and t.resolved_at is null
    ) then
      raise exception 'ticket_already_open';
    end if;
    insert into zooget_private.order_support_tickets (order_id, category, request_id)
    values (p_order_id, p_category, p_request_id) returning * into v_ticket;
  end if;

  return query select t.ticket_id, t.order_id, t.category, t.status, t.created_at, t.resolved_at
  from zooget_private.order_support_ticket_summary t where t.ticket_id = v_ticket.ticket_id;
end;
$$;

create function public.hub_order_support_v1(p_hub_slug text, p_offset integer default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue jsonb;
begin
  if public.admin_hub_access_v1(p_hub_slug) is not true then
    raise exception 'forbidden';
  end if;
  if (p_offset >= 0) is not true then
    raise exception 'invalid_request';
  end if;

  with tickets as (
    select t.ticket_id, t.order_id, t.category, t.status, t.created_at, t.resolved_at
    from zooget_private.order_support_ticket_summary t
    join zooget_private.checkout_orders o on o.id = t.order_id and o.hub_slug = p_hub_slug
  ), page as (
    select t.* from tickets t
    order by (t.resolved_at is null) desc, t.created_at desc, t.ticket_id desc
    offset p_offset limit 25
  )
  select jsonb_build_object(
    'tickets', (
      select coalesce(jsonb_agg(to_jsonb(p)
        order by (p.resolved_at is null) desc, p.created_at desc, p.ticket_id desc), '[]'::jsonb) from page p
    ),
    'total_count', (select count(*) from tickets)
  ) into v_queue;
  return v_queue;
end;
$$;

create function public.resolve_order_support_v1(p_ticket_id uuid)
returns table (ticket_id uuid, order_id uuid, category text, status text, created_at timestamptz, resolved_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
begin
  perform zooget_private.lock_admin_membership(v_hub);
  if p_ticket_id is null then
    raise exception 'invalid_request';
  end if;

  update zooget_private.order_support_tickets t
  set resolved_at = clock_timestamp(), resolved_by = auth.uid()
  from zooget_private.checkout_orders o
  where t.ticket_id = p_ticket_id and t.resolved_at is null
    and o.id = t.order_id and o.hub_slug = v_hub;

  return query select t.ticket_id, t.order_id, t.category, t.status, t.created_at, t.resolved_at
  from zooget_private.order_support_ticket_summary t
  join zooget_private.checkout_orders o on o.id = t.order_id and o.hub_slug = v_hub
  where t.ticket_id = p_ticket_id;
  if not found then
    raise exception 'forbidden';
  end if;
end;
$$;

revoke all on function public.customer_order_receipt_v1(uuid),
  public.customer_open_order_support_v1(uuid, text, uuid), public.hub_order_support_v1(text, integer),
  public.resolve_order_support_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.customer_order_receipt_v1(uuid),
  public.customer_open_order_support_v1(uuid, text, uuid), public.hub_order_support_v1(text, integer),
  public.resolve_order_support_v1(uuid) to authenticated;
