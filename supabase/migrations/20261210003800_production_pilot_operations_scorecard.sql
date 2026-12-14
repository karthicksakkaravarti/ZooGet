-- Use the earliest exact verified receipt. A contradictory signed receipt must
-- be investigated even when the canonical capture already created an order.
create view zooget_private.pilot_operations_capture_evidence as
  select c.*, case when isfinite(c.received_at) and q.accepted_at <= p.created_at and p.created_at <= c.received_at
    and not exists (
      select 1 from zooget_private.pilot_razorpay_capture_receipt_conflicts f
      where f.provider_payment_id = c.provider_payment_id
    ) and (r.provider_payment_id is null or (
      isfinite(r.received_at) and r.received_at >= p.created_at
      and (r.provider_order_id, r.amount_paise, r.currency) = (c.provider_order_id, c.amount_paise, c.currency)
      and ((r.state = 'unmatched' and r.reservation_id is null) or (
        r.reservation_id = c.reservation_id
        and r.state = case when c.disposition = 'confirmed' then 'acknowledged' else 'refund_required' end
      ))
    )) then least(c.received_at, r.received_at)
  end as verified_at
  from zooget_private.pilot_payment_capture_evidence c
  join zooget_private.checkout_payments p using (reservation_id)
  join zooget_private.pilot_checkout_quotes q on q.quote_id = p.pilot_quote_id and q.reservation_id = c.reservation_id
  left join zooget_private.pilot_razorpay_capture_receipts r on r.provider_payment_id = c.provider_payment_id;

create function public.get_pilot_operations_scorecard(p_start_date date, p_end_date date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
  v_zone constant text := 'Asia/Kolkata';
  v_observed_at constant timestamptz := statement_timestamp();
  v_today constant date := (v_observed_at at time zone v_zone)::date;
  v_from timestamptz;
  v_to timestamptz;
begin
  if public.admin_hub_access_v1(v_hub) is not true then
    raise insufficient_privilege using message = 'forbidden';
  end if;
  if not zooget_private.production_pilot_is_designated() then
    raise exception 'pilot_scorecard_disabled';
  end if;
  if p_start_date is null or p_end_date is null or not isfinite(p_start_date) or not isfinite(p_end_date)
    or p_start_date < date '0001-01-01' or p_end_date > least(v_today, date '9999-12-31')
    or p_start_date > p_end_date then
    raise exception 'invalid_request';
  end if;
  if p_end_date - p_start_date > 30 then
    raise exception 'invalid_request';
  end if;
  v_from := p_start_date::timestamp at time zone v_zone;
  v_to := (p_end_date + 1)::timestamp at time zone v_zone;

  return (
    with approval as (
      select h.enabled as hub_enabled, h.checkout_enabled, coalesce(p.intake_enabled, false) as intake_enabled,
        coalesce(z.enabled, false) as zone_enabled, p.zone_revision as approved_zone_revision,
        z.admin_revision as current_zone_revision, coalesce(s.enforcement_enabled, false) as schedule_enforced,
        p.window_revision as approved_window_revision, s.revision as current_window_revision,
        h.enabled and h.checkout_enabled and zooget_private.production_pilot_intake_ready(v_hub) as ready
      from zooget_private.hubs h
      left join zooget_private.pilot_checkout_policy p on p.hub_slug = h.slug
      left join zooget_private.service_zones z on z.hub_slug = h.slug and z.id = p.zone_id
      left join zooget_private.staging_checkout_window_policies s on s.hub_slug = h.slug
      where h.slug = v_hub
    ), capacity as (
      -- This snapshot excludes expired holds. The allocator can also retain
      -- expired holds locked by a capture until the capture finishes.
      select w.window_id, w.starts_at, w.ends_at, w.order_limit,
        l.accepted_count as accepted, l.held_count as held,
        greatest(w.order_limit - l.accepted_count - l.held_count, 0) as remaining
      from zooget_private.staging_checkout_windows w
      cross join lateral zooget_private.staging_checkout_window_load(w.window_id, v_observed_at) l
      where w.hub_slug = v_hub and w.cancelled_at is null and w.starts_at <= v_observed_at and v_observed_at < w.ends_at
    ), order_evidence as materialized (
      select o.id as order_id, o.status, o.created_at, a.items,
        a.order_id is not null as accepted,
        case when c.verified_at <= o.created_at and c.received_at <= o.created_at
          then c.verified_at + interval '20 minutes' end as deadline,
        handoff.success_count, handoff.valid, handoff.delivered_at
      from zooget_private.checkout_orders o
      join zooget_private.checkout_payments p on p.reservation_id = o.reservation_id and p.hub_slug = o.hub_slug
        and p.pilot_quote_id is not null and not p.razorpay_test
      left join zooget_private.pilot_receipt_orders a on a.order_id = o.id
      left join zooget_private.pilot_operations_capture_evidence c
        on c.reservation_id = o.reservation_id and c.disposition = 'confirmed' and a.order_id is not null
      left join lateral (
        select count(*) as success_count, min(f.result_updated_at) as delivered_at,
          coalesce(bool_and(f.actor_id = o.rider_id and f.result_rider_id = o.rider_id
            and f.result_updated_at = o.fulfillment_updated_at and f.result_updated_at >= o.created_at
            and f.recorded_at >= f.result_updated_at and f.recorded_at <= v_observed_at), false) as valid
        from zooget_private.order_fulfillment_requests f
        where f.order_id = o.id and f.action = 'deliver' and f.result_status = 'delivered' and f.error_code is null
      ) handoff on o.status = 'delivered'
      where o.hub_slug = v_hub and o.created_at <= v_observed_at
    ), order_status as materialized (
      select e.*, case
        when e.status = 'cancelled' then 'cancelled'
        when e.deadline is null then 'unverified'
        when e.status = 'delivered' then case
          when e.success_count <> 1 or e.valid is not true then 'unverified'
          when e.delivered_at <= e.deadline then 'on_time'
          else 'late' end
        when e.deadline < v_observed_at then 'open_overdue'
        else 'open_within_window'
      end as outcome
      from order_evidence e
    ), cohort as materialized (
      select o.*, (o.created_at at time zone v_zone)::date as service_date
      from order_status o where o.accepted and o.created_at >= v_from and o.created_at < v_to
    ), dates as (
      select p_start_date + d.offset_days as service_date from generate_series(0, p_end_date - p_start_date) d(offset_days)
    ), counts as (
      select d.service_date, count(c.order_id) as accepted,
        count(*) filter (where c.outcome = 'on_time') as on_time,
        count(*) filter (where c.outcome = 'late') as late,
        count(*) filter (where c.outcome = 'cancelled') as cancelled,
        count(*) filter (where c.outcome = 'open_overdue') as open_overdue,
        count(*) filter (where c.outcome = 'open_within_window') as open_within_window,
        count(*) filter (where c.outcome = 'unverified') as unverified
      from dates d left join cohort c using (service_date)
      group by grouping sets ((d.service_date), ())
    ), rates as (
      select c.*, floor(10000::numeric * c.on_time / nullif(c.accepted, 0))::integer as on_time_basis_points
      from counts c
    ), units as (
      select coalesce(sum(i.quantity), 0) as ordered_units,
        coalesce(sum(i.quantity) filter (where t.order_id is not null), 0) as picked_units_with_lot_evidence
      from cohort c
      cross join lateral jsonb_to_recordset(c.items) i(product_id uuid, quantity integer)
      left join zooget_private.order_inventory_lots t on t.order_id = c.order_id and t.product_id = i.product_id
        and t.quantity = i.quantity and t.picked_at >= c.created_at and t.picked_at <= v_observed_at
        and exists (select 1 from zooget_private.inventory_lots l where l.lot_id = t.lot_id and l.hub_slug = v_hub)
    ), payment_queue as (
      select count(*) filter (where s.status = 'unmatched') as unmatched_captures,
        count(*) filter (where s.status = 'needs_review') as conflicting_captures,
        count(*) filter (where s.status = 'refund_required') as late_capture_refunds
      from zooget_private.pilot_payment_review_summary s where s.received_at <= v_observed_at
    ), order_queue as (
      select count(*) filter (where e.accepted and e.status = 'picking' and exists (
          select 1 from zooget_private.stock_discrepancies d where d.order_id = e.order_id and d.resolved_at is null
        )) as stock_holds,
        count(*) filter (where e.accepted and e.status in ('confirmed', 'picking', 'packed', 'out_for_delivery') and exists (
          select 1 from zooget_private.order_inventory_lots t
          join zooget_private.inventory_lots l using (lot_id, product_id)
          join zooget_private.product_recalls r using (lot_id)
          where t.order_id = e.order_id and l.hub_slug = v_hub
        )) as recall_holds,
        count(*) filter (where e.accepted and e.status = 'delivered'
          and (e.success_count <> 1 or e.valid is not true)) as unverified_handoffs,
        count(*) filter (where e.accepted and e.outcome = 'open_overdue') as open_overdue,
        count(*) filter (where not e.accepted or e.deadline is null) as missing_payment_evidence
      from order_status e
    ), oldest_overdue_orders as (
      select e.order_id, e.status, e.deadline
      from order_status e where e.accepted and e.outcome = 'open_overdue'
      order by e.deadline, e.order_id limit 10
    ), payment_activity as (
      select c.disposition, c.amount_paise, c.verified_at,
        row_number() over (partition by c.reservation_id order by c.verified_at, c.provider_payment_id) as capture_number
      from zooget_private.pilot_operations_capture_evidence c
      where c.verified_at <= v_observed_at and c.verified_at < v_to
    ), payment_totals as (
      select count(*) filter (where p.disposition = 'confirmed') as confirmed_captures,
        coalesce(sum(p.amount_paise) filter (where p.disposition = 'confirmed'), 0) as confirmed_capture_paise,
        count(*) filter (where p.disposition = 'refund_required') as refund_required_captures,
        coalesce(sum(p.amount_paise) filter (where p.disposition = 'refund_required'), 0) as refund_required_capture_paise,
        count(*) filter (where p.capture_number > 1) as additional_captures
      from payment_activity p where p.verified_at >= v_from
    ), processed_events as (
      select a.provider_refund_id, min(e.recorded_at) as processed_at
      from zooget_private.pilot_capture_refunds a join zooget_private.pilot_capture_refund_events e using (attempt_id)
      where a.status = 'processed' and e.status = 'processed' and e.event = 'reconciled'
        and e.provider_refund_id = a.provider_refund_id
      group by a.provider_refund_id

      union all

      select a.provider_refund_id, min(e.recorded_at)
      from zooget_private.pilot_order_cancellations a join zooget_private.pilot_order_refund_events e using (attempt_id)
      where a.refund_status = 'processed' and e.refund_status = 'processed' and e.provider_refund_id = a.provider_refund_id
      group by a.provider_refund_id

      union all

      select a.provider_refund_id, min(e.recorded_at)
      from zooget_private.pilot_item_refunds a join zooget_private.pilot_item_refund_events e using (attempt_id)
      where a.refund_status = 'processed' and e.refund_status = 'processed' and e.provider_refund_id = a.provider_refund_id
      group by a.provider_refund_id
    ), numbered_refunds as (
      select e.provider_refund_id, (row_number() over (order by e.provider_refund_id) - 1) / 100 as batch
      from processed_events e where e.processed_at >= v_from and e.processed_at < v_to and e.processed_at <= v_observed_at
    ), refund_batches as (
      select array_agg(n.provider_refund_id) as ids from numbered_refunds n group by n.batch
    ), refund_totals as (
      select count(*) as processed_refunds, coalesce(sum(e.amount_paise), 0) as processed_refund_paise
      from refund_batches b
      cross join lateral public.pilot_settlement_evidence_v1(auth.uid(), '{}'::text[], b.ids) e
      where e.kind = 'refund' and e.verified
    )
    select jsonb_build_object(
      'observed_at', v_observed_at, 'time_zone', v_zone, 'start_date', p_start_date, 'end_date', p_end_date,
      'deadline_minutes', 20,
      'approval', (select to_jsonb(a) from approval a),
      'capacity', (select to_jsonb(w) from capacity w),
      'delivery', (select to_jsonb(r) - 'service_date' from rates r where r.service_date is null),
      'days', (select jsonb_agg(to_jsonb(r) order by r.service_date) from rates r where r.service_date is not null),
      'evidence', (select to_jsonb(u) || jsonb_build_object('order_activity_days', (
        select count(*) from rates r where r.service_date is not null and r.accepted > 0
      )) from units u),
      'exceptions', (select to_jsonb(p) || to_jsonb(o) from payment_queue p cross join order_queue o),
      'overdue_orders', (select coalesce(jsonb_agg(jsonb_build_object(
        'order_reference', upper(left(o.order_id::text, 8)), 'status', o.status, 'deadline_at', o.deadline
      ) order by o.deadline, o.order_id), '[]'::jsonb) from oldest_overdue_orders o),
      'finance', (select to_jsonb(p) || to_jsonb(r) || jsonb_build_object('bank_match_verified', false)
        from payment_totals p cross join refund_totals r)
    )
  );
end;
$$;

revoke all on zooget_private.pilot_operations_capture_evidence from public, anon, authenticated, service_role;
revoke all on function public.get_pilot_operations_scorecard(date, date) from public, anon, authenticated, service_role;
grant execute on function public.get_pilot_operations_scorecard(date, date) to authenticated;
