-- Store only the verified capture evidence needed for reconciliation. A provider
-- payment ID has one first receipt, with divergent signed tuples kept separately.
create table zooget_private.pilot_razorpay_capture_receipts (
  provider_payment_id text primary key check (provider_payment_id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$'),
  provider_order_id text not null check (provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$'),
  amount_paise bigint not null check (amount_paise > 0),
  currency text not null check (currency collate "C" ~ '^[A-Z]{3}$'),
  state text not null default 'unmatched' check (state in ('acknowledged', 'refund_required', 'unmatched', 'needs_review')),
  reservation_id uuid references zooget_private.checkout_payments (reservation_id),
  received_at timestamptz not null default clock_timestamp(),
  finalized_at timestamptz,
  check ((state = 'unmatched') = (finalized_at is null)),
  check ((state in ('acknowledged', 'refund_required')) = (reservation_id is not null))
);

create table zooget_private.pilot_razorpay_capture_receipt_conflicts (
  provider_payment_id text not null references zooget_private.pilot_razorpay_capture_receipts (provider_payment_id),
  provider_order_id text not null check (provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$'),
  amount_paise bigint not null check (amount_paise > 0),
  currency text not null check (currency collate "C" ~ '^[A-Z]{3}$'),
  received_at timestamptz not null default clock_timestamp(),
  primary key (provider_payment_id, provider_order_id, amount_paise, currency)
);

alter table zooget_private.pilot_razorpay_capture_receipts enable row level security;
alter table zooget_private.pilot_razorpay_capture_receipt_conflicts enable row level security;
revoke all on table zooget_private.pilot_razorpay_capture_receipts,
  zooget_private.pilot_razorpay_capture_receipt_conflicts from public, anon, authenticated, service_role;

create function public.pilot_receive_razorpay_capture_v1(
  p_provider_order_id text, p_provider_payment_id text, p_amount_paise bigint, p_currency text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_receipt zooget_private.pilot_razorpay_capture_receipts%rowtype;
  v_capture record;
  v_state text;
  v_reservation_id uuid;
begin
  if not zooget_private.production_pilot_is_designated() then
    raise exception 'checkout_closed';
  end if;
  if (p_provider_order_id collate "C" ~ '^order_[A-Za-z0-9]{1,64}$'
    and p_provider_payment_id collate "C" ~ '^pay_[A-Za-z0-9]{1,64}$') is not true then
    raise exception 'invalid_provider_id';
  end if;
  if (p_amount_paise > 0 and p_currency collate "C" ~ '^[A-Z]{3}$') is not true then
    raise exception 'payment_mismatch';
  end if;

  -- Only the webhook acquires this lock. The capture routine remains responsible
  -- for taking the owner, reservation, payment and stock locks in checkout order.
  insert into zooget_private.pilot_razorpay_capture_receipts (
    provider_payment_id, provider_order_id, amount_paise, currency
  ) values (p_provider_payment_id, p_provider_order_id, p_amount_paise, p_currency)
  on conflict (provider_payment_id) do nothing;

  select r.* into strict v_receipt
  from zooget_private.pilot_razorpay_capture_receipts r
  where r.provider_payment_id = p_provider_payment_id for update;

  if v_receipt.provider_order_id <> p_provider_order_id or v_receipt.amount_paise <> p_amount_paise
    or v_receipt.currency <> p_currency then
    insert into zooget_private.pilot_razorpay_capture_receipt_conflicts (
      provider_payment_id, provider_order_id, amount_paise, currency
    ) values (p_provider_payment_id, p_provider_order_id, p_amount_paise, p_currency)
    on conflict do nothing;
    return 'needs_review';
  end if;

  if v_receipt.state <> 'unmatched' then
    return v_receipt.state;
  end if;

  if p_currency <> 'INR' or p_amount_paise < 100 then
    v_state := 'needs_review';
  else
    begin
      select c.reservation_id, c.quote_id, c.amount_paise, c.currency, c.provider_order_id, c.status, c.order_id
      into v_capture from public.pilot_record_checkout_capture_v1(
        p_provider_order_id, p_provider_payment_id, p_amount_paise, p_currency
      ) c;
      if not found then
        -- A capture can precede binding. Exact replay can validate this receipt later.
        return 'unmatched';
      end if;
      if v_capture.reservation_id is null or v_capture.quote_id is null
        or v_capture.amount_paise is distinct from p_amount_paise
        or v_capture.currency is distinct from p_currency
        or v_capture.provider_order_id is distinct from p_provider_order_id
        or (v_capture.status in ('confirmed', 'refund_required')) is not true
        or (v_capture.order_id is not null) <> (v_capture.status = 'confirmed') then
        raise exception 'pilot_capture_receipt_inconsistent';
      end if;
      v_state := case when v_capture.status = 'confirmed' then 'acknowledged' else 'refund_required' end;
      v_reservation_id := v_capture.reservation_id;
    exception when raise_exception then
      -- Keep a stable business mismatch. All unexpected errors roll back the RPC
      -- so a retry can distinguish an uncommitted capture from a committed one.
      if sqlerrm not in ('payment_conflict', 'payment_mismatch', 'invalid_provider_id') then
        raise;
      end if;
      v_state := 'needs_review';
    end;
  end if;

  update zooget_private.pilot_razorpay_capture_receipts r
  set state = v_state, reservation_id = v_reservation_id, finalized_at = clock_timestamp()
  where r.provider_payment_id = p_provider_payment_id;
  return v_state;
end;
$$;

revoke all on function public.pilot_receive_razorpay_capture_v1(text, text, bigint, text)
  from public, anon, authenticated, service_role;
grant execute on function public.pilot_receive_razorpay_capture_v1(text, text, bigint, text) to service_role;
