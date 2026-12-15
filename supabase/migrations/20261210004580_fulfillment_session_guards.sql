-- A staff access token can outlive the Supabase session that issued it.
-- Check the signed top-level subject/session pair on both fulfillment rails.
create function zooget_private.require_fulfillment_session(p_at timestamptz)
returns void language plpgsql stable set search_path = '' as $$
declare
  v_actor uuid;
  v_session uuid;
begin
  begin
    v_actor := auth.uid();
    v_session := (auth.jwt()->>'session_id')::uuid;
  exception when invalid_text_representation then
    raise exception 'forbidden';
  end;
  if v_actor is null or v_session is null or auth.jwt()->>'sub' is distinct from v_actor::text
    or not exists (
      select 1 from auth.sessions s join auth.users u on u.id = s.user_id
      where s.id = v_session and s.user_id = v_actor and s.created_at <= p_at
        and (s.not_after is null or s.not_after > p_at)
        and u.deleted_at is null and not u.is_anonymous and (u.banned_until is null or u.banned_until <= p_at)
    )
  then raise exception 'forbidden'; end if;
end;
$$;

-- Never hold an Auth lock while waiting for an order, roster, lot or PIN.
-- Once the authorized transition (including any replay) returns, fence Auth
-- changes until commit and revalidate against the clock after any wait.
-- A concurrent Auth writer gets priority. Abort with a retryable SQLSTATE,
-- rolling back all effects, rather than waiting with fulfillment locks held.
create function zooget_private.finish_fulfillment_session()
returns void language plpgsql set search_path = '' as $$
begin
  perform 1 from auth.sessions s join auth.users u on u.id = s.user_id
  where s.id = (auth.jwt()->>'session_id')::uuid and s.user_id = auth.uid()
  for share of s, u nowait;
  if not found then raise exception 'forbidden'; end if;
  perform zooget_private.require_fulfillment_session(clock_timestamp());
exception when lock_not_available then
  raise serialization_failure using message = 'retry_request';
end;
$$;
revoke all on function zooget_private.require_fulfillment_session(timestamptz),
  zooget_private.finish_fulfillment_session() from public, anon, authenticated, service_role;

-- hub_pilot_fulfillment_v1 delegates here. Keep its existing mode, hub, MFA,
-- role filtering, address visibility and lot hold behavior in place.
create or replace function public.hub_fulfillment_v1(p_hub_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_queue jsonb;
  v_orders jsonb;
  v_at timestamptz := statement_timestamp();
begin
  perform zooget_private.require_fulfillment_session(v_at);
  v_queue := zooget_private.hub_fulfillment_v1(p_hub_slug);
  select coalesce(jsonb_agg(
    case when zooget_private.order_lot_date_held((o.row_data->>'order_id')::uuid, p_hub_slug, v_at)
      then o.row_data || jsonb_build_object(
        'lot_date_hold', true, 'allowed_actions', '[]'::jsonb, 'can_report_stock_discrepancy', false)
      else o.row_data end
    order by o.position), '[]'::jsonb)
  into v_orders
  from jsonb_array_elements(v_queue->'orders') with ordinality o(row_data, position);
  return jsonb_set(v_queue, '{orders}', v_orders);
end;
$$;

create or replace function public.advance_order_fulfillment_v1(
  p_order_id uuid, p_action text, p_request_id uuid,
  p_rider_id uuid default null, p_delivery_pin text default null
)
returns table (order_id uuid, status text, updated_at timestamptz, rider_id uuid, error_code text)
language plpgsql security definer set search_path = '' as $$
begin
  if p_action in ('start_picking', 'pack', 'assign_rider', 'dispatch') then
    perform zooget_private.require_pilot_staff_mfa();
  end if;
  perform zooget_private.require_fulfillment_session(clock_timestamp());
  return query select * from zooget_private.advance_order_fulfillment_v1(
    p_order_id, p_action, p_request_id, p_rider_id, p_delivery_pin
  );
  perform zooget_private.finish_fulfillment_session();
end;
$$;

create or replace function public.reassign_staging_delivery_v1(
  p_order_id uuid, p_expected_rider_id uuid, p_new_rider_id uuid, p_request_id uuid, p_reason text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  perform zooget_private.require_fulfillment_session(clock_timestamp());
  v_result := zooget_private.reassign_delivery(
    p_order_id, p_expected_rider_id, p_new_rider_id, p_request_id, p_reason, false
  );
  perform zooget_private.finish_fulfillment_session();
  return v_result;
end;
$$;

create or replace function public.reassign_pilot_delivery_v1(
  p_order_id uuid, p_expected_rider_id uuid, p_new_rider_id uuid, p_request_id uuid, p_reason text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  perform zooget_private.require_pilot_staff_mfa();
  perform zooget_private.require_fulfillment_session(clock_timestamp());
  v_result := zooget_private.reassign_delivery(
    p_order_id, p_expected_rider_id, p_new_rider_id, p_request_id, p_reason, true
  );
  perform zooget_private.finish_fulfillment_session();
  return v_result;
end;
$$;

-- CREATE OR REPLACE retains the existing authenticated grants. Never expose
-- the underlying bodies as callable alternatives to the guarded routes.
revoke all on function zooget_private.hub_fulfillment_v1(text),
  zooget_private.advance_order_fulfillment_v1(uuid, text, uuid, uuid, text),
  zooget_private.reassign_delivery(uuid, uuid, uuid, uuid, text, boolean)
from public, anon, authenticated, service_role;
revoke all on function public.hub_fulfillment_v1(text),
  public.advance_order_fulfillment_v1(uuid, text, uuid, uuid, text),
  public.reassign_staging_delivery_v1(uuid, uuid, uuid, uuid, text),
  public.reassign_pilot_delivery_v1(uuid, uuid, uuid, uuid, text)
from public, anon, service_role;
