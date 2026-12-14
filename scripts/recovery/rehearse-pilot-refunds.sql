\set ON_ERROR_STOP on
\set QUIET on
\pset format unaligned
\pset tuples_only on
\if :{?recovery_refund_phase}
\else
  \set recovery_refund_phase unknown
\endif
\if :{?recovery_refund_evidence}
\else
  \set recovery_refund_evidence null
\endif

begin;
set local statement_timeout = '20s';
select set_config('zooget.recovery_refund_phase', :'recovery_refund_phase', true) as phase \gset
select :'recovery_refund_phase' = 'seed' as seed, :'recovery_refund_phase' = 'replay' as replay \gset

do $$
declare
  phase text := current_setting('zooget.recovery_refund_phase');
begin
  if session_user <> 'postgres' or current_user <> 'postgres' or inet_server_addr() is not null
    or current_setting('listen_addresses') <> '' or phase not in ('seed', 'after', 'replay')
    or exists (select 1 from pg_extension where extname in ('pg_cron', 'pg_net', 'wrappers'))
    or current_database() <> (case when phase = 'replay' then 'zooget_recovery_refunds_target'
                                   else 'zooget_recovery_refunds_source' end) then
    raise exception 'Refund recovery requires the isolated refund source or restored target';
  end if;
end;
$$;

-- Model a verified staff session only inside the disposable recovery fixture.
set local request.jwt.claims = '{"aal":"aal2"}';

create temporary table refund_fixture (
  kind text primary key, buyer uuid not null, units integer not null, paid_paise bigint not null, refund_paise bigint not null,
  provider_order_id text not null, provider_payment_id text not null, provider_refund_id text not null,
  reservation_id uuid, quote_id uuid, order_id uuid, case_id uuid
);
insert into refund_fixture (kind, buyer, units, paid_paise, refund_paise, provider_order_id, provider_payment_id, provider_refund_id)
select kind, buyer::uuid, units, paid, refund, 'order_RefundRecovery' || suffix, 'pay_RefundRecovery' || suffix,
  'rfnd_RefundRecovery' || suffix
from (values
  ('cancelled_order', 'a8530000-0000-4000-8000-000000000001', 1, 3200, 3200, 'Cancel'),
  ('order_item', 'a8530000-0000-4000-8000-000000000002', 2, 5720, 2520, 'Item'),
  ('late_capture', 'a8530000-0000-4000-8000-000000000003', 1, 3200, 3200, 'Late'),
  ('safety_cancelled_order', 'a8530000-0000-4000-8000-000000000007', 1, 3200, 3200, 'Safety')
) f(kind, buyer, units, paid, refund, suffix);
grant select on refund_fixture to authenticated, service_role;
grant update (reservation_id, quote_id) on refund_fixture to authenticated;

create function pg_temp.refund_require(assertion boolean, message text)
returns void language plpgsql as $$
begin
  if assertion is not true then raise exception using message = message; end if;
end;
$$;

create function pg_temp.refund_fixture_id(suffix text) returns uuid language sql immutable as $$
  select ('a8530000-0000-4000-8000-' || lpad(suffix, 12, '0'))::uuid;
$$;

\if :seed
  do $$
  begin
    if zooget_private.production_pilot_is_designated() or exists (select 1 from auth.users) then
      raise exception 'Refund recovery seed requires an empty synthetic database';
    end if;
    perform zooget_private.designate_production_pilot();
  end;
  $$;

  insert into auth.users (id, phone, phone_confirmed_at)
  select pg_temp.refund_fixture_id(n::text), '917' || lpad((538500000 + n)::text, 9, '0'), now()
  from generate_series(1, 8) n;
  insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name) values
    ('ramanathapuram-city-center', pg_temp.refund_fixture_id('4'), 'admin', true, null),
    ('ramanathapuram-city-center', pg_temp.refund_fixture_id('5'), 'picker', true, null),
    ('ramanathapuram-city-center', pg_temp.refund_fixture_id('5'), 'dispatcher', true, null),
    ('ramanathapuram-city-center', pg_temp.refund_fixture_id('6'), 'rider', true, 'Synthetic recovery rider'),
    ('ramanathapuram-city-center', pg_temp.refund_fixture_id('8'), 'admin', true, null);

  update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
  insert into zooget_private.service_zones (id, hub_slug, area, enabled)
  values (pg_temp.refund_fixture_id('11'), 'ramanathapuram-city-center',
    extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);
  update zooget_private.staging_checkout_window_policies set enforcement_enabled = true
  where hub_slug = 'ramanathapuram-city-center';
  insert into zooget_private.staging_checkout_windows (hub_slug, starts_at, ends_at, order_limit)
  values ('ramanathapuram-city-center', now() - interval '30 minutes', now() + interval '1 hour', 10);
  insert into zooget_private.pilot_checkout_policy (hub_slug, intake_enabled, zone_id, zone_revision, window_revision)
  select w.hub_slug, true, z.id, z.admin_revision, w.revision
  from zooget_private.staging_checkout_window_policies w
  join zooget_private.service_zones z on z.hub_slug = w.hub_slug where z.id = pg_temp.refund_fixture_id('11');
  insert into zooget_private.pilot_checkout_invites (user_id, valid_from, valid_until)
  select buyer, now() - interval '30 minutes', now() + interval '1 hour' from refund_fixture;

  insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
  values (pg_temp.refund_fixture_id('12'), 'refund-recovery-rice', 'Synthetic recovery rice', 'சோதனை அரிசி', '1 kg', 'pantry', true),
    (pg_temp.refund_fixture_id('15'), 'refund-recovery-dated', 'Synthetic dated stock', 'சோதனை இருப்பு', '1 kg', 'pantry', true);
  insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled, requires_lot_dates)
  values ('ramanathapuram-city-center', pg_temp.refund_fixture_id('12'), 2500, 10, true, false),
    ('ramanathapuram-city-center', pg_temp.refund_fixture_id('15'), 2500, 5, true, true);
  insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by)
  values (pg_temp.refund_fixture_id('13'), 'ramanathapuram-city-center', pg_temp.refund_fixture_id('12'),
    'REFUND-RECOVERY-LOT', 'Synthetic recovery supplier', 10, pg_temp.refund_fixture_id('4'));
  insert into zooget_private.inventory_lots (lot_id, hub_slug, product_id, lot_code, supplier, received_units, received_by,
    expiry_kind, printed_expiry, sell_through_on, date_evidence_reference, date_verified_at, date_verified_by)
  values (pg_temp.refund_fixture_id('16'), 'ramanathapuram-city-center', pg_temp.refund_fixture_id('15'),
    'REFUND-RECOVERY-DATED', 'Synthetic recovery supplier', 5, pg_temp.refund_fixture_id('4'), 'expiry',
    to_char((now() at time zone 'Asia/Kolkata')::date + 30, 'YYYY-MM-DD'), (now() at time zone 'Asia/Kolkata')::date + 1,
    'Synthetic printed date', now(), pg_temp.refund_fixture_id('4'));
  insert into zooget_private.pilot_pricing_policies
    (revision, hub_slug, delivery_fee_paise, delivery_included_tax_paise, delivery_additional_tax_paise, approval_reference)
  values (pg_temp.refund_fixture_id('14'), 'ramanathapuram-city-center', 650, 40, 30, 'Synthetic recovery pricing approval');
  insert into zooget_private.pilot_product_prices
    (pricing_revision, product_id, unit_price_paise, included_tax_paise, additional_tax_paise)
  values (pg_temp.refund_fixture_id('14'), pg_temp.refund_fixture_id('12'), 2500, 100, 20),
    (pg_temp.refund_fixture_id('14'), pg_temp.refund_fixture_id('15'), 2500, 100, 20);
  update zooget_private.pilot_pricing_policies set active = true where revision = pg_temp.refund_fixture_id('14');
  insert into zooget_private.pilot_order_cancellation_policies (approval_reference, approved_by, approved_at, active)
  values ('Synthetic recovery cancellation approval', pg_temp.refund_fixture_id('4'), now(), true);
  insert into zooget_private.pilot_item_refund_policies (approval_reference, approved_by, approved_at, allow_missing, active)
  values ('Synthetic recovery item refund approval', pg_temp.refund_fixture_id('4'), now(), true, true);
  insert into zooget_private.pilot_safety_cancellation_policies (approval_reference, approved_by, approved_at, active)
  values ('Synthetic recovery safety approval', pg_temp.refund_fixture_id('4'), now(), true);

  set local role authenticated;
  do $$
  declare
    f refund_fixture;
    held uuid;
    quoted uuid;
  begin
    for f in select * from refund_fixture loop
      perform set_config('request.jwt.claim.sub', f.buyer::text, true);
      select r.reservation_id into strict held from public.reserve_checkout_v2(9.5, 78.5,
        jsonb_build_array(jsonb_build_object(
          'product_id', pg_temp.refund_fixture_id(case when f.kind = 'safety_cancelled_order' then '15' else '12' end),
          'quantity', f.units)),
        gen_random_uuid(), 'Synthetic recovery address', 'Synthetic recovery landmark') r;
      quoted := (public.customer_checkout_quote_v1(held)->>'quote_id')::uuid;
      perform pg_temp.refund_require((public.accept_checkout_quote_v1(held, quoted)->>'payable_paise')::bigint = f.paid_paise,
        'Synthetic paid order did not receive its expected total');
      update refund_fixture set reservation_id = held, quote_id = quoted where kind = f.kind;
    end loop;
  end;
  $$;
  reset role;

  set local role service_role;
  do $$
  declare
    f refund_fixture;
    bound record;
  begin
    for f in select * from refund_fixture loop
      perform 1 from public.pilot_checkout_payment_attempt_v1(f.buyer, f.reservation_id, f.quote_id, true);
      select * into strict bound from public.pilot_bind_checkout_payment_v1(f.buyer, f.reservation_id, f.quote_id, f.provider_order_id);
      perform pg_temp.refund_require(bound.status = 'pending' and bound.provider_order_id = f.provider_order_id
        and bound.amount_paise = f.paid_paise and bound.currency = 'INR', 'Synthetic provider binding changed its accepted quote');
    end loop;
  end;
  $$;
  reset role;

  set local role authenticated;
  do $$
  declare
    f refund_fixture;
  begin
    select * into strict f from refund_fixture where kind = 'late_capture';
    perform set_config('request.jwt.claim.sub', f.buyer::text, true);
    perform pg_temp.refund_require(public.release_checkout_v1(f.reservation_id), 'Late refund fixture hold could not be released');
  end;
  $$;
  reset role;

  set constraints zooget_private.register_pilot_payment_receipt_case immediate;
  set local role service_role;
  do $$
  declare
    f refund_fixture;
  begin
    for f in select * from refund_fixture loop
      perform pg_temp.refund_require(public.pilot_receive_razorpay_capture_v1(
          f.provider_order_id, f.provider_payment_id, f.paid_paise, 'INR') =
        case when f.kind = 'late_capture' then 'refund_required' else 'acknowledged' end,
        'Synthetic capture did not produce the expected paid order or late review case');
    end loop;
  end;
  $$;
  reset role;
\endif

update refund_fixture f set reservation_id = r.id, quote_id = q.quote_id, order_id = o.id, case_id = k.case_id
from zooget_private.checkout_reservations r
join zooget_private.pilot_checkout_quotes q on q.reservation_id = r.id
join zooget_private.checkout_payments p on p.reservation_id = r.id and p.pilot_quote_id = q.quote_id
join zooget_private.checkout_captures c on c.reservation_id = r.id
join zooget_private.pilot_payment_review_cases k using (provider_payment_id)
left join zooget_private.checkout_orders o on o.reservation_id = r.id
where r.user_id = f.buyer and f.provider_order_id = p.provider_order_id and f.provider_payment_id = c.provider_payment_id
  and c.amount_paise = f.paid_paise and p.amount_paise = f.paid_paise and q.payable_paise = f.paid_paise
  and q.accepted_at is not null and p.currency = 'INR' and c.currency = 'INR' and not p.razorpay_test
  and ((f.kind = 'late_capture' and c.disposition = 'refund_required' and o.id is null)
    or (f.kind <> 'late_capture' and c.disposition = 'confirmed' and o.id is not null));
do $$
begin
  perform pg_temp.refund_require((select count(*) from refund_fixture where case_id is not null) = 4,
    'The refund fixture lacks its original captures, orders or review cases');
end;
$$;

\if :seed
  update zooget_private.pilot_checkout_policy set intake_enabled = false where hub_slug = 'ramanathapuram-city-center';
  update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';

  set local role authenticated;
  do $$
  declare
    f refund_fixture;
    staff constant uuid := pg_temp.refund_fixture_id('5');
    rider constant uuid := pg_temp.refund_fixture_id('6');
    pin text;
  begin
    for f in select * from refund_fixture where kind in ('order_item', 'safety_cancelled_order') loop
      perform set_config('request.jwt.claim.sub', staff::text, true);
      perform pg_temp.refund_require((select status from public.advance_order_fulfillment_v1(
        f.order_id, 'start_picking', gen_random_uuid(), null, null)) = 'picking', 'The picker could not start a recovery order');
      perform public.confirm_pilot_picked_lot_v1(f.order_id,
        pg_temp.refund_fixture_id(case when f.kind = 'order_item' then '12' else '15' end),
        case when f.kind = 'order_item' then 'REFUND-RECOVERY-LOT' else 'REFUND-RECOVERY-DATED' end);
      perform pg_temp.refund_require((select status from public.advance_order_fulfillment_v1(
        f.order_id, 'pack', gen_random_uuid(), null, null)) = 'packed', 'Packing lacked the exact lot confirmation');
      perform pg_temp.refund_require((select status from public.advance_order_fulfillment_v1(
        f.order_id, 'assign_rider', gen_random_uuid(), rider, null)) = 'packed', 'The dispatcher could not assign a recovery order');
      perform pg_temp.refund_require((select status from public.advance_order_fulfillment_v1(
        f.order_id, 'dispatch', gen_random_uuid(), null, null)) = 'out_for_delivery', 'The dispatcher could not dispatch a recovery order');
      perform set_config('request.jwt.claim.sub', f.buyer::text, true);
      pin := public.get_order_delivery_pin_v1(f.order_id);
      perform pg_temp.refund_require(pin ~ '^[0-9]{6}$', 'The dispatched fixture did not receive a valid PIN');
      if f.kind = 'order_item' then
        perform set_config('request.jwt.claim.sub', rider::text, true);
        perform pg_temp.refund_require((select status from public.advance_order_fulfillment_v1(
          f.order_id, 'deliver', gen_random_uuid(), null, pin)) = 'delivered', 'The rider could not confirm the item order handoff');
      end if;
    end loop;
  end;
  $$;
  reset role;

  -- Simulate the India-time cutoff after dispatch without waiting overnight.
  update zooget_private.inventory_lots set sell_through_on = (clock_timestamp() at time zone 'Asia/Kolkata')::date - 1
  where lot_id = pg_temp.refund_fixture_id('16');

  set local role service_role;
  do $$
  declare
    f refund_fixture;
    admin constant uuid := pg_temp.refund_fixture_id('4');
    prepared record;
    authorized record;
  begin
    select * into strict f from refund_fixture where kind = 'cancelled_order';
    select * into strict prepared from public.pilot_order_cancellation_v1(f.buyer, f.order_id, 'prepare');
    perform pg_temp.refund_require(prepared.should_submit and prepared.refund_status = 'pending'
      and prepared.amount_paise = f.refund_paise, 'Cancellation did not prepare the original full refund');
    select * into strict f from refund_fixture where kind = 'order_item';
    select * into strict prepared from public.pilot_item_refund_v1(admin, f.order_id, pg_temp.refund_fixture_id('21'),
      'prepare', pg_temp.refund_fixture_id('12'), 1, 'missing');
    perform pg_temp.refund_require(prepared.should_submit and prepared.refund_status = 'pending'
      and prepared.amount_paise = f.refund_paise and prepared.captured_amount_paise = f.paid_paise,
      'Partial refund did not use one unit of the original price and additional tax');
    select * into strict f from refund_fixture where kind = 'late_capture';
    select * into strict prepared from public.pilot_capture_refund_v1(admin, f.case_id, 'prepare',
      'Synthetic released hold', pg_temp.refund_fixture_id('22'));
    perform pg_temp.refund_require(prepared.should_submit and prepared.status = 'pending'
      and prepared.amount_paise = f.refund_paise, 'Late capture did not prepare the original full refund');
    select * into strict f from refund_fixture where kind = 'safety_cancelled_order';
    select * into strict prepared from public.pilot_safety_order_cancellation_v1(
      admin, f.order_id, 'prepare', pg_temp.refund_fixture_id('23'), 'Synthetic safety incident');
    select * into strict authorized from public.pilot_safety_order_cancellation_v1(
      admin, f.order_id, 'authorize', pg_temp.refund_fixture_id('23'), 'Synthetic safety incident');
    perform pg_temp.refund_require(prepared.should_submit and prepared.refund_status = 'pending'
      and prepared.amount_paise = f.refund_paise and prepared.refund_receipt = authorized.refund_receipt
      and prepared.attempt_id = authorized.attempt_id and authorized.should_submit and authorized.provider_refund_id is null,
      'The dispatched safety cancellation did not authorize one stable pending refund before the snapshot');
  end;
  $$;
  reset role;
  commit;
\else
  create function pg_temp.read_refund(f refund_fixture) returns jsonb language plpgsql as $$
  declare
    admin constant uuid := pg_temp.refund_fixture_id('4');
    found_refund record;
  begin
    case f.kind
      when 'cancelled_order' then
        select * into strict found_refund from public.pilot_order_cancellation_v1(f.buyer, f.order_id, 'status');
      when 'order_item' then
        select * into strict found_refund from public.pilot_item_refund_v1(admin, f.order_id, pg_temp.refund_fixture_id('21'),
          'status', null, null, null);
      when 'late_capture' then
        select * into strict found_refund from public.pilot_capture_refund_v1(admin, f.case_id, 'status', null, null);
      when 'safety_cancelled_order' then
        select * into strict found_refund from public.pilot_safety_order_cancellation_v1(
          pg_temp.refund_fixture_id('8'), f.order_id, 'status');
    end case;
    return to_jsonb(found_refund) - 'refund_status' || jsonb_build_object('status',
      coalesce(to_jsonb(found_refund)->'refund_status', to_jsonb(found_refund)->'status'));
  end;
  $$;

  create function pg_temp.record_refund(f refund_fixture, evidence jsonb, observed_status text) returns jsonb language plpgsql as $$
  declare
    admin constant uuid := pg_temp.refund_fixture_id('4');
    attempt uuid := (evidence->>'attempt_id')::uuid;
    provider_payment text := evidence->>'provider_payment_id';
    provider_order text := evidence->>'provider_order_id';
    provider_refund text := evidence->>'provider_refund_id';
    receipt text := evidence->>'refund_receipt';
    amount bigint := (evidence->>'amount_paise')::bigint;
    currency text := evidence->>'currency';
    reconciled record;
  begin
    case f.kind
      when 'cancelled_order' then
        select * into strict reconciled from public.record_pilot_order_refund_v1(f.buyer, f.order_id, attempt,
          provider_payment, provider_order, provider_refund, receipt, amount, currency, observed_status);
      when 'order_item' then
        select * into strict reconciled from public.record_pilot_item_refund_v1(admin, f.order_id, pg_temp.refund_fixture_id('21'),
          attempt, provider_payment, provider_order, provider_refund, receipt, amount, currency, observed_status);
      when 'late_capture' then
        select * into strict reconciled from public.record_pilot_capture_refund_v1(admin, f.case_id, attempt,
          provider_payment, provider_order, provider_refund, amount, currency, receipt, observed_status);
      when 'safety_cancelled_order' then
        select * into strict reconciled from public.record_pilot_safety_order_refund_v1(pg_temp.refund_fixture_id('8'),
          f.order_id, attempt, provider_payment, provider_order, provider_refund, receipt, amount, currency, observed_status);
    end case;
    return to_jsonb(reconciled) - 'refund_status' || jsonb_build_object('status',
      coalesce(to_jsonb(reconciled)->'refund_status', to_jsonb(reconciled)->'status'));
  end;
  $$;

  create function pg_temp.refund_evidence(f refund_fixture, state jsonb, provider_refund text, status text)
  returns jsonb language sql as $$
    select jsonb_build_object('kind', f.kind, 'order_id', f.order_id, 'case_id', f.case_id,
      'attempt_id', state->'attempt_id', 'refund_receipt', state->'refund_receipt', 'provider_payment_id', state->'provider_payment_id',
      'provider_order_id', state->'provider_order_id', 'provider_refund_id', provider_refund,
      'amount_paise', state->'amount_paise', 'currency', state->'currency', 'status', status);
  $$;

  create temporary table refund_outcomes (kind text primary key, evidence jsonb not null);
  grant select, insert on refund_outcomes to service_role;
  select set_config('zooget.recovery_refund_evidence', :'recovery_refund_evidence', true) as supplied \gset

  do $$
  begin
    perform pg_temp.refund_require(zooget_private.production_pilot_is_designated()
      and not public.storefront_checkout_status_v1('ramanathapuram-city-center')
      and (select count(*) from zooget_private.checkout_orders) = 3
      and (select count(*) from zooget_private.checkout_captures) = 4
      and (select count(*) from zooget_private.pilot_razorpay_capture_receipts) = 4
      and (select available_units from zooget_private.hub_catalog where product_id = pg_temp.refund_fixture_id('12')) = 8
      and not exists (select 1 from zooget_private.pilot_provider_refund_bindings),
      'Expected a paused checkout snapshot with three orders, stable stock and four pending refund attempts');
    perform pg_temp.refund_require((select o.status = 'cancelled' and o.rider_id = pg_temp.refund_fixture_id('6')
        and a.cancelled_by = pg_temp.refund_fixture_id('4') and a.safety_previous_status = 'out_for_delivery'
        and a.safety_incident_reference = 'Synthetic safety incident' and a.safety_policy_revision is not null
        and a.policy_revision is null and a.refund_status = 'pending' and a.provider_refund_id is null
        and t.picked_at is not null and t.lot_id = pg_temp.refund_fixture_id('16')
        and a.safety_lot_evidence @> jsonb_build_array(jsonb_build_object('lot_id', t.lot_id))
        and s.original_lot_id = t.lot_id and s.outcome = 'safety_withheld' and s.quantity = f.units
        and not exists (select 1 from zooget_private.order_delivery_challenges c where c.order_id = o.id)
      from refund_fixture f
      join zooget_private.checkout_orders o on o.id = f.order_id
      join zooget_private.pilot_order_cancellations a on a.order_id = o.id
      join zooget_private.order_inventory_lots t on t.order_id = o.id
      join zooget_private.pilot_order_cancellation_stock s on s.order_id = o.id and s.product_id = t.product_id
      where f.kind = 'safety_cancelled_order')
      and (select available_units from zooget_private.hub_catalog where product_id = pg_temp.refund_fixture_id('15')) = 4
      and not zooget_private.catalog_lot_date_available(
        'ramanathapuram-city-center', pg_temp.refund_fixture_id('15'), statement_timestamp()),
      'The restored safety order lost its incident, lot trace, withheld stock, or revoked handoff');
  end;
  $$;

  set local role service_role;
  do $$
  declare
    f refund_fixture;
    state jsonb;
    expected jsonb := '[]';
    evidence jsonb;
    entry jsonb;
    result jsonb;
    denied boolean;
  begin
    for f in select * from refund_fixture order by kind loop
      state := pg_temp.read_refund(f);
      perform pg_temp.refund_require(state->>'status' = 'pending' and state->>'attempt_id' is not null
        and state->>'refund_receipt' is not null and state->>'provider_refund_id' is null
        and state->'should_submit' = 'false'::jsonb and state->>'provider_payment_id' = f.provider_payment_id
        and state->>'provider_order_id' = f.provider_order_id and (state->>'amount_paise')::bigint = f.refund_paise
        and state->>'currency' = 'INR', 'Read-only refund status lost the original pending attempt or allowed submission');
      expected := expected || jsonb_build_array(pg_temp.refund_evidence(f, state, f.provider_refund_id, 'processed'));
    end loop;

    if current_setting('zooget.recovery_refund_phase') = 'replay' then
      evidence := current_setting('zooget.recovery_refund_evidence')::jsonb;
      perform pg_temp.refund_require(evidence = expected, 'Refund recovery evidence does not match the restored pending attempts');
    else
      evidence := expected;
    end if;

    for entry in select value from jsonb_array_elements(evidence) loop
      select * into strict f from refund_fixture where kind = entry->>'kind';
      state := pg_temp.read_refund(f);
      denied := false;
      begin
        perform pg_temp.record_refund(f, entry || jsonb_build_object('amount_paise', f.refund_paise - 1), 'processed');
      exception when raise_exception then
        if sqlerrm not in ('refund_conflict', 'refund_mismatch') then raise; end if;
        denied := true;
      end;
      perform pg_temp.refund_require(denied, 'The refund recorder accepted a changed amount');
      denied := false;
      begin
        perform pg_temp.record_refund(f, entry || jsonb_build_object('attempt_id', gen_random_uuid()), 'processed');
      exception when raise_exception then
        if sqlerrm not in ('refund_conflict', 'refund_mismatch') then raise; end if;
        denied := true;
      end;
      perform pg_temp.refund_require(denied and pg_temp.read_refund(f) = state,
        'Missing-attempt evidence was accepted or changed the restored attempt');
      result := pg_temp.record_refund(f, entry, entry->>'status');
      state := pg_temp.read_refund(f);
      perform pg_temp.refund_require(result = state and state->'should_submit' = 'false'::jsonb
        and pg_temp.refund_evidence(f, state, state->>'provider_refund_id', state->>'status') = entry,
        'Processed refund status did not retain its original receipt, identity and amount');
      perform pg_temp.refund_require(pg_temp.record_refund(f, entry, 'processed') = result
        and pg_temp.record_refund(f, entry, 'pending') = result,
        'Repeated or stale provider evidence changed the processed refund');
      insert into refund_outcomes values (f.kind, pg_temp.refund_evidence(f, state, state->>'provider_refund_id', state->>'status'));
    end loop;

    perform pg_temp.refund_require((select count(*) = 4 and bool_and(e.kind = 'refund' and e.verified
        and e.provider_payment_id = expected_refund.provider_payment_id and e.provider_order_id = expected_refund.provider_order_id
        and e.case_id = expected_refund.case_id and e.amount_paise = expected_refund.refund_paise and e.currency = 'INR')
      from public.pilot_settlement_evidence_v1(pg_temp.refund_fixture_id('4'), '{}'::text[],
        array(select provider_refund_id from refund_fixture)) e
      join refund_fixture expected_refund on expected_refund.provider_refund_id = e.provider_id),
      'Settlement could not verify all four original refunds');
  end;
  $$;
  reset role;

  set local role authenticated;
  do $$
  declare
    f refund_fixture;
    receipt jsonb;
  begin
    for f in select * from refund_fixture where order_id is not null loop
      perform set_config('request.jwt.claim.sub', f.buyer::text, true);
      receipt := public.customer_pilot_order_receipt_v1(f.order_id);
      perform pg_temp.refund_require((receipt->>'paid_total_paise')::bigint = f.paid_paise
        and (receipt->>'processed_refund_paise')::bigint = f.refund_paise
        and (receipt->>'pending_refund_paise')::bigint = 0
        and receipt->>'status' = case when f.kind = 'order_item' then 'delivered' else 'cancelled' end,
        'Customer receipt lost the original paid amount, processed refund or fulfillment state');
      if f.kind = 'safety_cancelled_order' then
        perform pg_temp.refund_require(public.get_order_delivery_pin_v1(f.order_id) is null,
          'The safety-cancelled owner could reveal a restored delivery PIN');
      end if;
      perform set_config('request.jwt.claim.sub', pg_temp.refund_fixture_id('3')::text, true);
      perform pg_temp.refund_require(public.customer_pilot_order_receipt_v1(f.order_id) is null,
        'An unrelated buyer could read a restored refund receipt');
    end loop;
  end;
  $$;
  reset role;

  do $$
  begin
    perform pg_temp.refund_require((select count(*) from zooget_private.checkout_orders) = 3
      and (select count(*) from zooget_private.checkout_captures) = 4
      and (select count(*) from zooget_private.pilot_razorpay_capture_receipts) = 4
      and (select available_units from zooget_private.hub_catalog where product_id = pg_temp.refund_fixture_id('12')) = 8
      and (select count(*) from zooget_private.pilot_order_cancellations) = 2
      and (select count(*) from zooget_private.pilot_item_refunds) = 1
      and (select count(*) from zooget_private.pilot_capture_refunds) = 1
      and (select count(*) from zooget_private.pilot_provider_refund_bindings b join refund_outcomes f
        on b.ledger = case when f.kind = 'safety_cancelled_order' then 'cancelled_order' else f.kind end
        and b.attempt_id = (f.evidence->>'attempt_id')::uuid
        and b.provider_refund_id = f.evidence->>'provider_refund_id') = 4
      and (select count(*) from zooget_private.pilot_provider_refund_bindings) = 4
      and (select count(*) from zooget_private.pilot_order_refund_events) = 5
      and (select count(*) from zooget_private.pilot_item_refund_events) = 2
      and (select count(*) from zooget_private.pilot_capture_refund_events) = 2
      and (select count(*) from zooget_private.pilot_order_cancellation_stock where outcome = 'restored' and quantity = 1) = 1
      and exists (select 1 from refund_fixture f join zooget_private.pilot_payment_review_summary s using (case_id)
        where f.kind = 'late_capture' and s.status = 'resolved' and not s.can_refund)
      and (select count(*) = 2 from refund_outcomes f
        join zooget_private.pilot_order_refund_events e on e.attempt_id = (f.evidence->>'attempt_id')::uuid
        where f.kind = 'safety_cancelled_order' and (
          (e.event_kind = 'safety_authorized' and e.actor_id = pg_temp.refund_fixture_id('4'))
          or (e.refund_status = 'processed' and e.actor_id = pg_temp.refund_fixture_id('8'))
        ))
      and (select available_units from zooget_private.hub_catalog where product_id = pg_temp.refund_fixture_id('15')) = 4
      and not exists (select 1 from refund_fixture f join zooget_private.order_delivery_challenges c using (order_id)
        where f.kind = 'safety_cancelled_order')
      and not public.storefront_checkout_status_v1('ramanathapuram-city-center'),
      'Refund reconciliation repeated stock or accounting changes, reopened checkout or left the late case unresolved');
  end;
  $$;
  commit;

  select jsonb_build_object('evidence', (select jsonb_agg(evidence order by kind) from refund_outcomes),
    'checks', jsonb_build_object('processedRefunds', 4, 'refundedPaise', 12120, 'remainingStock', 8,
      'providerBindings', 4, 'auditEvents', 9, 'settlementEvidenceVerified', true,
      'safetyOrderPinRevoked', true, 'safetyOrderStockWithheld', true, 'safetyRefundReconciledBySecondAdmin', true,
      'receiptOwnerBoundaryVerified', true, 'lateCaseResolved', true, 'staleAndExactReplaysStable', true,
      'changedAmountDenied', true, 'missingAttemptDenied', true, 'checkoutPaused', true, 'providerCalls', 0));
\endif
