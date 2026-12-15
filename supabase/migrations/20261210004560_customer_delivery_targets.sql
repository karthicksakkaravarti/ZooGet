-- Show one customer's existing operational target, never a route prediction or a
-- new deadline. Missing, held, stale or contradictory evidence has no target.
create function public.customer_delivery_target_v1(p_order_id uuid)
returns jsonb
language plpgsql
stable
strict
security definer
set search_path = ''
set timezone = 'UTC'
as $$
declare
  v_now constant timestamptz := statement_timestamp();
  v_owner constant uuid := auth.uid();
  v_order zooget_private.checkout_orders%rowtype;
  v_mode text;
  v_target timestamptz;
begin
  -- A signed token can outlive its session. A missing session and a foreign
  -- order must reveal as little as an unknown order.
  if v_owner is null or not exists (
    select 1 from auth.sessions s
    join auth.users u on u.id = s.user_id
    where s.user_id = v_owner and s.id::text = auth.jwt()->>'session_id'
      and s.created_at <= v_now and (s.not_after is null or s.not_after > v_now)
      and u.deleted_at is null and not u.is_anonymous
      and (u.banned_until is null or u.banned_until <= v_now)
  ) then return null; end if;

  select o.* into v_order
  from zooget_private.checkout_orders o
  join zooget_private.checkout_reservations r on r.id = o.reservation_id and r.hub_slug = o.hub_slug
    and r.user_id = v_owner and r.items = o.items and r.subtotal_paise = o.subtotal_paise
  join zooget_private.checkout_payments p on p.reservation_id = r.id and p.hub_slug = r.hub_slug
  where o.id = p_order_id and o.hub_slug = 'ramanathapuram-city-center'
    and o.status in ('confirmed', 'picking', 'packed', 'out_for_delivery')
    and isfinite(o.created_at) and o.created_at <= v_now
    and r.created_at <= p.created_at and p.created_at <= o.created_at
    and r.released_at = o.created_at and o.created_at < r.expires_at
    and (o.fulfillment_updated_at between o.created_at and v_now
      or (o.status = 'confirmed' and o.fulfillment_updated_at is null));

  if not found then return null; end if;

  -- The same trace and stock gates apply to both rails, even when the current
  -- catalog now uses a different lot. Intake pauses do not stop accepted orders.
  if zooget_private.order_lot_date_held(v_order.id, v_order.hub_slug, v_now)
    or exists (
      select 1 from zooget_private.order_inventory_lots t
      join zooget_private.product_recalls r using (lot_id) where t.order_id = v_order.id
    ) or exists (
      select 1 from zooget_private.stock_discrepancies d
      where d.order_id = v_order.id and d.resolved_at is null
    ) or exists (
      select 1 from zooget_private.order_fulfillment_requests f
      where f.order_id = v_order.id and f.action = 'deliver'
        and f.result_status = 'delivered' and f.error_code is null
    ) or exists (
      select 1 from zooget_private.checkout_order_cancellations a where a.order_id = v_order.id
    ) or exists (
      select 1 from zooget_private.pilot_order_cancellations a where a.order_id = v_order.id
    )
  then return null; end if;

  if zooget_private.production_pilot_is_designated() then
    -- Match the scorecard's earliest verified receipt and its accepted quote.
    -- A later contradiction invalidates the target but never erases the order.
    select 'razorpay_live', c.verified_at + interval '20 minutes' into v_mode, v_target
    from zooget_private.pilot_order_cancellation_basis b
    join zooget_private.pilot_operations_capture_evidence c
      on c.reservation_id = b.reservation_id and c.capture_case_id = b.capture_case_id
    left join zooget_private.pilot_razorpay_capture_receipts i
      on i.provider_payment_id = c.provider_payment_id
    where b.order_id = v_order.id and zooget_private.pilot_safety_capture_uncontested(b)
      and c.disposition = 'confirmed' and c.verified_at <= v_order.created_at
      and c.received_at <= v_order.created_at
      and (i.provider_payment_id is null or (
        i.received_at <= v_now and (i.state = 'unmatched' or i.finalized_at between i.received_at and v_now)
      ));
  else
    -- Recheck the frozen staging snapshot against the current binding. A
    -- mismatched or pending webhook must not silently fall back to capture time.
    select d.mode, d.deadline_at into v_mode, v_target
    from zooget_private.staging_delivery_deadlines d
    join zooget_private.staging_delivery_deadline_candidates e
      on e.order_id = d.order_id and e.mode = d.mode and e.started_at = d.started_at
      and e.receipt_source = d.receipt_source
    join zooget_private.staging_receipt_orders a on a.order_id = d.order_id and a.kind = d.mode
    join zooget_private.checkout_payments p on p.reservation_id = a.reservation_id and p.pilot_quote_id is null
    left join zooget_private.staging_razorpay_webhook_inbox i on i.provider_payment_id = a.provider_payment_id
    where d.order_id = v_order.id
      and not exists (select 1 from zooget_private.checkout_capture_refunds f where f.case_id = a.case_id)
      and not exists (select 1 from zooget_private.checkout_order_item_refunds f where f.order_id = a.order_id)
      and (i.provider_payment_id is null or (
        i.state = 'acknowledged' and i.reservation_id = p.reservation_id and i.hub_slug = p.hub_slug
        and i.provider_order_id = p.provider_order_id and i.amount_paise = p.amount_paise and i.currency = p.currency
        and i.received_at >= p.created_at and i.finalized_at between i.received_at and v_now
      ));
  end if;

  if v_target is null or not isfinite(v_target) or v_target > v_now + interval '20 minutes' then
    return null;
  end if;
  return jsonb_build_object(
    'order_id', v_order.id, 'status', v_order.status, 'mode', v_mode,
    'observed_at', v_now, 'target_at', v_target
  );
end;
$$;

revoke all on function public.customer_delivery_target_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.customer_delivery_target_v1(uuid) to authenticated;
