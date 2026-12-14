begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select no_plan();

select ok(bool_and(has_function_privilege('authenticated', signature, 'EXECUTE')
  and not has_function_privilege('anon', signature, 'EXECUTE')
  and not has_function_privilege('service_role', signature, 'EXECUTE')),
  'Every aftercare RPC requires an authenticated caller')
from (values ('public.customer_order_receipt_v1(uuid)'), ('public.customer_open_order_support_v1(uuid,text,uuid)'),
  ('public.hub_order_support_v1(text,integer)'), ('public.resolve_order_support_v1(uuid)')) methods(signature);
select ok((select relrowsecurity from pg_class where oid = 'zooget_private.order_support_tickets'::regclass)
  and not has_table_privilege('authenticated', 'zooget_private.order_support_tickets', 'SELECT')
  and not has_table_privilege('service_role', 'zooget_private.order_support_tickets', 'UPDATE')
  and not has_table_privilege('authenticated', 'zooget_private.staging_receipt_orders', 'SELECT')
  and not has_table_privilege('authenticated', 'zooget_private.order_support_ticket_summary', 'SELECT'),
  'Private orders and ticket evidence cannot be read or changed directly');

insert into auth.users (id, email)
select ('15000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'aftercare-' || n || '@example.invalid'
from generate_series(1, 6) n;

insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('aftercare-other-hub', 'ramanathapuram', 'Other aftercare hub', 'மற்றொரு மையம்');
insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values ('65000000-0000-4000-8000-000000000001', 'aftercare-test-rice', 'Test rice', 'சோதனை அரிசி', '1 kg', 'pantry', true);
insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
values
  ('ramanathapuram-city-center', '65000000-0000-4000-8000-000000000001', 2500, 30, true),
  ('aftercare-other-hub', '65000000-0000-4000-8000-000000000001', 2500, 10, true);
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active) values
  ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000003', 'admin', true),
  ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000004', 'admin', false),
  ('ramanathapuram-city-center', '15000000-0000-4000-8000-000000000005', 'dispatcher', true),
  ('aftercare-other-hub', '15000000-0000-4000-8000-000000000006', 'admin', true);

create temporary table aftercare_orders as
with fixtures (n, mode, hub, status, captured_paise, disposition) as (
  values
    (1, 'sandbox', 'ramanathapuram-city-center', 'confirmed', 5000, 'confirmed'),
    (2, 'test', 'ramanathapuram-city-center', 'delivered', 5000, 'confirmed'),
    (3, 'test', 'ramanathapuram-city-center', 'cancelled', 5000, 'confirmed'),
    (4, 'live', 'ramanathapuram-city-center', 'confirmed', 5000, 'confirmed'),
    (5, 'test', 'aftercare-other-hub', 'confirmed', 5000, 'confirmed'),
    (6, 'wrong_sandbox', 'ramanathapuram-city-center', 'confirmed', 5000, 'confirmed'),
    (7, 'test', 'ramanathapuram-city-center', 'confirmed', 4500, 'confirmed'),
    (8, 'test', 'ramanathapuram-city-center', 'confirmed', 5000, 'refund_required'),
    (9, 'unknown_hub', 'ramanathapuram-city-center', 'confirmed', 5000, 'confirmed'),
    (10, 'sandbox', 'ramanathapuram-city-center', 'cancelled', 5000, 'confirmed'),
    (11, 'test', 'ramanathapuram-city-center', 'cancelled', 5000, 'confirmed'),
    (12, 'test', 'ramanathapuram-city-center', 'cancelled', 5000, 'confirmed')
)
select fixtures.*,
  ('25000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid as reservation_id,
  ('35000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid as case_id,
  ('45000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid as order_id,
  '[{"product_id":"65000000-0000-4000-8000-000000000001","name_en":"Test rice","name_ta":"சோதனை அரிசி","quantity":2,"unit_price_paise":2500}]'::jsonb as items
from fixtures;
grant select on aftercare_orders to authenticated;

insert into zooget_private.checkout_reservations
  (id, user_id, hub_slug, request_id, latitude, longitude, subtotal_paise, items, created_at, expires_at)
select f.reservation_id, '15000000-0000-4000-8000-000000000001', f.hub, gen_random_uuid(),
  9.5, 78.5, 5000, f.items, '2025-04-10 09:00:00+00', '2025-04-10 09:20:00+00'
from aftercare_orders f;

insert into zooget_private.checkout_delivery_addresses (reservation_id, address_line, landmark)
select f.reservation_id, 'Private test address for disclosure check', 'Private test landmark' from aftercare_orders f;

insert into zooget_private.checkout_payments (reservation_id, receipt, amount_paise, provider_order_id, razorpay_test)
select f.reservation_id, 'ZG-Aftercare-' || f.n, 5000,
  case when f.mode in ('sandbox', 'wrong_sandbox') then 'sandbox_order_' || replace(f.reservation_id::text, '-', '')
    else 'order_Aftercare' || f.n end,
  f.mode in ('test', 'unknown_hub')
from aftercare_orders f;
update zooget_private.checkout_payments p set hub_slug = null
where p.reservation_id = (select f.reservation_id from aftercare_orders f where f.n = 9);

insert into zooget_private.checkout_captures
  (case_id, provider_payment_id, reservation_id, amount_paise, currency, disposition, received_at)
select f.case_id,
  case when f.mode = 'sandbox' then 'sandbox_payment_' || replace(f.reservation_id::text, '-', '')
    else 'pay_Aftercare' || f.n end,
  f.reservation_id, f.captured_paise, 'INR', f.disposition, '2025-04-10 09:10:00+00'
from aftercare_orders f;

insert into zooget_private.checkout_orders
  (id, reservation_id, hub_slug, subtotal_paise, items, created_at, status, rider_id)
select f.order_id, f.reservation_id, f.hub, 5000, f.items, '2025-04-10 09:10:00+00', f.status,
  case when f.status = 'delivered' then '15000000-0000-4000-8000-000000000005'::uuid end
from aftercare_orders f;

insert into zooget_private.checkout_order_cancellations
  (order_id, cancelled_at, refund_status, refund_amount_paise, provider_payment_id, provider_refund_id, refund_receipt)
select f.order_id, '2025-04-10 10:00:00+00', 'processed', amount,
  'pay_Aftercare' || f.n, refund_id, 'ZG-Aftercare-Cancel-' || f.n
from aftercare_orders f join (values (3, 5000, 'rfnd_AftercareFull3'), (11, 1250, 'rfnd_AftercareDuplicate11'),
  (12, 1200, 'rfnd_AftercareConflict12')) as refund (n, amount, refund_id) using (n)
union all
select f.order_id, '2025-04-10 10:00:00+00'::timestamptz, 'not_required', 0, null, null, null
from aftercare_orders f where f.n = 10;

insert into zooget_private.checkout_order_item_refunds
  (order_id, request_id, actor_id, product_id, quantity, reason, status, amount_paise, provider_payment_id, provider_refund_id)
select f.order_id, gen_random_uuid(), '15000000-0000-4000-8000-000000000003',
  '65000000-0000-4000-8000-000000000001', 1, 'missing', refund.status, refund.amount, 'pay_Aftercare' || f.n, refund.refund_id
from aftercare_orders f join (values
  (2, 'processed', 1000, 'rfnd_AftercarePartial2'), (2, 'pending', 750, null), (2, 'failed', 200, 'rfnd_AftercareFailed2'),
  (11, 'processed', 1250, 'rfnd_AftercareDuplicate11'), (12, 'processed', 1300, 'rfnd_AftercareConflict12')
) as refund (n, status, amount, refund_id) using (n);

insert into zooget_private.checkout_captures
  (case_id, provider_payment_id, reservation_id, amount_paise, currency, disposition, received_at)
select '35000000-0000-4000-8000-000000000020', 'pay_AftercareExtra2', f.reservation_id, 5000, 'INR',
  'refund_required', '2025-04-10 10:00:00+00' from aftercare_orders f where f.n = 2;
insert into zooget_private.checkout_capture_refunds (case_id, status, provider_refund_id)
values ('35000000-0000-4000-8000-000000000020', 'processed', 'rfnd_AftercareExtra2');

create function pg_temp.receipt(p_number integer)
returns jsonb language sql as $$
  select public.customer_order_receipt_v1(('45000000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid);
$$;
create function pg_temp.open_case(p_number integer, p_category text, p_request integer)
returns jsonb language sql as $$
  select to_jsonb(reply) from public.customer_open_order_support_v1(
    ('45000000-0000-4000-8000-' || lpad(p_number::text, 12, '0'))::uuid, p_category,
    ('55000000-0000-4000-8000-' || lpad(p_request::text, 12, '0'))::uuid) reply;
$$;
create function pg_temp.support_queue(p_offset integer default 0)
returns jsonb language sql as $$
  select public.hub_order_support_v1('ramanathapuram-city-center', p_offset);
$$;
create temporary table saved_tickets (ticket jsonb);
grant select, insert on saved_tickets to authenticated;

set local role authenticated;
set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000001';

select is(pg_temp.receipt(1)->>'kind', 'sandbox', 'Receipt labels no-charge sandbox using both saved identifiers');
select is(pg_temp.receipt(1)->'items', (select f.items from aftercare_orders f where f.n = 1),
  'Receipt reads the original line snapshot');
select is((pg_temp.receipt(1)->>'subtotal_paise')::integer, 5000, 'Receipt reads the original nominal total');
select is(pg_temp.receipt(1)->'tickets', '[]'::jsonb, 'No order support cases is represented by an empty list');
select is(pg_temp.receipt(2)->>'kind', 'razorpay_test', 'Receipt labels the confirmed Razorpay Test Mode capture');
select is(pg_temp.receipt(2)->>'status', 'delivered', 'Receipt retains existing fulfillment status');
select is(pg_temp.receipt(2)->>'processed_refund_paise', '1000', 'Partial refund belongs to original capture and excludes late refund');
select is(pg_temp.receipt(2)->>'pending_refund_paise', '750', 'Pending refund remains separate');
select is(pg_temp.receipt(2)->>'failed_refund_paise', '200', 'Failed refund remains separate');
select is(pg_temp.receipt(3)->>'status', 'cancelled', 'Cancelled order retains the original receipt');
select is(pg_temp.receipt(3)->>'processed_refund_paise', '5000', 'Processed full test refund agrees with cancellation');
select is(pg_temp.receipt(10)->>'processed_refund_paise', '0', 'Sandbox cancellation has no paid refund');
select is(pg_temp.receipt(11)->>'processed_refund_paise', '1250', 'Identical duplicate refund evidence counts once');
select is(pg_temp.receipt(12)->>'processed_refund_paise', '0', 'Conflicting duplicate refund evidence contributes zero');
select set_eq($$ select jsonb_object_keys(pg_temp.receipt(2)) $$, $$
  values ('order_id'), ('created_at'), ('status'), ('kind'), ('subtotal_paise'), ('items'),
    ('processed_refund_paise'), ('pending_refund_paise'), ('failed_refund_paise'), ('tickets')
$$, 'Receipt top-level payload contains only the expected fields');
select ok(position('Private test' in pg_temp.receipt(2)::text) = 0, 'Receipt omits the saved delivery address and landmark');
select ok(position('AftercarePartial2' in pg_temp.receipt(2)::text) = 0, 'Receipt omits provider reference evidence');
select is((select count(*) from generate_series(4, 9) n where pg_temp.receipt(n) is not null), 0::bigint,
  'Live, foreign hub, partial synthetic, amount mismatch, unconfirmed, and unscoped evidence returns no receipt');
select is(pg_temp.receipt(99), null::jsonb, 'Unknown order is indistinguishable from unsupported evidence');
select throws_ok($$select pg_temp.open_case(4, 'other', 1)$$, 'P0001', 'forbidden',
  'Owner cannot open support against live capture in this flow');
select throws_ok($$select pg_temp.open_case(1, 'unsupported', 1)$$, 'P0001', 'invalid_request',
  'Customer category must be one of the supported categories');
select throws_ok($$select pg_temp.open_case(1, null, 1)$$, 'P0001', 'invalid_request',
  'Missing category is rejected explicitly');

insert into saved_tickets select pg_temp.open_case(1, 'delivery', 1);
select is((select ticket->>'status' from saved_tickets), 'open', 'Owner creates an open order ticket');
select is(pg_temp.open_case(1, 'delivery', 1), (select ticket from saved_tickets), 'Exact request replay returns the same ticket');
select throws_ok($$select pg_temp.open_case(1, 'payment', 1)$$, 'P0001', 'request_conflict',
  'Exact request key cannot change category');
select throws_ok($$select pg_temp.open_case(1, 'delivery', 2)$$, 'P0001', 'ticket_already_open',
  'Second request cannot open a duplicate category ticket');
select is(jsonb_array_length(pg_temp.receipt(1)->'tickets'), 1, 'Owner receipt includes its saved ticket once');
select set_eq($$ select jsonb_object_keys(pg_temp.receipt(1)->'tickets'->0) $$, $$
  values ('ticket_id'), ('order_id'), ('category'), ('status'), ('created_at'), ('resolved_at')
$$, 'Support row omits idempotency key, resolver identity and private contact information');
select is(pg_temp.open_case(3, 'payment', 1)->>'status', 'open', 'Cancelled orders can raise aftercare support');
select throws_ok($$select pg_temp.support_queue()$$, 'P0001', 'forbidden', 'Owner cannot list the hub support queue');
select throws_ok($$select * from public.resolve_order_support_v1((select (ticket->>'ticket_id')::uuid from saved_tickets))$$,
  'P0001', 'forbidden', 'Owner cannot resolve their own case');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000002';
select is(pg_temp.receipt(1), null::jsonb, 'An authenticated stranger cannot read an order receipt');
select throws_ok($$select pg_temp.open_case(1, 'delivery', 1)$$, 'P0001', 'forbidden', 'Stranger cannot open or replay a foreign order ticket');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000004';
select throws_ok($$select pg_temp.support_queue()$$, 'P0001', 'forbidden', 'Inactive admin cannot read support');
set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000005';
select throws_ok($$select pg_temp.support_queue()$$, 'P0001', 'forbidden', 'Dispatcher cannot read support');
select throws_ok($$select * from public.resolve_order_support_v1((select (ticket->>'ticket_id')::uuid from saved_tickets))$$,
  'P0001', 'forbidden', 'Dispatcher cannot resolve support');
set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000006';
select throws_ok($$select pg_temp.support_queue()$$, 'P0001', 'forbidden', 'Other hub admin cannot view pilot support');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000003';
select is(pg_temp.receipt(1), null::jsonb, 'Hub admin cannot use owner receipt surface for a different buyer');
select is(pg_temp.support_queue()->>'total_count', '2', 'Active hub admin sees both sandbox and cancelled order tickets');
select throws_ok($$select pg_temp.support_queue(-1)$$, 'P0001', 'invalid_request', 'Negative offset is invalid');
select throws_ok($$select * from public.resolve_order_support_v1('75000000-0000-4000-8000-000000000001')$$,
  'P0001', 'forbidden', 'Unknown ticket does not expose a special lookup result');

create temporary table resolved_test_ticket as
select to_jsonb(t) as ticket
from public.resolve_order_support_v1((select (ticket->>'ticket_id')::uuid from saved_tickets)) t;
select is((select ticket->>'status' from resolved_test_ticket), 'resolved', 'Admin resolves the exact ticket');
select is((select to_jsonb(t)
  from public.resolve_order_support_v1((select (ticket->>'ticket_id')::uuid from saved_tickets)) t),
  (select ticket from resolved_test_ticket), 'Admin retry retains original resolution timestamp');
select is(pg_temp.support_queue()->'tickets'->0->>'status', 'open', 'Admin queue returns open cases first');

set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000001';
select is(pg_temp.receipt(1)->'tickets'->0->>'status', 'resolved', 'Customer sees resolution in the same receipt');
select is(pg_temp.open_case(1, 'delivery', 1), (select ticket from resolved_test_ticket),
  'Customer retry after resolution returns the original ticket');
select is(pg_temp.open_case(1, 'delivery', 2)->>'status', 'open', 'Fresh request can open a later case in same category');
select is(pg_temp.receipt(1)->>'status', 'confirmed', 'Support never advances the order');
select is(pg_temp.receipt(1)->>'processed_refund_paise', '0', 'Support resolution never issues refunds');

reset role;
select is((select t.resolved_by from zooget_private.order_support_tickets t
  where t.ticket_id = (select (ticket->>'ticket_id')::uuid from resolved_test_ticket)),
  '15000000-0000-4000-8000-000000000003'::uuid, 'Resolution stores the exact admin actor privately');

insert into zooget_private.order_support_tickets
  (ticket_id, order_id, category, request_id, created_at, resolved_at, resolved_by)
select ('85000000-0000-4000-8000-' || lpad(numbers.n::text, 12, '0'))::uuid, f.order_id, 'other', gen_random_uuid(),
  '2025-04-10 11:00:00+00', '2025-04-10 11:01:00+00', '15000000-0000-4000-8000-000000000003'
from generate_series(1, 26) numbers(n) cross join aftercare_orders f where f.n = 1;

set local role authenticated;
set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000003';
select is(pg_temp.support_queue()->>'total_count', '29', 'Admin paging count includes complete site queue');
select is(jsonb_array_length(pg_temp.support_queue()->'tickets'), 25, 'Admin list caps each page');
select is(jsonb_array_length(pg_temp.support_queue(25)->'tickets'), 4, 'Remaining tickets are available on the next page');
select is(pg_temp.support_queue(25)->'tickets'->0->>'ticket_id', '85000000-0000-4000-8000-000000000004',
  'Equal-time tickets use a stable UUID tie-breaker');
select is(pg_temp.support_queue(29)->'tickets', '[]'::jsonb, 'Offsets beyond the queue return no rows');

reset role;
delete from zooget_private.checkout_reservations
where id = (select f.reservation_id from aftercare_orders f where f.n = 3);
set local role authenticated;
set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000001';
select is(pg_temp.receipt(3), null::jsonb, 'Order ownership fails closed after the reservation is gone');
select throws_ok($$select pg_temp.open_case(3, 'payment', 1)$$, 'P0001', 'forbidden',
  'Reservation deletion prevents customer replay access');
set local request.jwt.claim.sub = '15000000-0000-4000-8000-000000000003';
select is(pg_temp.support_queue()->>'total_count', '29', 'Admin retains scoped support audit after a reservation disappears');

select * from finish();
rollback;
