-- Fulfillment notices use recorded order facts and never infer a refund from a hold.
create function zooget_private.pilot_fulfillment_notice(p_order_id uuid, p_hub_slug text, p_status text)
returns text
language sql stable set search_path = '' as $$
  select case
    when p_status = 'cancelled' then null
    when exists (
      select 1 from zooget_private.order_inventory_lots t
      join zooget_private.inventory_lots l using (lot_id, product_id)
      join zooget_private.product_recalls r using (lot_id)
      where t.order_id = p_order_id and l.hub_slug = p_hub_slug
    ) then case when p_status = 'delivered' then 'recall_notice' else 'recall_hold' end
    when p_status = 'picking' and exists (
      select 1 from zooget_private.stock_discrepancies d
      where d.order_id = p_order_id and d.resolved_at is null
    ) then 'stock_review'
  end;
$$;

revoke all on function zooget_private.pilot_fulfillment_notice(uuid,text,text)
  from public, anon, authenticated, service_role;

create or replace function public.customer_pilot_order_receipt_v1(p_order_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'order_id', o.order_id, 'created_at', o.created_at, 'status', o.status, 'kind', 'razorpay_live',
    'subtotal_paise', o.subtotal_paise, 'items', o.items, 'delivery_fee_paise', o.delivery_fee_paise,
    'included_tax_paise', o.included_tax_paise, 'additional_tax_paise', o.additional_tax_paise,
    'paid_total_paise', o.payable_paise, 'currency', o.currency,
    'processed_refund_paise', refunds.processed + case when a.refund_status = 'processed' then a.amount_paise else 0 end,
    'pending_refund_paise', refunds.pending + case when a.refund_status = 'pending' then a.amount_paise else 0 end,
    'failed_refund_paise', least(o.payable_paise,
      refunds.failed + case when a.refund_status = 'failed' then a.amount_paise else 0 end),
    'tickets', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc, t.ticket_id desc), '[]'::jsonb)
      from zooget_private.order_support_ticket_summary t where t.order_id = o.order_id
    )
  ) || jsonb_strip_nulls(jsonb_build_object(
    'fulfillment_notice', zooget_private.pilot_fulfillment_notice(o.order_id, o.hub_slug, o.status),
    'review_refund_paise', nullif(
      refunds.needs_review + case when a.refund_status = 'needs_review' then a.amount_paise else 0 end, 0),
    'item_refunds', (
      select jsonb_agg(f.value - 'request_id' order by f.position)
      from jsonb_array_elements(zooget_private.pilot_item_refund_receipt_rows(o.order_id))
        with ordinality as f(value, position)
    )
  ))
  from zooget_private.pilot_receipt_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
  left join zooget_private.pilot_order_cancellations a on a.order_id = o.order_id
  cross join lateral (
    select coalesce(sum(f.amount_paise) filter (where f.refund_status = 'processed'), 0) as processed,
      coalesce(sum(f.amount_paise) filter (where f.refund_status = 'pending'), 0) as pending,
      coalesce(sum(f.amount_paise) filter (where f.refund_status = 'failed'), 0) as failed,
      coalesce(sum(f.amount_paise) filter (where f.refund_status = 'needs_review'), 0) as needs_review
    from zooget_private.pilot_item_refunds f where f.order_id = o.order_id
  ) refunds
  where zooget_private.production_pilot_is_designated()
    and o.order_id = p_order_id and r.user_id = auth.uid() and r.items = o.items;
$$;

create or replace function public.get_order_delivery_pin_v1(p_order_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select c.pin
  from zooget_private.order_delivery_challenges c
  join zooget_private.checkout_orders o on o.id = c.order_id
  join zooget_private.checkout_reservations r on r.id = o.reservation_id
  where c.order_id = p_order_id and o.status = 'out_for_delivery' and r.user_id = auth.uid()
    and (
      not zooget_private.production_pilot_is_designated()
      or not zooget_private.pilot_fulfillment_order_is_eligible(o.id)
      or zooget_private.pilot_fulfillment_notice(o.id, o.hub_slug, o.status) is distinct from 'recall_hold'
    );
$$;
