create function public.hub_operations_overview_v1(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if public.admin_hub_access_v1(p_hub_slug) is not true then
    raise exception 'forbidden';
  end if;

  return (
    with queues (position, key) as (
      values (1, 'confirmed'), (2, 'picking'), (3, 'packed'), (4, 'out_for_delivery'),
        (5, 'stock_discrepancies'), (6, 'payment_review'), (7, 'order_support')
    ), totals (key, count, oldest_at) as (
      select o.status, count(*), min(o.created_at)
      from zooget_private.checkout_orders o
      where o.hub_slug = p_hub_slug and o.status in ('confirmed', 'picking', 'packed', 'out_for_delivery')
      group by o.status

      union all

      select 'stock_discrepancies', count(*), min(d.reported_at)
      from zooget_private.stock_discrepancies d
      join zooget_private.checkout_orders o on o.id = d.order_id
      where o.hub_slug = p_hub_slug and d.resolved_at is null

      union all

      select 'payment_review', count(*), min(c.received_at)
      from zooget_private.capture_refund_candidates c
      left join zooget_private.checkout_capture_refunds r on r.case_id = c.case_id
      where c.hub_slug = p_hub_slug and (r.status is null or r.status in ('pending', 'failed'))

      union all

      select 'order_support', count(*), min(t.created_at)
      from zooget_private.order_support_tickets t
      join zooget_private.checkout_orders o on o.id = t.order_id
      where o.hub_slug = p_hub_slug and t.resolved_at is null
    )
    select jsonb_build_object(
      'observed_at', statement_timestamp(),
      'ordering_open', public.storefront_checkout_status_v1(p_hub_slug),
      'queues', jsonb_agg(jsonb_build_object(
        'key', q.key, 'count', coalesce(t.count, 0), 'oldest_at', t.oldest_at
      ) order by q.position)
    )
    from queues q left join totals t on t.key = q.key
  );
end;
$$;

revoke all on function public.hub_operations_overview_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.hub_operations_overview_v1(text) to authenticated;
