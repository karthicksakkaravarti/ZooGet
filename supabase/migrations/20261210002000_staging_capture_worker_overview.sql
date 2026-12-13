create function public.hub_operations_overview_v2(p_hub_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_overview jsonb;
  v_observed_at timestamptz := statement_timestamp();
  v_pending_count bigint;
  v_due_count bigint;
  v_needs_review_count bigint;
  v_oldest_pending_at timestamptz;
  v_scheduler_state text := 'unavailable';
  v_last_successful_run_at timestamptz;
  v_job_id bigint;
  v_job_active boolean;
  v_job_command constant text := 'select zooget_private.process_staging_razorpay_webhook_queue_v1(10)';
begin
  v_overview := public.hub_operations_overview_v1(p_hub_slug);

  select count(*) filter (where i.state = 'queued'),
    count(*) filter (where i.state = 'queued' and i.next_attempt_at <= v_observed_at),
    count(*) filter (where i.state = 'needs_review'),
    min(i.received_at) filter (where i.state = 'queued')
  into v_pending_count, v_due_count, v_needs_review_count, v_oldest_pending_at
  from zooget_private.staging_razorpay_webhook_inbox i
  where i.hub_slug = p_hub_slug and i.state in ('queued', 'needs_review');

  begin
    -- Cron is optional and its policies can limit visibility to the job owner.
    if exists (select 1 from pg_extension where extname = 'pg_cron')
      and to_regclass('cron.job') is not null and to_regclass('cron.job_run_details') is not null
      and has_table_privilege('cron.job', 'SELECT') and has_table_privilege('cron.job_run_details', 'SELECT')
      and (current_user = 'postgres' or not (row_security_active('cron.job') or row_security_active('cron.job_run_details'))) then
      select j.jobid, j.active into v_job_id, v_job_active
      from cron.job j
      where j.jobname = 'zooget-staging-razorpay-capture' and j.username = 'postgres'
        and j.database = current_database() and btrim(j.command) = v_job_command;

      if not found then
        v_scheduler_state := 'not_registered';
      else
        v_scheduler_state := case when v_job_active then 'active' else 'paused' end;

        -- Bound inspection by the run ID index and report only recent successful completions.
        select max(r.end_time) into v_last_successful_run_at
        from (
          select jobid, database, username, command, status, end_time
          from cron.job_run_details order by runid desc limit 512
        ) r
        where r.jobid = v_job_id and r.database = current_database() and r.username = 'postgres'
          and btrim(r.command) = v_job_command and r.status = 'succeeded'
          and r.end_time between v_observed_at - interval '24 hours' and v_observed_at;
      end if;
    end if;
  exception when invalid_schema_name or undefined_table or undefined_column or insufficient_privilege then
    v_scheduler_state := 'unavailable';
    v_last_successful_run_at := null;
  end;

  return v_overview || jsonb_build_object('capture_worker', jsonb_build_object(
    'pending_count', v_pending_count,
    'due_count', v_due_count,
    'needs_review_count', v_needs_review_count,
    'oldest_pending_at', v_oldest_pending_at,
    'scheduler_state', v_scheduler_state,
    'last_successful_run_at', v_last_successful_run_at
  ));
end;
$$;

revoke all on function public.hub_operations_overview_v2(text) from public, anon, authenticated, service_role;
grant execute on function public.hub_operations_overview_v2(text) to authenticated;
