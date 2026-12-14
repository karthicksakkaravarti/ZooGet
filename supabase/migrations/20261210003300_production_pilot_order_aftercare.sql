-- The accepted quote and original confirmed capture govern the receipt. Intake,
-- invite state and later webhook conflicts do not change the completed order.
create view zooget_private.pilot_receipt_orders as
  select o.id as order_id, o.reservation_id, o.hub_slug, o.created_at, o.status, o.subtotal_paise, o.items,
    q.delivery_fee_paise, q.included_tax_paise, q.additional_tax_paise, q.payable_paise, c.currency
  from zooget_private.checkout_orders o
  join zooget_private.pilot_payment_capture_evidence c on c.reservation_id = o.reservation_id
  join zooget_private.checkout_payments p on p.reservation_id = o.reservation_id and p.hub_slug = o.hub_slug
  join zooget_private.pilot_checkout_quotes q on q.quote_id = p.pilot_quote_id and q.reservation_id = o.reservation_id
  where o.hub_slug = 'ramanathapuram-city-center' and c.disposition = 'confirmed'
    and q.accepted_at <= o.created_at and q.merchandise_paise = o.subtotal_paise
    and (
      select jsonb_agg(line.value - 'included_tax_paise' - 'additional_tax_paise' order by line.value->>'product_id')
      from jsonb_array_elements(q.items) line
    ) = (
      select jsonb_agg(jsonb_build_object('product_id', line.value->'product_id',
        'quantity', line.value->'quantity', 'unit_price_paise', line.value->'unit_price_paise')
        order by line.value->>'product_id')
      from jsonb_array_elements(o.items) line
    );

create function public.customer_pilot_order_receipt_v1(p_order_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'order_id', o.order_id, 'created_at', o.created_at, 'status', o.status, 'kind', 'razorpay_live',
    'subtotal_paise', o.subtotal_paise, 'items', o.items, 'delivery_fee_paise', o.delivery_fee_paise,
    'included_tax_paise', o.included_tax_paise, 'additional_tax_paise', o.additional_tax_paise,
    'paid_total_paise', o.payable_paise, 'currency', o.currency,
    -- A refund of a late or duplicate capture is not a refund of this order.
    'processed_refund_paise', 0, 'pending_refund_paise', 0, 'failed_refund_paise', 0,
    'tickets', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc, t.ticket_id desc), '[]'::jsonb)
      from zooget_private.order_support_ticket_summary t where t.order_id = o.order_id
    )
  )
  from zooget_private.pilot_receipt_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  where o.order_id = p_order_id and r.user_id = auth.uid() and r.items = o.items;
$$;

-- Keep one order lock, request ID and open-category rule across both environments.
create function zooget_private.open_order_support(
  p_order_id uuid, p_category text, p_request_id uuid, p_pilot boolean
)
returns setof zooget_private.order_support_ticket_summary
language plpgsql
set search_path = ''
as $$
declare
  v_ticket zooget_private.order_support_tickets%rowtype;
  v_actor_id uuid := auth.uid();
begin
  if v_actor_id is null then
    raise exception 'forbidden';
  end if;
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'aftercare_disabled';
  end if;
  if p_order_id is null or p_request_id is null
    or (p_category in ('missing_or_damaged', 'delivery', 'payment', 'other')) is not true then
    raise exception 'invalid_request';
  end if;

  perform 1
  from zooget_private.checkout_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  where o.id = p_order_id and r.user_id = v_actor_id
    and case when p_pilot then r.items = o.items and exists (
      select 1 from zooget_private.pilot_receipt_orders eligible where eligible.order_id = o.id
    ) else exists (
      select 1 from zooget_private.staging_receipt_orders eligible where eligible.order_id = o.id
    ) end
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

  return query select t.* from zooget_private.order_support_ticket_summary t where t.ticket_id = v_ticket.ticket_id;
end;
$$;

create function zooget_private.hub_order_support(p_hub_slug text, p_offset integer, p_pilot boolean)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  if public.admin_hub_access_v1(p_hub_slug) is not true then
    raise exception 'forbidden';
  end if;
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'aftercare_disabled';
  end if;
  if (p_offset >= 0) is not true then
    raise exception 'invalid_request';
  end if;

  return (
    with tickets as (
      select t.*
      from zooget_private.order_support_ticket_summary t
      join zooget_private.checkout_orders o on o.id = t.order_id and o.hub_slug = p_hub_slug
      where not p_pilot or exists (
        select 1 from zooget_private.pilot_receipt_orders eligible where eligible.order_id = o.id
      )
    ), page as (
      select t.* from tickets t
      order by (t.resolved_at is null) desc, t.created_at desc, t.ticket_id desc
      offset p_offset limit 25
    )
    select jsonb_build_object(
      'tickets', (
        select coalesce(jsonb_agg(to_jsonb(p) order by (p.resolved_at is null) desc, p.created_at desc, p.ticket_id desc),
          '[]'::jsonb)
        from page p
      ),
      'total_count', (select count(*) from tickets)
    )
  );
end;
$$;

create function zooget_private.resolve_order_support(p_ticket_id uuid, p_pilot boolean)
returns setof zooget_private.order_support_ticket_summary
language plpgsql
set search_path = ''
as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
begin
  perform zooget_private.lock_admin_membership(v_hub);
  if p_pilot is distinct from zooget_private.production_pilot_is_designated() then
    raise exception 'aftercare_disabled';
  end if;
  if p_ticket_id is null then
    raise exception 'invalid_request';
  end if;

  perform 1 from zooget_private.order_support_tickets t
  join zooget_private.checkout_orders o on o.id = t.order_id and o.hub_slug = v_hub
  where t.ticket_id = p_ticket_id and (not p_pilot or exists (
    select 1 from zooget_private.pilot_receipt_orders eligible where eligible.order_id = o.id
  ))
  for update of t;
  if not found then
    raise exception 'forbidden';
  end if;

  update zooget_private.order_support_tickets t
  set resolved_at = clock_timestamp(), resolved_by = auth.uid()
  where t.ticket_id = p_ticket_id and t.resolved_at is null;

  return query select t.* from zooget_private.order_support_ticket_summary t where t.ticket_id = p_ticket_id;
end;
$$;

create or replace function public.customer_open_order_support_v1(p_order_id uuid, p_category text, p_request_id uuid)
returns table (ticket_id uuid, order_id uuid, category text, status text, created_at timestamptz, resolved_at timestamptz)
language sql
security definer
set search_path = ''
as $$
  select * from zooget_private.open_order_support(p_order_id, p_category, p_request_id, false);
$$;

create function public.customer_open_pilot_order_support_v1(p_order_id uuid, p_category text, p_request_id uuid)
returns table (ticket_id uuid, order_id uuid, category text, status text, created_at timestamptz, resolved_at timestamptz)
language sql
security definer
set search_path = ''
as $$
  select * from zooget_private.open_order_support(p_order_id, p_category, p_request_id, true);
$$;

create or replace function public.hub_order_support_v1(p_hub_slug text, p_offset integer default 0)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select zooget_private.hub_order_support(p_hub_slug, p_offset, false);
$$;

create function public.hub_pilot_order_support_v1(p_hub_slug text, p_offset integer default 0)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select zooget_private.hub_order_support(p_hub_slug, p_offset, true);
$$;

create or replace function public.resolve_order_support_v1(p_ticket_id uuid)
returns table (ticket_id uuid, order_id uuid, category text, status text, created_at timestamptz, resolved_at timestamptz)
language sql
security definer
set search_path = ''
as $$
  select * from zooget_private.resolve_order_support(p_ticket_id, false);
$$;

create function public.resolve_pilot_order_support_v1(p_ticket_id uuid)
returns table (ticket_id uuid, order_id uuid, category text, status text, created_at timestamptz, resolved_at timestamptz)
language sql
security definer
set search_path = ''
as $$
  select * from zooget_private.resolve_order_support(p_ticket_id, true);
$$;

revoke all on zooget_private.pilot_receipt_orders from public, anon, authenticated, service_role;
revoke all on function zooget_private.open_order_support(uuid, text, uuid, boolean),
  zooget_private.hub_order_support(text, integer, boolean), zooget_private.resolve_order_support(uuid, boolean)
  from public, anon, authenticated, service_role;
revoke all on function public.customer_pilot_order_receipt_v1(uuid),
  public.customer_open_pilot_order_support_v1(uuid, text, uuid), public.hub_pilot_order_support_v1(text, integer),
  public.resolve_pilot_order_support_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.customer_pilot_order_receipt_v1(uuid),
  public.customer_open_pilot_order_support_v1(uuid, text, uuid), public.hub_pilot_order_support_v1(text, integer),
  public.resolve_pilot_order_support_v1(uuid) to authenticated;
