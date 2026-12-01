-- The automatic AI review (20261129100200), reviewed:
--
--   * A staff check changes what the review should say ("no registry record"
--     above "Found on Companies House"), so a staff check is part of the key:
--     the latest of the submission and the last staff record (a check, a
--     reason, a photo result, a fact, an edit, a typed registration number,
--     a factory-or-trader review). One run per change; one at a time and two
--     failed tries still per key.
--   * An approved company gets no new run. Approving an unfinished company
--     finishes its signup, which moved the key and paid for another run; the
--     page now shows the last stored result for an approved company instead.
--   * The lease is 5 minutes, longer than the route's own deadline (4 minutes,
--     api/admin-review-assist.js). A run under load took about 2.5 minutes,
--     past the old 30 seconds, so a second page took the claim over and
--     replaced the result. A key that has a result is never claimed again.
-- Same signatures.

create or replace function public.review_submission_key(target_org uuid)
returns timestamptz
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select greatest(
    coalesce(
      (select coalesce(f.onboarding_completed_at, f.created_at) from public.factory_profiles f where f.org_id = target_org),
      (select coalesce(b.onboarding_completed_at, b.created_at) from public.brand_profiles b where b.org_id = target_org)
    ),
    (select max(x.resubmitted_at) from public.review_resubmission_email_outbox x where x.org_id = target_org),
    (select max(s.checked_at) from public.verification_signals s where s.org_id = target_org and not s.automatic),
    (select max(r.reasoned_at) from public.verification_check_reasons r where r.org_id = target_org),
    (select max(p.created_at) from public.photo_checks p where p.org_id = target_org),
    (select max(c.recorded_at) from public.company_facts c where c.org_id = target_org),
    (select max(e.edited_at) from public.verification_field_edits e where e.org_id = target_org),
    (select max(n.entered_at) from public.registration_number_entries n where n.org_id = target_org),
    (select max(t.reviewed_at) from public.registry_trader_reviews t where t.org_id = target_org)
  );
$$;
revoke all on function public.review_submission_key(uuid) from public, anon, authenticated;
grant execute on function public.review_submission_key(uuid) to service_role;

-- { state: 'claimed' | 'done' | 'busy' | 'capped', submissionKey, lease, leaseSeconds } (lease only when claimed)
create or replace function public.claim_review_ai_run(target_org uuid, acting_user uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  key timestamptz;
  run public.org_review_ai_runs;
  token uuid;
  lease_seconds constant integer := 300;
begin
  if acting_user is null or not exists (select 1 from public.platform_admins a where a.user_id = acting_user) then
    raise exception 'only platform staff ask for review help' using errcode = '42501';
  end if;
  -- Approved: nothing more to review, and nothing to pay for.
  if public.org_is_approved(target_org) then
    return jsonb_build_object('state', 'capped', 'submissionKey', null);
  end if;
  key := public.review_submission_key(target_org);
  if key is null then
    return jsonb_build_object('state', 'capped', 'submissionKey', null);
  end if;

  insert into public.org_review_ai_runs (org_id, submission_key, status, lease_until)
  values (target_org, key, 'failed', null)
  on conflict (org_id, submission_key) do nothing;
  select * into run from public.org_review_ai_runs r
   where r.org_id = target_org and r.submission_key = key for update;

  -- A stored result is final for its key, whatever the run row says.
  if run.status = 'done' or exists (
       select 1 from public.org_review_assists a
        where a.org_id = target_org and a.kind = 'check' and a.submission_key = key) then
    return jsonb_build_object('state', 'done', 'submissionKey', key::text);
  end if;
  if run.status = 'running' and run.lease_until > now() then
    return jsonb_build_object('state', 'busy', 'submissionKey', key::text);
  end if;
  -- A lease that ran out is a failed attempt: the page that held it is gone.
  if run.status = 'running' then
    run.failed_attempts := run.failed_attempts + 1;
  end if;
  if run.failed_attempts >= 2 then
    update public.org_review_ai_runs r
       set status = 'failed', failed_attempts = run.failed_attempts, lease_until = null, updated_at = now()
     where r.org_id = target_org and r.submission_key = key;
    return jsonb_build_object('state', 'capped', 'submissionKey', key::text);
  end if;
  token := gen_random_uuid();
  update public.org_review_ai_runs r
     set status = 'running', failed_attempts = run.failed_attempts,
         lease_until = now() + make_interval(secs => lease_seconds), lease_token = token, updated_at = now()
   where r.org_id = target_org and r.submission_key = key;
  return jsonb_build_object('state', 'claimed', 'submissionKey', key::text, 'lease', token, 'leaseSeconds', lease_seconds);
end;
$$;
revoke all on function public.claim_review_ai_run(uuid, uuid) from public, anon, authenticated;
grant execute on function public.claim_review_ai_run(uuid, uuid) to service_role;

-- What the page shows: the result for the latest key, or for an approved
-- company the last result stored, and where the run stands.
create or replace function public.admin_review_assists(target_org uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  key timestamptz;
  run public.org_review_ai_runs;
  approved boolean;
begin
  if not public.is_platform_admin() then
    raise exception 'review help is limited to platform staff' using errcode = '42501';
  end if;
  approved := public.org_is_approved(target_org);
  key := public.review_submission_key(target_org);
  select * into run from public.org_review_ai_runs r where r.org_id = target_org and r.submission_key = key;

  return jsonb_build_object(
    'check', (select jsonb_build_object('output', a.output, 'model', a.model, 'createdAt', a.created_at)
                from public.org_review_assists a
               where a.org_id = target_org and a.kind = 'check' and (approved or a.submission_key = key)
               order by a.created_at desc limit 1),
    'run', case
             when approved then 'done'
             when run.org_id is null then 'none'
             when run.status = 'running' and run.lease_until > now() then 'running'
             when run.status = 'done' then 'done'
             when run.failed_attempts >= 2 or (run.status = 'running' and run.failed_attempts >= 1) then 'capped'
             else 'failed'
           end);
end;
$$;
revoke all on function public.admin_review_assists(uuid) from public, anon;
grant execute on function public.admin_review_assists(uuid) to authenticated;
