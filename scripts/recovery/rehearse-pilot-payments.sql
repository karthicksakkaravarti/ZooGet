\set ON_ERROR_STOP on
\set QUIET on
\pset format unaligned
\pset tuples_only on
\if :{?recovery_payment_phase}
\else
  \set recovery_payment_phase unknown
\endif

begin;
set local statement_timeout = '20s';
select set_config('zooget.recovery_payment_phase', :'recovery_payment_phase', true) as phase \gset
select :'recovery_payment_phase' = 'seed' as seed \gset

do $$
declare
  phase text := current_setting('zooget.recovery_payment_phase');
begin
  if session_user <> 'postgres' or current_user <> 'postgres' or inet_server_addr() is not null
    or current_setting('listen_addresses') <> ''
    or phase not in ('seed', 'source', 'restore')
    or current_database() <> (case when phase = 'restore' then 'zooget_recovery_pilot_target'
                                   else 'zooget_recovery_pilot_source' end) then
    raise exception 'Paid payment rehearsal requires the isolated recovery source or restored target';
  end if;
end;
$$;

create temporary table pilot_recovery_buyers (
  slot integer primary key,
  user_id uuid not null,
  provider_order_id text,
  provider_payment_id text,
  reservation_id uuid,
  quote_id uuid
);
insert into pilot_recovery_buyers (slot, user_id, provider_order_id, provider_payment_id) values
  (1, 'a8520100-0000-4000-8000-000000000001', 'order_RecoverySaved', 'pay_RecoverySaved'),
  (2, 'a8520100-0000-4000-8000-000000000002', 'order_RecoveryAfter', 'pay_RecoveryAfter'),
  (3, 'a8520100-0000-4000-8000-000000000003', 'order_RecoveryLate', 'pay_RecoveryLate'),
  (4, 'a8520100-0000-4000-8000-000000000004', null, null);
grant select, update (reservation_id, quote_id) on pilot_recovery_buyers to authenticated;
grant select on pilot_recovery_buyers to service_role;

create function pg_temp.require_recovery(p_assertion boolean, p_message text)
returns void language plpgsql as $$
begin
  if p_assertion is not true then raise exception using message = p_message; end if;
end;
$$;

\if :seed
  do $$
  begin
    if zooget_private.production_pilot_is_designated() or exists (select 1 from auth.users) then
      raise exception 'Paid payment seed requires a new synthetic database';
    end if;
    perform zooget_private.designate_production_pilot();
  end;
  $$;

  insert into auth.users (id, phone, phone_confirmed_at)
  select user_id, '917' || lpad((528500000 + slot)::text, 9, '0'), now()
  from pilot_recovery_buyers;

  update zooget_private.hubs set enabled = true, checkout_enabled = true
  where slug = 'ramanathapuram-city-center';
  insert into zooget_private.service_zones (id, hub_slug, area, enabled)
  values ('a8520200-0000-4000-8000-000000000011', 'ramanathapuram-city-center',
    extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
  update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
  where hub_slug = 'ramanathapuram-city-center';
  insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
  values ('ramanathapuram-city-center', now() - interval '30 minutes', now() + interval '1 hour', 10);
  insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
  select w.hub_slug, true, z.id, z.admin_revision, w.revision
  from zooget_private.staging_checkout_window_policies w
  join zooget_private.service_zones z on z.hub_slug = w.hub_slug
  where z.id = 'a8520200-0000-4000-8000-000000000011';
  insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
  select user_id, now() - interval '30 minutes', now() + interval '1 hour' from pilot_recovery_buyers;

  insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
  values ('a8520200-0000-4000-8000-000000000001', 'paid-recovery-fixture', 'Fixture rice', 'அரிசி',
    '1 kg', 'pantry', true);
  insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
  values ('ramanathapuram-city-center', 'a8520200-0000-4000-8000-000000000001', 2500, 20, true);
  insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
  select 'a8520200-0000-4000-8000-000000000015', 'ramanathapuram-city-center', 'a8520200-0000-4000-8000-000000000001',
    'Recovery-Lot-A', 'Synthetic recovery lot', 20, user_id from pilot_recovery_buyers where slot = 1;
  insert into zooget_private.pilot_pricing_policies
    (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
  values ('a8520200-0000-4000-8000-000000000030', 'ramanathapuram-city-center', 650, 40, 30, 'Synthetic recovery approval');
  insert into zooget_private.pilot_product_prices
    (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
  values ('a8520200-0000-4000-8000-000000000030', 'a8520200-0000-4000-8000-000000000001', 2500, 100, 20);
  update zooget_private.pilot_pricing_policies set active = true
  where revision = 'a8520200-0000-4000-8000-000000000030';

  set local role authenticated;
  do $$
  declare
    buyer pilot_recovery_buyers%rowtype;
    held_id uuid;
    offered_id uuid;
  begin
    for buyer in select * from pilot_recovery_buyers order by slot loop
      perform set_config('request.jwt.claim.sub', buyer.user_id::text, true);
      select r.reservation_id into strict held_id from public.reserve_checkout_v2(9.5, 78.5,
        '[{"product_id":"a8520200-0000-4000-8000-000000000001","quantity":1}]',
        gen_random_uuid(), 'Synthetic checkout address', 'Synthetic checkout landmark') r;
      offered_id := (public.customer_checkout_quote_v1(held_id)->>'quote_id')::uuid;
      perform pg_temp.require_recovery(
        (public.accept_checkout_quote_v1(held_id, offered_id)->>'payable_paise')::integer = 3200,
        'Prepared quote must carry merchandise, delivery and additional taxes');
      update pilot_recovery_buyers set reservation_id = held_id, quote_id = offered_id where slot = buyer.slot;
    end loop;
  end;
  $$;

  set local role service_role;
  do $$
  declare
    buyer pilot_recovery_buyers%rowtype;
    prepared record;
  begin
    for buyer in select * from pilot_recovery_buyers order by slot loop
      select * into strict prepared from public.pilot_checkout_payment_attempt_v1(
        buyer.user_id, buyer.reservation_id, buyer.quote_id, true);
      perform pg_temp.require_recovery(prepared.provider_order_id is null and
        prepared.status = 'pending' and prepared.amount_paise = 3200 and prepared.currency = 'INR',
        'Prepared quote must remain pending and unbound until the provider order is verified');
      if buyer.provider_order_id is not null then
        select * into strict prepared from public.pilot_bind_checkout_payment_v1(
          buyer.user_id, buyer.reservation_id, buyer.quote_id, buyer.provider_order_id);
        perform pg_temp.require_recovery(prepared.provider_order_id = buyer.provider_order_id and
          prepared.status = 'pending' and prepared.amount_paise = 3200 and prepared.currency = 'INR',
          'Provider binding changed the accepted payable or payment status');
      end if;
    end loop;
    perform pg_temp.require_recovery(
      public.pilot_receive_razorpay_capture_v1('order_RecoverySaved', 'pay_RecoverySaved', 3200, 'INR') = 'acknowledged',
      'Pre-backup capture did not produce a confirmed order');
  end;
  $$;
  reset role;

  update zooget_private.pilot_checkout_policy set intake_enabled = false
  where hub_slug = 'ramanathapuram-city-center';
  update zooget_private.hubs set checkout_enabled = false
  where slug = 'ramanathapuram-city-center';

  set local role authenticated;
  do $$
  declare
    buyer pilot_recovery_buyers%rowtype;
  begin
    select * into strict buyer from pilot_recovery_buyers where slot = 3;
    perform set_config('request.jwt.claim.sub', buyer.user_id::text, true);
    perform pg_temp.require_recovery(public.release_checkout_v1(buyer.reservation_id),
      'Late capture control must be a released hold');
  end;
  $$;
  reset role;
  commit;
\else
  update pilot_recovery_buyers b set reservation_id = r.id, quote_id = q.quote_id
  from zooget_private.checkout_reservations r
  join zooget_private.pilot_checkout_quotes q on q.reservation_id = r.id
  join zooget_private.checkout_payments p on p.reservation_id = r.id and p.pilot_quote_id = q.quote_id
  where b.user_id = r.user_id and p.provider_order_id is not distinct from b.provider_order_id
    and q.accepted_at is not null and q.payable_paise = 3200 and p.amount_paise = q.payable_paise
    and p.currency = 'INR' and not p.razorpay_test;

  do $$
  begin
    perform pg_temp.require_recovery(
      zooget_private.production_pilot_is_designated()
      and not public.storefront_checkout_status_v1('ramanathapuram-city-center')
      and (select count(*) from pilot_recovery_buyers where reservation_id is not null and quote_id is not null) = 4
      and (select count(*) from zooget_private.checkout_orders) = 1
      and (select count(*) from zooget_private.checkout_captures) = 1
      and (select count(*) from zooget_private.pilot_razorpay_capture_receipts) = 1
      and (select c.available_units from zooget_private.hub_catalog c
           where c.product_id = 'a8520200-0000-4000-8000-000000000001') = 19
      and exists (
        select 1 from pilot_recovery_buyers b
        join zooget_private.checkout_reservations r on r.id = b.reservation_id
        where b.slot = 3 and r.released_at is not null
      ),
      'The selected snapshot must contain closed intake, four bindings, one paid order and the released hold');
    perform pg_temp.require_recovery(
      has_function_privilege('service_role', 'public.pilot_receive_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE')
      and not has_function_privilege('authenticated', 'public.pilot_receive_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE')
      and not has_function_privilege('anon', 'public.pilot_receive_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE')
      and not exists (
        select 1 from unnest(array['anon','authenticated','service_role']) r(role_name)
        cross join unnest(array['checkout_payments','checkout_captures','pilot_razorpay_capture_receipts',
          'pilot_razorpay_capture_receipt_conflicts']) t(table_name)
        where has_table_privilege(r.role_name, 'zooget_private.' || t.table_name,
          'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
      ), 'Payment and capture ACLs changed across recovery');
  end;
  $$;
  create temporary table pilot_recovery_saved on commit preserve rows as
  select o.id as order_id, b.user_id as owner_id
  from pilot_recovery_buyers b join zooget_private.checkout_orders o on o.reservation_id = b.reservation_id
  where b.slot = 1 and o.subtotal_paise = 2500 and o.status = 'confirmed';
  grant select on pilot_recovery_saved to authenticated;
  set local role authenticated;
  do $$
  declare
    original pilot_recovery_saved%rowtype;
  begin
    select * into strict original from pilot_recovery_saved;
    perform set_config('request.jwt.claim.sub', original.owner_id::text, true);
    perform pg_temp.require_recovery(
      (public.customer_pilot_order_receipt_v1(original.order_id)->>'paid_total_paise')::integer = 3200,
      'The owner lost access to the original paid receipt');
    perform set_config('request.jwt.claim.sub', (select user_id::text from pilot_recovery_buyers where slot = 4), true);
    perform pg_temp.require_recovery(public.customer_pilot_order_receipt_v1(original.order_id) is null,
      'A different buyer received the original paid receipt');
  end;
  $$;
  reset role;

  set local role service_role;
  do $$
  declare
    unbound pilot_recovery_buyers%rowtype;
  begin
    select * into strict unbound from pilot_recovery_buyers where slot = 4;
    perform pg_temp.require_recovery(not exists (
      select 1 from public.pilot_checkout_payment_attempt_v1(unbound.user_id, unbound.reservation_id, unbound.quote_id, false)
      ), 'A payment without a verified provider binding became actionable');
    begin
      perform 1 from public.pilot_checkout_payment_attempt_v1(unbound.user_id, unbound.reservation_id, unbound.quote_id, true);
      raise exception 'Paused intake accepted a new payment attempt';
    exception when raise_exception then
      if sqlerrm <> 'checkout_closed' then raise; end if;
    end;
  end;
  $$;
  reset role;

  -- Simulate a failed receipt write after the capture routine has attempted to
  -- commit order and stock changes. The entire statement must roll back.
  create function pg_temp.pilot_recovery_interrupt_receipt()
  returns trigger language plpgsql as $$
  begin
    raise serialization_failure using message = 'Synthetic paid receipt write interruption';
  end;
  $$;
  create trigger pilot_recovery_interrupt_receipt
    before update on zooget_private.pilot_razorpay_capture_receipts
    for each row when (new.provider_payment_id = 'pay_RecoveryAfter')
    execute function pg_temp.pilot_recovery_interrupt_receipt();

  set local role service_role;
  do $$
  begin
    begin
      perform public.pilot_receive_razorpay_capture_v1('order_RecoveryAfter', 'pay_RecoveryAfter', 3200, 'INR');
      raise exception 'Interrupted paid capture incorrectly returned a result';
    exception when serialization_failure then
      if sqlerrm <> 'Synthetic paid receipt write interruption' then raise; end if;
    end;
  end;
  $$;
  reset role;
  drop trigger pilot_recovery_interrupt_receipt on zooget_private.pilot_razorpay_capture_receipts;

  do $$
  begin
    perform pg_temp.require_recovery(
      (select count(*) from zooget_private.checkout_orders) = 1
      and (select count(*) from zooget_private.checkout_captures) = 1
      and (select count(*) from zooget_private.pilot_razorpay_capture_receipts) = 1
      and (select c.available_units from zooget_private.hub_catalog c
           where c.product_id = 'a8520200-0000-4000-8000-000000000001') = 19,
      'Interrupted capture left provisional order, capture, stock or receipt changes');
  end;
  $$;

  set local role service_role;
  do $$
  begin
    -- The current service-only RPC accepts evidence after the Edge has verified
    -- it. These synthetic tuples stand in for that evidence, with no provider calls.
    perform pg_temp.require_recovery(
      public.pilot_receive_razorpay_capture_v1('order_RecoverySaved', 'pay_RecoverySaved', 3200, 'INR') = 'acknowledged',
      'The pre-backup receipt was not idempotent');
    perform pg_temp.require_recovery(
      public.pilot_receive_razorpay_capture_v1('order_RecoveryAfter', 'pay_RecoveryAfter', 3200, 'INR') = 'acknowledged',
      'After-backup capture did not settle the previously accepted quote');
    perform pg_temp.require_recovery(
      public.pilot_receive_razorpay_capture_v1('order_RecoveryAfter', 'pay_RecoveryAfter', 3200, 'INR') = 'acknowledged',
      'Exact after-backup replay did not keep its accepted result');
    perform pg_temp.require_recovery(
      public.pilot_receive_razorpay_capture_v1('order_RecoveryLate', 'pay_RecoveryLate', 3200, 'INR') = 'refund_required',
      'Capture after release must go to refund review');
    perform pg_temp.require_recovery(
      public.pilot_receive_razorpay_capture_v1('order_RecoveryLate', 'pay_RecoveryLate', 3200, 'INR') = 'refund_required',
      'Exact late replay must preserve refund review');
    perform pg_temp.require_recovery(
      public.pilot_receive_razorpay_capture_v1('order_RecoveryAfter', 'pay_RecoveryAfter', 3199, 'INR') = 'needs_review',
      'A changed amount on a recovered capture must become a conflict');
    perform pg_temp.require_recovery(
      public.pilot_receive_razorpay_capture_v1('order_RecoveryAfter', 'pay_RecoveryAfter', 3199, 'INR') = 'needs_review',
      'Exact conflict replay did not remain in review');
  end;
  $$;
  reset role;

  do $$
  begin
    perform pg_temp.require_recovery(
      (select count(*) from zooget_private.checkout_orders) = 2
      and (select count(*) from zooget_private.checkout_captures where disposition = 'confirmed') = 2
      and (select count(*) from zooget_private.checkout_captures where disposition = 'refund_required') = 1
      and (select count(*) from zooget_private.order_inventory_lots where quantity = 1) = 2
      and (select c.available_units from zooget_private.hub_catalog c
           where c.product_id = 'a8520200-0000-4000-8000-000000000001') = 18
      and (select count(*) from zooget_private.pilot_razorpay_capture_receipts) = 3
      and (select count(*) from zooget_private.pilot_razorpay_capture_receipt_conflicts) = 1
      and exists (
        select 1 from zooget_private.pilot_razorpay_capture_receipts r
        join zooget_private.checkout_captures c using (provider_payment_id)
        join zooget_private.checkout_orders o on o.reservation_id = c.reservation_id
        where r.provider_payment_id = 'pay_RecoveryAfter' and r.state = 'acknowledged'
          and c.disposition = 'confirmed' and r.amount_paise = 3200 and c.amount_paise = 3200
          and o.subtotal_paise = 2500
      )
      and exists (
        select 1 from zooget_private.pilot_razorpay_capture_receipts r
        join zooget_private.pilot_payment_review_cases k using (provider_payment_id)
        join zooget_private.pilot_payment_review_summary s using (case_id)
        where r.provider_payment_id = 'pay_RecoveryLate' and r.state = 'refund_required'
          and s.status = 'refund_required' and s.can_refund and s.amount_paise = 3200
          and not exists (select 1 from zooget_private.checkout_orders o where o.reservation_id = r.reservation_id)
      )
      and not exists (select 1 from zooget_private.pilot_capture_refunds)
      and exists (
        select 1 from zooget_private.checkout_payments p join pilot_recovery_buyers b on b.reservation_id = p.reservation_id
        where b.slot = 4 and p.provider_order_id is null
          and not exists (select 1 from zooget_private.checkout_captures c where c.reservation_id = p.reservation_id)
      )
      and not public.storefront_checkout_status_v1('ramanathapuram-city-center'),
      'Recovery changed payment identity, amounts, stock, refund disposition or the checkout pause');
  end;
  $$;
  commit;

  select jsonb_build_object(
    'pre_snapshot_order_fingerprint', encode(sha256(convert_to(s.order_id::text, 'UTF8')), 'hex'),
    'orders', (select count(*) from zooget_private.checkout_orders),
    'confirmed_captures', (select count(*) from zooget_private.checkout_captures where disposition = 'confirmed'),
    'confirmed_paid_paise', (select sum(amount_paise) from zooget_private.checkout_captures where disposition = 'confirmed'),
    'refund_review_captures', (select count(*) from zooget_private.checkout_captures where disposition = 'refund_required'),
    'refund_review_paise', (select sum(amount_paise) from zooget_private.checkout_captures where disposition = 'refund_required'),
    'refund_submissions', (select count(*) from zooget_private.pilot_capture_refunds),
    'remaining_stock', (select c.available_units from zooget_private.hub_catalog c
                        where c.product_id = 'a8520200-0000-4000-8000-000000000001'),
    'conflict_rows', (select count(*) from zooget_private.pilot_razorpay_capture_receipt_conflicts),
    'outage_rolled_back', true,
    'receipt_owner_boundary_verified', true,
    'checkout_paused', true
  ) from pilot_recovery_saved s;
\endif
