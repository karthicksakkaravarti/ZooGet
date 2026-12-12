begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(40);

select ok(
  (select bool_and(has_function_privilege('service_role', sig, 'EXECUTE')
    and not has_function_privilege('authenticated', sig, 'EXECUTE')
    and not has_function_privilege('anon', sig, 'EXECUTE'))
  from (values ('public.staging_hub_item_refund_v1(uuid,uuid,uuid,uuid,integer,text)'),
    ('public.record_staging_item_refund_v1(uuid,text,text,bigint,text)')) as f(sig)),
  'Only the Edge service can claim and record provider refunds'
);
select ok(
  (select bool_and(has_function_privilege('authenticated', sig, 'EXECUTE')
    and not has_function_privilege('anon', sig, 'EXECUTE')
    and not has_function_privilege('service_role', sig, 'EXECUTE'))
  from (values ('public.customer_orders_v5()'), ('public.hub_item_refund_orders_v1(text)')) as f(sig)),
  'Order and admin reads require an authenticated caller'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'zooget_private.checkout_order_item_refunds'::regclass)
  and not has_table_privilege('authenticated', 'zooget_private.checkout_order_item_refunds', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.checkout_order_item_refunds', 'UPDATE'),
  'The item refund ledger has RLS and is inaccessible directly'
);

insert into auth.users (id)
select ('17000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid
from generate_series(1, 9) as s(i);

update zooget_private.hubs set enabled = true, checkout_enabled = true where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center', extensions.st_geomfromtext('POLYGON((78 9, 79 9, 79 10, 78 10, 78 9))', 4326), true);
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values
  ('27000000-0000-4000-8000-000000000001', 'item-refund-test-rice', 'Rice', 'அரிசி', '1 kg', 'pantry', true),
  ('27000000-0000-4000-8000-000000000002', 'item-refund-test-salt', 'Salt', 'உப்பு', '500 g', 'pantry', true),
  ('27000000-0000-4000-8000-000000000003', 'item-refund-test-cheap', 'Sample', 'மாதிரி', '1 bag', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values
  ('ramanathapuram-city-center', '27000000-0000-4000-8000-000000000001', 2500, 20, true),
  ('ramanathapuram-city-center', '27000000-0000-4000-8000-000000000002', 700, 20, true),
  ('ramanathapuram-city-center', '27000000-0000-4000-8000-000000000003', 50, 20, true);

insert into zooget_private.staging_checkout_testers (user_id)
select u.id from auth.users as u where u.id between
  '17000000-0000-4000-8000-000000000001' and '17000000-0000-4000-8000-000000000006';
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active, display_name)
values
  ('ramanathapuram-city-center', '17000000-0000-4000-8000-000000000007', 'picker', true, 'Picker'),
  ('ramanathapuram-city-center', '17000000-0000-4000-8000-000000000008', 'admin', true, 'Admin'),
  ('ramanathapuram-city-center', '17000000-0000-4000-8000-000000000009', 'rider', true, 'Rider');

create temporary table item_refund_orders (label text primary key, id uuid not null, owner_id uuid not null);
create temporary table item_refund_results (label text primary key, result jsonb not null);
grant select on item_refund_orders to authenticated, service_role;
grant select, insert on item_refund_results to service_role;

do $$
declare
  v_fixture record;
  v_owner uuid;
  v_order uuid;
  v_hold record;
begin
  for v_fixture in select * from (values
    ('Delivered', 1), ('Full', 2), ('Unstarted', 3), ('Live', 4), ('Simulated', 5), ('Cancelled', 6)
  ) as f(label, n) loop
    v_owner := ('17000000-0000-4000-8000-' || lpad(v_fixture.n::text, 12, '0'))::uuid;
    perform set_config('request.jwt.claim.sub', v_owner::text, true);
    select * into strict v_hold from public.reserve_checkout_v2(
      9.5, 78.5,
      case when v_fixture.label = 'Delivered' then
        '[{"product_id":"27000000-0000-4000-8000-000000000001","quantity":2},
          {"product_id":"27000000-0000-4000-8000-000000000002","quantity":1},
          {"product_id":"27000000-0000-4000-8000-000000000003","quantity":1}]'::jsonb
      else '[{"product_id":"27000000-0000-4000-8000-000000000001","quantity":1}]'::jsonb end,
      gen_random_uuid(), '20 Main Road', 'Clock tower'
    );

    if v_fixture.label = 'Simulated' then
      select o.order_id into strict v_order from public.place_staging_test_order_v1(v_owner, v_hold.reservation_id) as o;
    elsif v_fixture.label = 'Live' then
      perform * from public.prepare_checkout_payment_v1(v_owner, v_hold.reservation_id);
      perform * from public.bind_checkout_payment_v1(v_owner, v_hold.reservation_id,
        'order_ItemLive', v_hold.subtotal_paise, 'INR');
      select o.order_id into strict v_order from public.record_checkout_capture_v1(
        'order_ItemLive', 'pay_ItemLive', v_hold.subtotal_paise, 'INR') as o;
    else
      perform * from public.staging_razorpay_checkout_attempt_v1(v_owner, v_hold.reservation_id, true);
      perform * from public.bind_checkout_payment_v1(v_owner, v_hold.reservation_id,
        'order_Item' || v_fixture.label, v_hold.subtotal_paise, 'INR');
      select o.order_id into strict v_order from public.record_staging_razorpay_capture_v1(
        'order_Item' || v_fixture.label, 'pay_Item' || v_fixture.label, v_hold.subtotal_paise, 'INR') as o;
    end if;
    if v_fixture.label = 'Cancelled' then
      perform * from public.staging_order_cancellation_v1(v_owner, v_order, true);
    elsif v_fixture.label <> 'Unstarted' then
      update zooget_private.checkout_orders set status = 'delivered',
        rider_id = '17000000-0000-4000-8000-000000000009' where id = v_order;
    end if;
    insert into item_refund_orders values (v_fixture.label, v_order, v_owner);
  end loop;
end;
$$;

update zooget_private.hub_catalog set price_paise = 9999 where product_id = '27000000-0000-4000-8000-000000000001';
create temporary table item_refund_inventory_before as
select product_id, available_units from zooget_private.hub_catalog where product_id in (
  '27000000-0000-4000-8000-000000000001', '27000000-0000-4000-8000-000000000002', '27000000-0000-4000-8000-000000000003'
);

-- Generate stable test inputs while exercising the real service endpoint with the service role.
create function pg_temp.claim(p_label text, p_request integer, p_product integer, p_quantity integer, p_reason text,
  p_actor integer default 8)
returns jsonb
language sql
as $$
  select to_jsonb(r) from item_refund_orders as o
  cross join lateral public.staging_hub_item_refund_v1(
    ('17000000-0000-4000-8000-' || lpad(p_actor::text, 12, '0'))::uuid,
    o.id, ('37000000-0000-4000-8000-' || lpad(p_request::text, 12, '0'))::uuid,
    ('27000000-0000-4000-8000-' || lpad(p_product::text, 12, '0'))::uuid,
    p_quantity, p_reason
  ) as r where o.label = p_label;
$$;

create function pg_temp.record_refund(p_label text, p_provider_id text, p_status text)
returns jsonb
language sql
as $$
  select to_jsonb(r) from item_refund_results as f
  cross join lateral public.record_staging_item_refund_v1(
    (f.result->>'refund_id')::uuid,
    f.result->>'provider_payment_id', p_provider_id, (f.result->>'amount_paise')::bigint, p_status
  ) as r where f.label = p_label;
$$;

set local role service_role;
select throws_ok($$select pg_temp.claim('Delivered', 1, 1, 1, 'missing', 1)$$,
  'P0001', 'forbidden', 'An order owner cannot issue a staff item refund');
select throws_ok($$select pg_temp.claim('Delivered', 1, 1, 1, 'missing', 7)$$,
  'P0001', 'forbidden', 'A picker cannot issue an item refund');
select throws_ok($$select pg_temp.claim('Delivered', 1, null, null, null)$$,
  'P0001', 'refund_not_found', 'Reading an unknown request never creates a refund');
select throws_ok($$select pg_temp.claim('Delivered', 1, 1, 0, 'missing')$$,
  'P0001', 'invalid_request', 'Refund quantity must be positive');
select throws_ok($$select pg_temp.claim('Delivered', 1, 1, 1, 'other')$$,
  'P0001', 'invalid_request', 'Refund reasons are a closed set');
select throws_ok($$select pg_temp.claim('Unstarted', 1, 1, 1, 'missing')$$,
  'P0001', 'not_refundable', 'An order must be delivered');
select throws_ok($$select pg_temp.claim('Cancelled', 1, 1, 1, 'missing')$$,
  'P0001', 'not_refundable', 'A cancelled order cannot also claim an item refund');
select throws_ok($$select pg_temp.claim('Live', 1, 1, 1, 'missing')$$,
  'P0001', 'not_refundable', 'A live capture cannot enter the Test Mode refund flow');
select throws_ok($$select pg_temp.claim('Simulated', 1, 1, 1, 'missing')$$,
  'P0001', 'not_refundable', 'A no-charge order does not have a refundable capture');
select throws_ok($$select pg_temp.claim('Full', 1, 1, 1, 'missing')$$,
  'P0001', 'refund_amount_exceeded', 'A single item refund cannot equal the complete order amount');
select throws_ok($$select pg_temp.claim('Delivered', 1, 3, 1, 'missing')$$,
  'P0001', 'refund_amount_too_small', 'A refund must meet the provider minimum');
select throws_ok($$select pg_temp.claim('Delivered', 1, 4, 1, 'missing')$$,
  'P0001', 'refund_quantity_exceeded', 'An item outside the order cannot be refunded');
select throws_ok($$select pg_temp.claim('Delivered', 1, 1, 3, 'missing')$$,
  'P0001', 'refund_quantity_exceeded', 'A refund cannot exceed the original item quantity');

insert into item_refund_results values ('rice', pg_temp.claim('Delivered', 1, 1, 1, 'missing'));
select ok((select result->>'status' = 'pending' and result->>'amount_paise' = '2500'
  and result->>'reason' = 'missing' and result->>'provider_payment_id' = 'pay_ItemDelivered'
  and result->'provider_refund_id' = 'null'::jsonb
  and result->>'refund_receipt' = 'ZG-I-' || replace(result->>'refund_id', '-', '')
  from item_refund_results where label = 'rice'),
  'The immutable item price sets the pending amount and the request has a stable provider reference');
select is(pg_temp.claim('Delivered', 1, 1, 1, 'missing'),
  (select result from item_refund_results where label = 'rice'), 'Identical retries reuse the durable claim');
select is(pg_temp.claim('Delivered', 1, null, null, null),
  (select result from item_refund_results where label = 'rice'), 'Status retries recover the same durable claim');
select throws_ok($$select pg_temp.claim('Delivered', 1, 1, 1, 'damaged')$$,
  'P0001', 'request_conflict', 'Changing the reason on an existing request conflicts');
select throws_ok($$select pg_temp.claim('Delivered', 1, 2, 1, 'missing')$$,
  'P0001', 'request_conflict', 'Changing the item on an existing request conflicts');
select throws_ok($$select pg_temp.claim('Delivered', 2, 2, 1, 'damaged')$$,
  'P0001', 'refund_in_progress', 'A different request must wait for the active refund to settle');
select throws_ok($$select r.* from item_refund_results as f
  cross join lateral public.record_staging_item_refund_v1(
    (f.result->>'refund_id')::uuid, 'pay_ItemLive', 'rfnd_ItemRice', 2500, 'processed'
  ) as r where f.label = 'rice'$$,
  'P0001', 'refund_mismatch', 'The recorded provider payment must match the authorized capture');
select throws_ok($$select r.* from item_refund_results as f
  cross join lateral public.record_staging_item_refund_v1(
    (f.result->>'refund_id')::uuid, 'pay_ItemDelivered', 'rfnd_ItemRice', 2499, 'processed'
  ) as r where f.label = 'rice'$$,
  'P0001', 'refund_mismatch', 'The recorded provider amount must exactly match the claim');
select is(pg_temp.record_refund('rice', 'rfnd_ItemRice', 'pending')->>'provider_refund_id',
  'rfnd_ItemRice', 'A pending provider refund binds its identifier');
select throws_ok($$select pg_temp.record_refund('rice', 'rfnd_ItemWrong', 'processed')$$,
  'P0001', 'refund_mismatch', 'A different provider refund cannot take over the claim');
select is(pg_temp.record_refund('rice', 'rfnd_ItemRice', 'processed')->>'status',
  'processed', 'A matched provider refund can settle the claim');
select is(pg_temp.record_refund('rice', 'rfnd_ItemRice', 'pending')->>'status',
  'processed', 'A stale result cannot downgrade the processed state');
select throws_ok($$select pg_temp.claim('Delivered', 3, 1, 2, 'missing')$$,
  'P0001', 'refund_quantity_exceeded', 'Processed units reduce the remaining refundable quantity');

insert into item_refund_results values ('salt-failed', pg_temp.claim('Delivered', 2, 2, 1, 'damaged'));
select is(pg_temp.record_refund('salt-failed', 'rfnd_ItemSaltFailed', 'failed')->>'status',
  'failed', 'An authoritative failed refund records its terminal state');
select is(pg_temp.record_refund('salt-failed', 'rfnd_ItemSaltFailed', 'pending')->>'status',
  'failed', 'A stale result cannot downgrade the failed state');
insert into item_refund_results values ('salt-retry', pg_temp.claim('Delivered', 4, 2, 1, 'damaged'));
select is(pg_temp.record_refund('salt-retry', 'rfnd_ItemSaltRetry', 'processed')->>'status',
  'processed', 'A failed claim releases enough quantity and amount for a new request');
reset role;

select is((select status from zooget_private.checkout_orders as o
    where o.id = (select id from item_refund_orders where label = 'Delivered')),
  'delivered', 'A delivered order remains delivered across item refunds');
select ok(not exists (
  select 1 from item_refund_inventory_before as b join zooget_private.hub_catalog as c using (product_id)
  where b.available_units is distinct from c.available_units
), 'Missing and damaged item refunds never change available inventory');

set local request.jwt.claim.sub = '17000000-0000-4000-8000-000000000001';
set local role authenticated;
select ok((select status = 'delivered' and delivery_address = '{"address_line":"20 Main Road","landmark":"Clock tower"}'::jsonb
  and jsonb_array_length(item_refunds) = 3 and item_refunds @> '[{"status":"processed","amount_paise":2500}]'::jsonb
  and not exists (select 1 from jsonb_array_elements(item_refunds) as r
    where r ?| array['provider_refund_id', 'provider_payment_id', 'refund_receipt', 'request_id', 'reason'])
  from public.customer_orders_v5()), 'The owner sees item refund statuses and amounts without staff or provider metadata');
select ok((select not (to_jsonb(o) ? 'item_refunds') from public.customer_orders_v4() as o),
  'Older customer order responses retain their prior shape');
select throws_ok($$select public.hub_item_refund_orders_v1('ramanathapuram-city-center')$$,
  'P0001', 'forbidden', 'A customer cannot read the hub refund queue');

set local request.jwt.claim.sub = '17000000-0000-4000-8000-000000000004';
select is((select item_refunds from public.customer_orders_v5()), '[]'::jsonb,
  'A second customer cannot see the first customer item refunds');

set local request.jwt.claim.sub = '17000000-0000-4000-8000-000000000008';
select ok((select jsonb_array_length(r) = 2
  and exists (select 1 from jsonb_array_elements(r) as o where
    o->>'order_id' = (select id::text from item_refund_orders where label = 'Delivered')
    and jsonb_array_length(o->'item_refunds') = 3
    and not (o ?| array['delivery_address', 'user_id', 'rider_id'])
    and not exists (select 1 from jsonb_array_elements(o->'item_refunds') as r
      where r ?| array['provider_refund_id', 'provider_payment_id', 'refund_receipt', 'actor_id']))
  from public.hub_item_refund_orders_v1('ramanathapuram-city-center') as r),
  'An admin sees only eligible Test Mode orders and their refund audit without addresses or provider details');
select throws_ok($$select public.hub_item_refund_orders_v1('different-hub')$$,
  'P0001', 'forbidden', 'City-center admin cannot read another hub refund ledger');
reset role;

select * from finish();
rollback;
