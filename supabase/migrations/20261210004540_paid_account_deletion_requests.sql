-- This approval covers accepting a request and pausing the customer's new
-- checkout. A separate approved procedure must authorize actual erasure.
create table zooget_private.pilot_account_deletion_request_policies (
  revision uuid primary key default gen_random_uuid(),
  approval_reference text not null check (char_length(approval_reference) between 3 and 200
    and approval_reference = btrim(approval_reference) and approval_reference !~ '[[:cntrl:]]'),
  customer_notice_url text not null check (char_length(customer_notice_url) <= 512
    and customer_notice_url collate "C" ~ '^https://[A-Za-z0-9]+([.-][A-Za-z0-9]+)*(:[0-9]+)?(/[^[:space:][:cntrl:]]*)?$'),
  deletion_timing_reference text not null check (char_length(deletion_timing_reference) between 3 and 512
    and deletion_timing_reference = btrim(deletion_timing_reference) and deletion_timing_reference !~ '[[:cntrl:]]'),
  approved_by uuid not null,
  approved_at timestamptz not null check (isfinite(approved_at)),
  active boolean not null default false
);

create unique index pilot_account_deletion_one_active_policy
  on zooget_private.pilot_account_deletion_request_policies (active) where active;

create function zooget_private.reject_pilot_account_deletion_policy_edit()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'deletion_policy_immutable';
end;
$$;

create trigger guard_pilot_account_deletion_policy_terms before update of revision, approval_reference,
  customer_notice_url, deletion_timing_reference, approved_by, approved_at
  on zooget_private.pilot_account_deletion_request_policies
  for each row execute function zooget_private.reject_pilot_account_deletion_policy_edit();

-- There is no automatically active policy and no completion state in this
-- migration. Keep the record independent of the Auth row for future recovery.
create table zooget_private.pilot_account_deletion_requests (
  request_id uuid primary key,
  user_id uuid not null unique,
  policy_revision uuid not null references zooget_private.pilot_account_deletion_request_policies (revision),
  receipt_hash text not null check (receipt_hash collate "C" ~ '^[a-f0-9]{64}$'),
  requested_at timestamptz not null check (isfinite(requested_at))
);

alter table zooget_private.pilot_account_deletion_request_policies enable row level security;
alter table zooget_private.pilot_account_deletion_requests enable row level security;
revoke all on table zooget_private.pilot_account_deletion_request_policies, zooget_private.pilot_account_deletion_requests
  from public, anon, authenticated, service_role;

create function public.request_pilot_account_deletion_v1(
  p_user_id uuid, p_session_id uuid, p_request_id uuid, p_receipt_hash text, p_phone text
)
returns table (status text, requested_at timestamptz)
language plpgsql security definer set search_path = '' as $$
declare
  v_request zooget_private.pilot_account_deletion_requests;
  v_policy uuid;
  v_now timestamptz;
begin
  if p_user_id is null or p_session_id is null or p_request_id is null
    or (p_receipt_hash collate "C" ~ '^[a-f0-9]{64}$') is not true
    or (p_phone collate "C" ~ '^[+]91[6-9][0-9]{9}$') is not true then
    raise exception 'invalid_request';
  end if;
  if not zooget_private.production_pilot_is_designated() then raise exception 'deletion_unavailable'; end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Paid account deletion requests require READ COMMITTED isolation';
  end if;

  -- Reservations, quote acceptance, payment preparation, first binding and
  -- capture all take this lock before modifying the buyer's checkout.
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));

  -- Edge verifies an actual SMS challenge. Recheck the exact confirmed phone
  -- at commit. A linked email or password does not provide this proof.
  perform 1 from auth.users u
  where u.id = p_user_id and u.phone in (p_phone, substring(p_phone from 2))
    and u.phone_confirmed_at is not null and u.phone_confirmed_at <= clock_timestamp()
    and u.role = 'authenticated' and u.deleted_at is null
    and not u.is_anonymous and not u.is_sso_user and not coalesce(u.is_super_admin, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for update;
  if not found then raise exception 'account_unavailable'; end if;

  -- The Auth row lock prevents new membership references while classifying
  -- the user. Historical or inactive staff still use a separate procedure.
  if exists (select 1 from zooget_private.hub_staff_memberships m where m.user_id = p_user_id)
    or exists (select 1 from zooget_private.checkout_orders o where o.rider_id = p_user_id)
    or exists (select 1 from zooget_private.staging_checkout_testers t where t.user_id = p_user_id)
    or exists (select 1 from zooget_private.staging_account_deletion_testers t where t.user_id = p_user_id)
  then raise exception 'account_unavailable'; end if;

  v_now := clock_timestamp();
  begin
    -- Do not wait on an Auth refresh or revocation holding the session while
    -- this transaction has the user row. Require fresh verification instead.
    perform 1 from auth.sessions s
    join auth.mfa_amr_claims c on c.session_id = s.id and c.authentication_method = 'otp'
    where s.id = p_session_id and s.user_id = p_user_id
      and s.created_at between v_now - interval '5 minutes' and v_now
      and (s.not_after is null or s.not_after > v_now)
      and c.updated_at between v_now - interval '5 minutes' and v_now
    for share of s, c nowait;
    if not found then raise exception 'recent_sign_in_required'; end if;
  exception when lock_not_available then
    raise exception 'recent_sign_in_required';
  end;

  select r.* into v_request from zooget_private.pilot_account_deletion_requests r where r.request_id = p_request_id;
  if found then
    if (v_request.user_id, v_request.receipt_hash) is distinct from (p_user_id, p_receipt_hash) then
      raise exception 'request_conflict';
    end if;
    return query select 'requested'::text, v_request.requested_at;
    return;
  end if;
  if exists (select 1 from zooget_private.pilot_account_deletion_requests r where r.user_id = p_user_id) then
    raise exception 'already_requested';
  end if;

  select p.revision into v_policy from zooget_private.pilot_account_deletion_request_policies p
  where p.active and p.approved_at <= clock_timestamp() for share;
  if not found then raise exception 'deletion_unavailable'; end if;

  insert into zooget_private.pilot_account_deletion_requests (request_id, user_id, policy_revision, receipt_hash, requested_at)
  values (p_request_id, p_user_id, v_policy, p_receipt_hash, clock_timestamp())
  on conflict (request_id) do nothing
  returning * into v_request;
  if not found then raise exception 'request_conflict'; end if;

  return query select 'requested'::text, v_request.requested_at;
end;
$$;

create function public.pilot_account_deletion_request_status_v1(p_request_id uuid, p_receipt_hash text)
returns table (status text, requested_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select 'requested'::text, r.requested_at
  from zooget_private.pilot_account_deletion_requests r
  where zooget_private.production_pilot_is_designated() and r.request_id = p_request_id
    and r.receipt_hash = p_receipt_hash and p_receipt_hash collate "C" ~ '^[a-f0-9]{64}$';
$$;

create or replace function zooget_private.require_production_pilot_admission(
  p_hub_slug text, p_user_id uuid, p_latitude double precision, p_longitude double precision, p_window_id uuid,
  p_payment_reservation_id uuid default null
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_invite record;
  v_now timestamptz;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise feature_not_supported using message = 'Pilot checkout requires READ COMMITTED isolation';
  end if;

  -- All admission callers already own the buyer lock. This blocks new holds,
  -- quotes, consent, and first payment binding without gating the already-bound
  -- status and capture paths or changing staged checkout.
  if exists (select 1 from zooget_private.pilot_account_deletion_requests r where r.user_id = p_user_id) then
    raise exception 'checkout_closed';
  end if;

  perform 1 from zooget_private.hubs h
  where h.slug = p_hub_slug and h.enabled and h.checkout_enabled for share;
  if not found then raise exception 'checkout_closed'; end if;

  perform 1 from zooget_private.pilot_checkout_policy p
  join zooget_private.service_zones z on z.id = p.zone_id and z.hub_slug = p.hub_slug
  join zooget_private.staging_checkout_window_policies w on w.hub_slug = p.hub_slug
  where p.hub_slug = p_hub_slug and p.intake_enabled and z.enabled and z.admin_revision = p.zone_revision
    and w.enforcement_enabled and w.revision = p.window_revision
    and extensions.st_covers(z.area, extensions.st_setsrid(extensions.st_makepoint(p_longitude, p_latitude), 4326))
  for share of p, z, w;
  if not found then raise exception 'checkout_closed'; end if;

  select i.valid_from, i.valid_until, u.banned_until into v_invite from zooget_private.pilot_checkout_invites i
  join auth.users u on u.id = i.user_id
  where i.user_id = p_user_id and i.revoked_at is null and u.deleted_at is null and not u.is_anonymous
    and u.phone_confirmed_at is not null and u.phone collate "C" ~ '^[+]?91[6-9][0-9]{9}$'
  for share of i, u;
  if not found then raise exception 'checkout_closed'; end if;

  if p_payment_reservation_id is not null then
    -- Take catalog or recall locks before checking time-sensitive admission.
    perform zooget_private.require_checkout_recall_clear(p_payment_reservation_id, p_hub_slug);
  end if;
  v_now := clock_timestamp();
  -- Intake already holds the capacity lock on a new hold. Payment uses the hub lock
  -- to stabilize schedule edits and avoids locking the window ahead of stock locks.
  if v_invite.banned_until > v_now or v_now < v_invite.valid_from or v_now >= v_invite.valid_until or not exists (
    select 1 from zooget_private.staging_checkout_windows w
    where w.window_id = p_window_id and w.hub_slug = p_hub_slug
      and w.cancelled_at is null and w.starts_at <= v_now and v_now < w.ends_at
  ) then
    raise exception 'checkout_closed';
  end if;
end;
$$;

revoke all on function zooget_private.reject_pilot_account_deletion_policy_edit(),
  public.request_pilot_account_deletion_v1(uuid,uuid,uuid,text,text),
  public.pilot_account_deletion_request_status_v1(uuid,text)
from public, anon, authenticated, service_role;
grant execute on function public.request_pilot_account_deletion_v1(uuid,uuid,uuid,text,text),
  public.pilot_account_deletion_request_status_v1(uuid,text) to service_role;
