create extension if not exists pgmq;

do $$
begin
  if to_regclass('pgmq.q_zooget_staging_razorpay_capture') is not null
    or to_regclass('pgmq.a_zooget_staging_razorpay_capture') is not null then
    raise exception 'staging_capture_queue_already_exists';
  end if;
end;
$$;

select pgmq.create('zooget_staging_razorpay_capture');

alter table pgmq.q_zooget_staging_razorpay_capture enable row level security;
alter table pgmq.a_zooget_staging_razorpay_capture enable row level security;
revoke all on table pgmq.q_zooget_staging_razorpay_capture, pgmq.a_zooget_staging_razorpay_capture
  from public, anon, authenticated, service_role;
revoke all on sequence pgmq.q_zooget_staging_razorpay_capture_msg_id_seq
  from public, anon, authenticated, service_role;

create table zooget_private.staging_razorpay_webhook_inbox (
  inbox_id uuid primary key default gen_random_uuid(),
  provider_payment_id text not null unique check (provider_payment_id ~ '^pay_[A-Za-z0-9]{1,64}$'),
  provider_order_id text not null check (provider_order_id ~ '^order_[A-Za-z0-9]{1,64}$'),
  reservation_id uuid not null references zooget_private.checkout_payments (reservation_id),
  hub_slug text not null check (hub_slug = 'ramanathapuram-city-center'),
  amount_paise bigint not null check (amount_paise >= 100),
  currency text not null check (currency = 'INR'),
  state text not null check (state in ('queued', 'acknowledged', 'refund_required', 'needs_review')),
  queue_message_id bigint unique,
  received_at timestamptz not null default clock_timestamp(),
  attempt_count integer not null default 0 check (attempt_count between 0 and 5),
  last_attempt_at timestamptz,
  next_attempt_at timestamptz,
  finalized_at timestamptz,
  last_error text check (last_error in ('temporary_failure', 'payment_mismatch', 'binding_unavailable', 'retry_exhausted')),
  check ((attempt_count = 0) = (last_attempt_at is null)),
  check ((state = 'queued' and next_attempt_at is not null and finalized_at is null)
    or (state <> 'queued' and next_attempt_at is null and finalized_at is not null))
);

create index staging_razorpay_webhook_inbox_open_idx
  on zooget_private.staging_razorpay_webhook_inbox (state, received_at)
  where state in ('queued', 'needs_review');

alter table zooget_private.staging_razorpay_webhook_inbox enable row level security;
revoke all on zooget_private.staging_razorpay_webhook_inbox from public, anon, authenticated, service_role;

create function public.enqueue_staging_razorpay_capture_v1(
  p_provider_order_id text, p_provider_payment_id text, p_amount_paise bigint, p_currency text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_payment zooget_private.checkout_payments%rowtype;
  v_capture zooget_private.checkout_captures%rowtype;
  v_inbox zooget_private.staging_razorpay_webhook_inbox%rowtype;
  v_state text := 'queued';
  v_queue_message_id bigint;
  v_received_at timestamptz := clock_timestamp();
begin
  if (p_provider_order_id ~ '^order_[A-Za-z0-9]{1,64}$'
      and p_provider_payment_id ~ '^pay_[A-Za-z0-9]{1,64}$' and p_amount_paise >= 100 and p_currency = 'INR') is not true then
    raise exception 'payment_mismatch';
  end if;

  select p.* into v_payment from zooget_private.checkout_payments p
  where p.provider_order_id = p_provider_order_id and p.razorpay_test and p.hub_slug = 'ramanathapuram-city-center';
  if not found then
    return 'unmatched';
  end if;
  if p_amount_paise <> v_payment.amount_paise or p_currency <> v_payment.currency then
    raise exception 'payment_mismatch';
  end if;

  select c.* into v_capture from zooget_private.checkout_captures c
  where c.provider_payment_id = p_provider_payment_id;
  if found then
    if v_capture.reservation_id <> v_payment.reservation_id or v_capture.amount_paise <> p_amount_paise
      or v_capture.currency <> p_currency then
      raise exception 'payment_mismatch';
    end if;
    if v_capture.disposition = 'refund_required' then
      v_state := 'refund_required';
    elsif exists (
      select 1 from zooget_private.checkout_orders o where o.reservation_id = v_payment.reservation_id
        and o.hub_slug = v_payment.hub_slug and o.subtotal_paise = p_amount_paise
    ) then
      v_state := 'acknowledged';
    end if;
  end if;

  insert into zooget_private.staging_razorpay_webhook_inbox (
    provider_payment_id, provider_order_id, reservation_id, hub_slug, amount_paise, currency,
    state, received_at, next_attempt_at, finalized_at
  ) values (
    p_provider_payment_id, p_provider_order_id, v_payment.reservation_id, v_payment.hub_slug, p_amount_paise, p_currency,
    v_state, v_received_at, case when v_state = 'queued' then v_received_at end,
    case when v_state <> 'queued' then v_received_at end
  ) on conflict (provider_payment_id) do nothing returning * into v_inbox;

  if not found then
    select i.* into strict v_inbox from zooget_private.staging_razorpay_webhook_inbox i
    where i.provider_payment_id = p_provider_payment_id;
    if v_inbox.provider_order_id <> p_provider_order_id or v_inbox.reservation_id <> v_payment.reservation_id
      or v_inbox.amount_paise <> p_amount_paise or v_inbox.currency <> p_currency then
      raise exception 'payment_mismatch';
    end if;
    -- The app can settle a payment before the worker runs. The worker still archives its message.
    return case when v_inbox.state = 'queued' then v_state else v_inbox.state end;
  end if;

  if v_state = 'queued' then
    select * into strict v_queue_message_id from pgmq.send(
      'zooget_staging_razorpay_capture', jsonb_build_object('inbox_id', v_inbox.inbox_id)
    );
    update zooget_private.staging_razorpay_webhook_inbox i
    set queue_message_id = v_queue_message_id where i.inbox_id = v_inbox.inbox_id;
  end if;
  return v_state;
end;
$$;

create function zooget_private.process_staging_razorpay_webhook_queue_v1(p_limit integer default 10)
returns jsonb
language plpgsql
security definer
set search_path = ''
set lock_timeout = '750ms'
as $$
declare
  v_queue constant text := 'zooget_staging_razorpay_capture';
  v_message pgmq.message_record;
  v_inbox zooget_private.staging_razorpay_webhook_inbox%rowtype;
  v_capture_status text;
  v_state text;
  v_error text;
  v_attempt integer;
  v_next_attempt timestamptz;
  v_claimed integer := 0;
  v_acknowledged integer := 0;
  v_refund_required integer := 0;
  v_retry_scheduled integer := 0;
  v_needs_review integer := 0;
  v_discarded integer := 0;
begin
  if (p_limit between 1 and 10) is not true then
    raise exception 'invalid_request';
  end if;

  for v_message in select * from pgmq.read(v_queue, 30, p_limit) loop
    v_claimed := v_claimed + 1;
    select i.* into v_inbox from zooget_private.staging_razorpay_webhook_inbox i
    where i.queue_message_id = v_message.msg_id and v_message.message = jsonb_build_object('inbox_id', i.inbox_id)
    for update;

    if not found or v_inbox.state <> 'queued' then
      v_discarded := v_discarded + 1;
    else
      v_attempt := v_inbox.attempt_count + 1;
      v_error := null;
      v_capture_status := null;
      v_next_attempt := null;

      -- A retry must leave any partial capture, stock, or order changes inside this savepoint.
      begin
        if exists (
          select 1 from zooget_private.checkout_payments p where p.reservation_id = v_inbox.reservation_id
            and p.provider_order_id = v_inbox.provider_order_id and p.razorpay_test and p.hub_slug = v_inbox.hub_slug
        ) then
          select c.status into v_capture_status from public.record_staging_razorpay_capture_v1(
            v_inbox.provider_order_id, v_inbox.provider_payment_id, v_inbox.amount_paise, v_inbox.currency
          ) c;
        end if;
        if v_capture_status is distinct from 'confirmed' and v_capture_status is distinct from 'refund_required' then
          v_error := 'binding_unavailable';
        end if;
      exception when others then
        if sqlstate = 'P0001' and sqlerrm in ('payment_mismatch', 'payment_conflict', 'invalid_provider_id') then
          v_error := 'payment_mismatch';
        else
          v_error := 'temporary_failure';
        end if;
      end;

      if v_error = 'temporary_failure' and v_attempt < 5 then
        select m.vt into strict v_next_attempt
        from pgmq.set_vt(v_queue, v_message.msg_id, 15 * (1 << (v_attempt - 1))) m;
        v_state := 'queued';
        v_retry_scheduled := v_retry_scheduled + 1;
      elsif v_error is not null then
        if v_error = 'temporary_failure' then v_error := 'retry_exhausted'; end if;
        v_state := 'needs_review';
        v_needs_review := v_needs_review + 1;
      elsif v_capture_status = 'refund_required' then
        v_state := 'refund_required';
        v_refund_required := v_refund_required + 1;
      else
        v_state := 'acknowledged';
        v_acknowledged := v_acknowledged + 1;
      end if;

      update zooget_private.staging_razorpay_webhook_inbox i
      set state = v_state, attempt_count = v_attempt, last_attempt_at = clock_timestamp(),
        next_attempt_at = v_next_attempt, finalized_at = case when v_state <> 'queued' then clock_timestamp() end,
        last_error = v_error
      where i.inbox_id = v_inbox.inbox_id;

      if v_state = 'queued' then continue; end if;
    end if;

    if pgmq.archive(v_queue, v_message.msg_id) is not true then
      raise exception 'queue_archive_failed';
    end if;
  end loop;

  return jsonb_build_object('claimed', v_claimed, 'acknowledged', v_acknowledged,
    'refund_required', v_refund_required, 'retry_scheduled', v_retry_scheduled,
    'needs_review', v_needs_review, 'discarded', v_discarded);
end;
$$;

revoke all on function public.enqueue_staging_razorpay_capture_v1(text, text, bigint, text),
  zooget_private.process_staging_razorpay_webhook_queue_v1(integer) from public, anon, authenticated, service_role;
grant execute on function public.enqueue_staging_razorpay_capture_v1(text, text, bigint, text) to service_role;
