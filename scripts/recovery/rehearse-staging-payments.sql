\set ON_ERROR_STOP on
begin;
set local plpgsql.check_asserts = on;
select set_config('zooget.recovery_stage_payment_phase', :'recovery_payment_phase', true) as phase \gset
select :'phase' = 'seed' as seed \gset

do $$
declare
  v_phase text := current_setting('zooget.recovery_stage_payment_phase');
begin
  if current_user <> 'postgres' or current_setting('listen_addresses') <> '' or inet_server_addr() is not null
    or zooget_private.production_pilot_is_designated()
    or not ((v_phase in ('seed', 'source') and current_database() = 'zooget_recovery_source')
      or (v_phase = 'restore' and current_database() = 'zooget_recovery_target')) then
    raise exception 'The staged payment fixture requires the isolated local recovery database';
  end if;
end;
$$;

\if :seed

insert into auth.users (id) values
  ('c3000000-0000-4000-8000-000000000001'), ('c3000000-0000-4000-8000-000000000002'),
  ('c3000000-0000-4000-8000-000000000003');
insert into zooget_private.staging_checkout_testers (user_id) values
  ('c3000000-0000-4000-8000-000000000001'), ('c3000000-0000-4000-8000-000000000002'),
  ('c3000000-0000-4000-8000-000000000003');

update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('c3100000-0000-4000-8000-000000000001', 'restore-staging-fixture', 'Rehearsal rice', 'சோதனை அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values ('ramanathapuram-city-center', 'c3100000-0000-4000-8000-000000000001', 2500, 10, true);

create temporary table restore_staging_holds (
  label text primary key, customer uuid not null, reservation_id uuid not null
);
grant insert on restore_staging_holds to authenticated;
grant select on restore_staging_holds to service_role;
set local role authenticated;
do $$
declare
  v_fixture record;
begin
  for v_fixture in
    select * from (values
      ('Archived', 'c3000000-0000-4000-8000-000000000001'::uuid),
      ('Pending', 'c3000000-0000-4000-8000-000000000002'::uuid),
      ('Late', 'c3000000-0000-4000-8000-000000000003'::uuid)
    ) f(label, customer)
  loop
    perform set_config('request.jwt.claim.sub', v_fixture.customer::text, true);
    insert into restore_staging_holds
      select v_fixture.label, v_fixture.customer, r.reservation_id
      from public.reserve_checkout_v2(9.5, 78.5,
        '[{"product_id":"c3100000-0000-4000-8000-000000000001","quantity":1}]',
        gen_random_uuid(), 'Synthetic recovery address', 'Synthetic recovery landmark') r;
  end loop;
end;
$$;
set local role service_role;
do $$
declare
  v_hold record;
begin
  for v_hold in select * from restore_staging_holds loop
    assert (select status from public.staging_razorpay_checkout_attempt_v1(
      v_hold.customer, v_hold.reservation_id, true)) = 'pending', 'Rehearsal checkout did not prepare';
    assert (select provider_order_id from public.bind_checkout_payment_v1(
      v_hold.customer, v_hold.reservation_id, 'order_RestoreStaging' || v_hold.label, 2500, 'INR'
    )) = 'order_RestoreStaging' || v_hold.label, 'Rehearsal checkout did not bind';
  end loop;
  assert public.enqueue_staging_razorpay_capture_v1('order_RestoreStagingArchived', 'pay_RestoreStagingArchived', 2500, 'INR')
    = 'queued', 'Initial capture did not queue';
end;
$$;
reset role;
do $$
begin
  assert (zooget_private.process_staging_razorpay_webhook_queue_v1(1)->>'acknowledged')::integer = 1,
    'Initial capture did not archive';
end;
$$;
set local role service_role;
do $$
begin
  assert public.enqueue_staging_razorpay_capture_v1('order_RestoreStagingPending', 'pay_RestoreStagingPending', 2500, 'INR')
    = 'queued', 'Second capture did not persist before the snapshot';
end;
$$;
reset role;
update zooget_private.checkout_reservations set released_at = clock_timestamp()
where id = (select reservation_id from restore_staging_holds where label = 'Late');
update zooget_private.hubs set checkout_enabled = false where slug = 'ramanathapuram-city-center';

\else

select set_config('zooget.recovery_expected_queue_id',
  (select (last_value + case when is_called then 1 else 0 end)::text
   from pgmq.q_zooget_staging_razorpay_capture_msg_id_seq), true) as expected_queue_id \gset

do $$
begin
  assert (select count(*) from zooget_private.checkout_orders) = 1, 'Snapshot did not retain exactly its one confirmed order';
  assert (select count(*) from pgmq.q_zooget_staging_razorpay_capture) = 1
    and (select count(*) from pgmq.a_zooget_staging_razorpay_capture) = 1, 'Queue and archive were not both restored';
  assert not exists (select 1 from zooget_private.checkout_captures where provider_payment_id = 'pay_RestoreStagingLate'),
    'Post-snapshot capture was present before reconciliation';
  assert not (select checkout_enabled from zooget_private.hubs where slug = 'ramanathapuram-city-center'),
    'Checkout must stay paused during reconciliation';
  assert not has_table_privilege('authenticated', 'pgmq.q_zooget_staging_razorpay_capture', 'SELECT')
    and not has_table_privilege('service_role', 'zooget_private.staging_razorpay_webhook_inbox', 'SELECT')
    and not has_function_privilege('anon', 'public.enqueue_staging_razorpay_capture_v1(text,text,bigint,text)', 'EXECUTE'),
    'Backup did not retain the queue access boundary';
  assert (zooget_private.process_staging_razorpay_webhook_queue_v1(1)->>'acknowledged')::integer = 1,
    'Restored pending capture did not settle while checkout was paused';
end;
$$;

set local role service_role;
do $$
begin
  assert public.enqueue_staging_razorpay_capture_v1('order_RestoreStagingPending', 'pay_RestoreStagingPending', 2500, 'INR')
    = 'acknowledged', 'Provider replay did not resolve to the existing capture';
  assert public.enqueue_staging_razorpay_capture_v1('order_RestoreStagingPending', 'pay_RestoreStagingPending', 2500, 'INR')
    = 'acknowledged', 'Repeated provider delivery did not resolve to the existing capture';
  assert public.enqueue_staging_razorpay_capture_v1('order_RestoreStagingLate', 'pay_RestoreStagingLate', 2500, 'INR')
    = 'queued', 'Post-snapshot late evidence was not recorded';
end;
$$;
reset role;
do $$
begin
  assert (zooget_private.process_staging_razorpay_webhook_queue_v1(1)->>'refund_required')::integer = 1,
    'Post-snapshot late capture should require refund review';
  assert (zooget_private.process_staging_razorpay_webhook_queue_v1(1)->>'claimed')::integer = 0,
    'Queue retained work after exact reconciliation';
  assert (select count(*) from zooget_private.checkout_orders) = 2
    and (select count(*) from zooget_private.checkout_captures) = 3
    and (select available_units from zooget_private.hub_catalog where product_id = 'c3100000-0000-4000-8000-000000000001') = 8,
    'Payment replay did not conserve inventory and the recovered ledger';
  assert (select count(*) from pgmq.a_zooget_staging_razorpay_capture) = 3
    and (select max(msg_id) from pgmq.a_zooget_staging_razorpay_capture) =
      current_setting('zooget.recovery_expected_queue_id')::bigint,
    'New receipt did not get the next queue sequence ID';
end;
$$;
select jsonb_build_object(
  'orders', (select count(*) from zooget_private.checkout_orders),
  'captures', (select count(*) from zooget_private.checkout_captures),
  'confirmedPaise', (select sum(amount_paise) from zooget_private.checkout_captures where disposition = 'confirmed'),
  'refundRequiredPaise', (select sum(amount_paise) from zooget_private.checkout_captures where disposition = 'refund_required'),
  'availableUnits', (select available_units from zooget_private.hub_catalog where product_id = 'c3100000-0000-4000-8000-000000000001'),
  'archivedQueueEntries', (select count(*) from pgmq.a_zooget_staging_razorpay_capture),
  'lastArchivedMessageId', (select max(msg_id) from pgmq.a_zooget_staging_razorpay_capture)
);

\endif
commit;
