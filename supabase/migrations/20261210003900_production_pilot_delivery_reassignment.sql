-- Paid and staging orders share the handoff transaction and request ledger.
create function zooget_private.reassign_delivery(
  p_order_id uuid, p_expected_rider_id uuid, p_new_rider_id uuid, p_request_id uuid, p_reason text, p_pilot boolean
)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_order zooget_private.checkout_orders%rowtype;
  v_request zooget_private.delivery_reassignment_requests%rowtype;
  v_reason text := btrim(p_reason);
  v_previous_pin text;
  v_new_pin text;
  v_random_bytes bytea;
  v_random_number integer;
begin
  if v_actor_id is null then
    raise exception 'forbidden';
  end if;
  if p_pilot and not zooget_private.production_pilot_is_designated() then
    raise exception 'fulfillment_disabled';
  end if;
  if p_order_id is null or p_expected_rider_id is null or p_new_rider_id is null or p_request_id is null
    or (char_length(v_reason) between 3 and 160 and v_reason !~ '[[:cntrl:]]') is not true then
    raise exception 'invalid_request';
  end if;

  -- Handoff locks the same order before checking the rider or consuming the PIN.
  select o.* into v_order
  from zooget_private.checkout_orders o
  join zooget_private.hub_staff_memberships m on m.hub_slug = o.hub_slug
    and m.user_id = v_actor_id and m.role = 'dispatcher' and m.active
  where o.id = p_order_id and o.hub_slug = 'ramanathapuram-city-center'
  for update of o for share of m;

  if not found or not (case when p_pilot then zooget_private.pilot_fulfillment_order_is_eligible(v_order.id)
    else exists (select 1 from zooget_private.staging_order_cancel_method(v_order.reservation_id, v_order.subtotal_paise))
  end) then
    raise exception 'forbidden';
  end if;

  -- Replay the committed result even when the order has since advanced.
  select r.* into v_request
  from zooget_private.delivery_reassignment_requests r
  where r.order_id = p_order_id and r.actor_id = v_actor_id and r.request_id = p_request_id;

  if found then
    if v_request.previous_rider_id <> p_expected_rider_id or v_request.new_rider_id <> p_new_rider_id
      or v_request.reason <> v_reason then
      raise exception 'request_conflict';
    end if;
  else
    if v_order.status <> 'out_for_delivery' or v_order.rider_id is distinct from p_expected_rider_id then
      raise exception 'stale_transition';
    end if;
    if p_new_rider_id = p_expected_rider_id then
      raise exception 'invalid_rider';
    end if;

    perform 1 from zooget_private.hub_staff_memberships m
    where m.hub_slug = v_order.hub_slug and m.user_id = p_new_rider_id and m.role = 'rider' and m.active
    for share;
    if not found then
      raise exception 'invalid_rider';
    end if;

    select c.pin into v_previous_pin from zooget_private.order_delivery_challenges c
    where c.order_id = p_order_id for update;
    if not found then
      raise exception 'stale_transition';
    end if;

    -- UUID v4 rejection sampling gives each of the other six-digit PINs equal probability.
    loop
      v_random_bytes := uuid_send(gen_random_uuid());
      v_random_number := get_byte(v_random_bytes, 0) * 65536
        + get_byte(v_random_bytes, 1) * 256 + get_byte(v_random_bytes, 2);
      v_new_pin := lpad((v_random_number % 1000000)::text, 6, '0');
      exit when v_random_number < 16000000 and v_new_pin <> v_previous_pin;
    end loop;

    -- The existing fulfillment trigger also checks recalls when the rider changes.
    update zooget_private.checkout_orders o
    set rider_id = p_new_rider_id, fulfillment_updated_at = clock_timestamp()
    where o.id = p_order_id returning * into v_order;

    update zooget_private.order_delivery_challenges c
    set pin = v_new_pin, failed_attempts = 0, window_started_at = null
    where c.order_id = p_order_id;

    insert into zooget_private.delivery_reassignment_requests (
      order_id, actor_id, request_id, previous_rider_id, new_rider_id, reason, reassigned_at
    ) values (
      p_order_id, v_actor_id, p_request_id, p_expected_rider_id, p_new_rider_id, v_reason, v_order.fulfillment_updated_at
    ) returning * into v_request;
  end if;

  return jsonb_build_object(
    'order_id', v_request.order_id,
    'status', 'out_for_delivery',
    'updated_at', v_request.reassigned_at,
    'rider_id', v_request.new_rider_id
  );
end;
$$;

create or replace function public.reassign_staging_delivery_v1(
  p_order_id uuid, p_expected_rider_id uuid, p_new_rider_id uuid, p_request_id uuid, p_reason text
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select zooget_private.reassign_delivery(p_order_id, p_expected_rider_id, p_new_rider_id, p_request_id, p_reason, false);
$$;

create function public.reassign_pilot_delivery_v1(
  p_order_id uuid, p_expected_rider_id uuid, p_new_rider_id uuid, p_request_id uuid, p_reason text
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select zooget_private.reassign_delivery(p_order_id, p_expected_rider_id, p_new_rider_id, p_request_id, p_reason, true);
$$;

revoke all on function zooget_private.reassign_delivery(uuid, uuid, uuid, uuid, text, boolean),
  public.reassign_staging_delivery_v1(uuid, uuid, uuid, uuid, text),
  public.reassign_pilot_delivery_v1(uuid, uuid, uuid, uuid, text)
from public, anon, authenticated, service_role;

grant execute on function public.reassign_staging_delivery_v1(uuid, uuid, uuid, uuid, text),
  public.reassign_pilot_delivery_v1(uuid, uuid, uuid, uuid, text) to authenticated;
