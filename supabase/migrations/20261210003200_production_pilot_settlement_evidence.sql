-- Settlement review is restricted to the designated project and current hub admins.
-- Staff must be able to review previously accepted payments while intake is paused.
create function public.pilot_settlement_access_v1(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select zooget_private.production_pilot_is_designated() and exists (
    select 1 from zooget_private.hub_staff_memberships m
    where m.hub_slug = 'ramanathapuram-city-center'
      and m.user_id = p_user_id and m.role = 'admin' and m.active
  );
$$;

-- Edge supplies only provider IDs found in the Razorpay settlement report. Match
-- by ID across all capture dates, since provider settlement can take several days.
create function public.pilot_settlement_evidence_v1(p_user_id uuid, p_payment_ids text[], p_refund_ids text[])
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
        a.provider_order_id, a.amount_paise, a.currency, a.status
      from zooget_private.pilot_capture_refunds a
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
      coalesce(a.status = 'processed' and p.verified and p.refund_resolved_at is not null and p.disposition = 'refund_required'
        and (a.capture_case_id, a.provider_order_id, a.amount_paise, a.currency) =
          (p.capture_case_id, p.provider_order_id, p.amount_paise, p.currency), false)
    from refunds a
    left join payments p on p.case_id = a.case_id and p.provider_payment_id = a.provider_payment_id;
end;
$$;

revoke all on function public.pilot_settlement_access_v1(uuid),
  public.pilot_settlement_evidence_v1(uuid, text[], text[]) from public, anon, authenticated, service_role;
grant execute on function public.pilot_settlement_access_v1(uuid),
  public.pilot_settlement_evidence_v1(uuid, text[], text[]) to service_role;
