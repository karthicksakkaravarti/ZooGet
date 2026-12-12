create index checkout_captures_reconciliation_day_idx
  on zooget_private.checkout_captures (received_at desc, case_id desc);

create index checkout_item_refunds_capture_idx
  on zooget_private.checkout_order_item_refunds (provider_payment_id);

-- Only payment evidence with a known hub can appear in the staff report.
create view zooget_private.reconciliation_captures as
  select c.case_id, p.hub_slug, c.reservation_id, c.received_at, c.disposition,
    c.provider_payment_id, p.provider_order_id, c.currency, c.amount_paise,
    p.currency as payment_currency, p.amount_paise as payment_amount_paise,
    case when p.razorpay_test then 'razorpay_test' else 'sandbox' end as kind
  from zooget_private.checkout_captures c
  join zooget_private.checkout_payments p using (reservation_id)
  where p.hub_slug is not null and (
    (p.razorpay_test and c.provider_payment_id ~ '^pay_[A-Za-z0-9]{1,64}$'
      and p.provider_order_id ~ '^order_[A-Za-z0-9]{1,64}$')
    or (not p.razorpay_test
      and c.provider_payment_id = 'sandbox_payment_' || replace(c.reservation_id::text, '-', '')
      and p.provider_order_id = 'sandbox_order_' || replace(c.reservation_id::text, '-', ''))
  );

revoke all on zooget_private.reconciliation_captures from public, anon, authenticated, service_role;

-- Each refund belongs to the exact capture it refunded, even when a reservation had multiple captures.
create function zooget_private.reconciliation_refunds(
  p_case_id uuid, p_provider_payment_id text, p_amount_paise bigint
)
returns table (refund_id text, receipt text, amount_paise bigint, status text)
language sql
stable
set search_path = ''
as $$
  select r.provider_refund_id, r.refund_receipt, r.refund_amount_paise, r.refund_status
  from zooget_private.checkout_order_cancellations r where r.provider_payment_id = p_provider_payment_id
  union all
  select r.provider_refund_id, r.refund_receipt, r.amount_paise, r.status
  from zooget_private.checkout_order_item_refunds r where r.provider_payment_id = p_provider_payment_id
  union all
  select r.provider_refund_id, r.refund_receipt, p_amount_paise, r.status
  from zooget_private.checkout_capture_refunds r where r.case_id = p_case_id;
$$;

revoke all on function zooget_private.reconciliation_refunds(uuid, text, bigint)
  from public, anon, authenticated, service_role;

create function public.hub_payment_reconciliation_v1(p_hub_slug text, p_day date, p_offset integer default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start timestamptz;
  v_end timestamptz;
  v_report jsonb;
begin
  if public.admin_hub_access_v1(p_hub_slug) is not true then
    raise exception 'forbidden';
  end if;
  if (p_day between date '0001-01-01' and date '9999-12-31' and p_offset >= 0) is not true then
    raise exception 'invalid_request';
  end if;
  v_start := p_day::timestamp at time zone 'Asia/Kolkata';
  v_end := (p_day + 1)::timestamp at time zone 'Asia/Kolkata';

  with entries as (
    select c.case_id, o.id as order_id, c.received_at, c.kind, c.amount_paise, c.disposition,
      refunds.processed_refund_paise, refunds.pending_refund_paise, refunds.failed_refund_paise,
      (c.amount_paise <> c.payment_amount_paise or c.currency <> c.payment_currency
        or (c.disposition = 'confirmed' and (o.id is null or o.subtotal_paise <> c.amount_paise))
        or (c.disposition = 'refund_required' and refunds.processed_refund_paise <> c.amount_paise)
        or (c.kind = 'razorpay_test' and o.status is not distinct from 'cancelled'
          and refunds.processed_refund_paise <> c.amount_paise)
        or refunds.pending_refund_paise > 0 or refunds.failed_refund_paise > 0
        or refunds.processed_refund_paise > c.amount_paise or refunds.duplicate_provider_refund) as needs_review
    from zooget_private.reconciliation_captures c
    left join zooget_private.checkout_orders o on o.reservation_id = c.reservation_id and o.hub_slug = c.hub_slug
    cross join lateral (
      select coalesce(sum(e.amount_paise) filter (where e.consistent and e.status = 'processed'), 0) as processed_refund_paise,
        coalesce(sum(e.amount_paise) filter (where e.consistent and e.status = 'pending'), 0) as pending_refund_paise,
        coalesce(sum(e.amount_paise) filter (where e.consistent and e.status = 'failed'), 0) as failed_refund_paise,
        coalesce(bool_or(e.duplicate or not e.consistent), false) as duplicate_provider_refund
      from (
        select min(r.amount_paise) as amount_paise, min(r.status) as status, count(*) > 1 as duplicate,
          min(r.amount_paise) = max(r.amount_paise) and min(r.status) = max(r.status)
          and not bool_or(
            (full_refund.provider_payment_id is not null and full_refund.provider_payment_id <> c.provider_payment_id)
            or (item_refund.provider_payment_id is not null and item_refund.provider_payment_id <> c.provider_payment_id)
            or (late_refund.case_id is not null and late_refund.case_id <> c.case_id)
          ) as consistent
        from zooget_private.reconciliation_refunds(c.case_id, c.provider_payment_id, c.amount_paise) r
        left join zooget_private.checkout_order_cancellations full_refund on full_refund.provider_refund_id = r.refund_id
        left join zooget_private.checkout_order_item_refunds item_refund on item_refund.provider_refund_id = r.refund_id
        left join zooget_private.checkout_capture_refunds late_refund on late_refund.provider_refund_id = r.refund_id
        where c.kind = 'razorpay_test'
        group by coalesce('provider:' || r.refund_id, 'receipt:' || r.receipt)
      ) e
    ) refunds
    where c.hub_slug = p_hub_slug and c.received_at >= v_start and c.received_at < v_end
  ), summary as (
    select count(*) filter (where kind = 'razorpay_test') as test_capture_count,
      coalesce(sum(amount_paise) filter (where kind = 'razorpay_test'), 0) as test_capture_paise,
      coalesce(sum(processed_refund_paise) filter (where kind = 'razorpay_test'), 0) as test_processed_refund_paise,
      coalesce(sum(pending_refund_paise) filter (where kind = 'razorpay_test'), 0) as test_pending_refund_paise,
      coalesce(sum(failed_refund_paise) filter (where kind = 'razorpay_test'), 0) as test_failed_refund_paise,
      count(*) filter (where kind = 'sandbox') as sandbox_count,
      coalesce(sum(amount_paise) filter (where kind = 'sandbox'), 0) as sandbox_nominal_paise,
      count(*) filter (where needs_review) as review_count
    from entries
  ), page as (
    select e.* from entries e order by e.received_at desc, e.case_id desc offset p_offset limit 25
  )
  select jsonb_build_object(
    'day', to_char(p_day, 'YYYY-MM-DD'),
    'as_of', statement_timestamp(),
    'summary', to_jsonb(summary),
    'entries', (select coalesce(jsonb_agg(to_jsonb(page) order by page.received_at desc, page.case_id desc), '[]'::jsonb) from page)
  ) into v_report from summary;

  return v_report;
end;
$$;

create function public.staging_reconciliation_capture_v1(p_actor_id uuid, p_case_id uuid)
returns table (
  case_id uuid, provider_payment_id text, provider_order_id text, amount_paise bigint, currency text, refunds jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
begin
  if p_actor_id is null or p_case_id is null then
    raise exception 'invalid_request';
  end if;
  if not exists (
    select 1 from zooget_private.hub_staff_memberships m
    where m.hub_slug = v_hub and m.user_id = p_actor_id and m.role = 'admin' and m.active
  ) then
    raise exception 'forbidden';
  end if;

  return query select c.case_id, c.provider_payment_id, c.provider_order_id, c.amount_paise, c.currency,
    (select coalesce(jsonb_agg(to_jsonb(r) order by r.receipt, r.refund_id), '[]'::jsonb)
      from zooget_private.reconciliation_refunds(c.case_id, c.provider_payment_id, c.amount_paise) r)
  from zooget_private.reconciliation_captures c
  where c.hub_slug = v_hub and c.case_id = p_case_id and c.kind = 'razorpay_test';
end;
$$;

revoke all on function public.hub_payment_reconciliation_v1(text, date, integer),
  public.staging_reconciliation_capture_v1(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.hub_payment_reconciliation_v1(text, date, integer) to authenticated;
grant execute on function public.staging_reconciliation_capture_v1(uuid, uuid) to service_role;
