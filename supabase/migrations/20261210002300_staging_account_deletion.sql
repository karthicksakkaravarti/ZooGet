create table zooget_private.staging_account_deletion_testers (
  user_id uuid primary key references auth.users (id) on delete cascade
);

create table zooget_private.staging_account_deletion_receipts (
  request_id uuid primary key,
  receipt_hash text not null check (receipt_hash ~ '^[a-f0-9]{64}$'),
  deleted_at timestamptz not null default clock_timestamp()
);

alter table zooget_private.staging_account_deletion_testers enable row level security;
alter table zooget_private.staging_account_deletion_receipts enable row level security;
revoke all on zooget_private.staging_account_deletion_testers, zooget_private.staging_account_deletion_receipts
  from public, anon, authenticated, service_role;

create function public.staging_delete_disposable_account_v1(
  p_user_id uuid, p_session_id uuid, p_request_id uuid, p_receipt_hash text
)
returns text
language plpgsql
security definer
set search_path = ''
set row_security = off
as $$
declare
  v_previous_hash text;
  v_now timestamptz;
begin
  if p_user_id is null or p_request_id is null or (p_receipt_hash ~ '^[a-f0-9]{64}$') is not true
    or current_setting('transaction_isolation') <> 'read committed' then
    return 'account_unavailable';
  end if;

  -- Match checkout's buyer lock and serialize the receipt in a separate advisory lock namespace.
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 912610));
  perform pg_advisory_xact_lock(912623, hashtext(p_request_id::text));

  select r.receipt_hash into v_previous_hash from zooget_private.staging_account_deletion_receipts r
  where r.request_id = p_request_id;
  if found then
    return case when v_previous_hash = p_receipt_hash then 'deleted' else 'request_conflict' end;
  end if;

  -- The user lock also protects the no-membership and no-checkout-grant checks against new FK references.
  perform 1 from auth.users u
  where u.id = p_user_id and u.email ~ '^zooget-deletion-[a-f0-9]{16,32}@example\.com$'
    and u.email_confirmed_at is not null and coalesce(u.encrypted_password, '') <> ''
    and nullif(u.phone, '') is null and u.role = 'authenticated' and u.deleted_at is null
    and not u.is_anonymous and not u.is_sso_user and not coalesce(u.is_super_admin, false)
    and u.raw_app_meta_data->>'provider' = 'email' and u.raw_app_meta_data->>'zooget_deletion_rehearsal' = 'true'
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for update;
  if not found then return 'account_unavailable'; end if;

  perform 1 from zooget_private.staging_account_deletion_testers t where t.user_id = p_user_id for share;
  if not found then return 'account_unavailable'; end if;

  if not exists (
    select 1 from auth.identities i where i.user_id = p_user_id and i.provider = 'email'
  ) or exists (
    select 1 from auth.identities i where i.user_id = p_user_id and i.provider <> 'email'
  ) then
    return 'account_unavailable';
  end if;

  v_now := clock_timestamp();
  perform 1 from auth.sessions s
  where s.id = p_session_id and s.user_id = p_user_id and s.created_at between v_now - interval '5 minutes' and v_now
    and (s.not_after is null or s.not_after > v_now)
    and exists (
      select 1 from auth.mfa_amr_claims c where c.session_id = s.id and c.authentication_method = 'password'
        and c.updated_at between v_now - interval '5 minutes' and v_now
    )
  for key share;
  if not found then return 'recent_sign_in_required'; end if;

  if exists (select 1 from zooget_private.hub_staff_memberships m where m.user_id = p_user_id)
    or exists (select 1 from zooget_private.staging_checkout_testers t where t.user_id = p_user_id)
    or exists (select 1 from zooget_private.checkout_orders o where o.rider_id = p_user_id)
    or exists (
      select 1 from zooget_private.checkout_reservations r where r.user_id = p_user_id
        and (r.released_at is null and r.expires_at > clock_timestamp()
          or exists (select 1 from zooget_private.checkout_payments p where p.reservation_id = r.id))
    ) then
    return 'account_in_use';
  end if;

  -- Refuse unknown application cascades instead of erasing data added by a later feature.
  if exists (
    select 1 from pg_constraint c join pg_class t on t.oid = c.conrelid
    join pg_namespace n on n.oid = t.relnamespace
    where c.contype = 'f' and c.confdeltype in ('c', 'n', 'd') and n.nspname <> 'auth'
      and c.confrelid in ('auth.users'::regclass, 'auth.sessions'::regclass,
        'zooget_private.checkout_reservations'::regclass, 'zooget_private.checkout_reservation_items'::regclass,
        'zooget_private.checkout_delivery_addresses'::regclass)
      and c.conrelid not in ('zooget_private.staging_account_deletion_testers'::regclass,
        'zooget_private.hub_staff_memberships'::regclass, 'zooget_private.staging_checkout_testers'::regclass,
        'zooget_private.checkout_reservations'::regclass, 'zooget_private.checkout_reservation_items'::regclass,
        'zooget_private.checkout_delivery_addresses'::regclass)
  ) then
    return 'account_in_use';
  end if;

  begin
    -- Do not wait behind Storage writes or create a race with a commit between inspection and deletion.
    lock table storage.buckets, storage.objects in share mode nowait;
    if exists (select 1 from storage.objects o where o.owner_id = p_user_id::text or o.owner = p_user_id)
      or exists (select 1 from storage.buckets b where b.owner_id = p_user_id::text or b.owner = p_user_id) then
      return 'account_in_use';
    end if;

    if to_regclass('storage.s3_multipart_uploads') is not null then
      lock table storage.s3_multipart_uploads in share mode nowait;
      if exists (select 1 from storage.s3_multipart_uploads u where u.owner_id = p_user_id::text) then
        return 'account_in_use';
      end if;
    end if;

    delete from auth.users u where u.id = p_user_id;
    if not found then return 'account_unavailable'; end if;
  exception when undefined_table or undefined_column or invalid_schema_name or insufficient_privilege
    or lock_not_available or foreign_key_violation then
    return 'account_in_use';
  end;

  insert into zooget_private.staging_account_deletion_receipts (request_id, receipt_hash)
  values (p_request_id, p_receipt_hash);
  return 'deleted';
end;
$$;

create function public.staging_disposable_account_deletion_status_v1(p_request_id uuid, p_receipt_hash text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from zooget_private.staging_account_deletion_receipts r
    where r.request_id = p_request_id and r.receipt_hash = p_receipt_hash and p_receipt_hash ~ '^[a-f0-9]{64}$'
  );
$$;

revoke all on function public.staging_delete_disposable_account_v1(uuid, uuid, uuid, text),
  public.staging_disposable_account_deletion_status_v1(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.staging_delete_disposable_account_v1(uuid, uuid, uuid, text),
  public.staging_disposable_account_deletion_status_v1(uuid, text) to service_role;
