-- The AI review runs by itself, once per submission (Nov 29).
--
-- Opening a company's review page asks the server to read the company once,
-- for its latest submission. The database decides who runs it:
--   * a submission is the company's latest send for review: when its
--     onboarding was completed, or when it was last sent back after "needs
--     information" (the same instant the queue shows as Submitted);
--   * the result is stored with that submission, so opening the page again
--     shows it and calls nothing, and a result from an earlier submission is
--     never shown against a newer one;
--   * one run at a time: claim_review_ai_run takes a lease of 30 seconds, and
--     a second page opened meanwhile is told to wait for the stored result;
--   * a failed run (no key, a timeout, an error) shows nothing and may be tried
--     again on a later opening, at most twice per submission, then never until
--     the next submission.
-- Staff only through the server (service role); the browser reads the result
-- through admin_review_assists, which keeps its signature.

alter table public.org_review_assists add column if not exists submission_key timestamptz;

create table public.org_review_ai_runs (
  org_id          uuid not null references public.orgs (id) on delete cascade,
  submission_key  timestamptz not null,
  status          text not null default 'running' check (status in ('running', 'done', 'failed')),
  failed_attempts integer not null default 0 check (failed_attempts >= 0),
  lease_until     timestamptz,
  -- Whoever holds the claim holds this; a finish or a fail without it (a late one, from a lease that ran out) changes nothing.
  lease_token     uuid,
  updated_at      timestamptz not null default now(),
  primary key (org_id, submission_key)
);
alter table public.org_review_ai_runs enable row level security;
revoke all on public.org_review_ai_runs from public, anon, authenticated;
grant all on public.org_review_ai_runs to service_role;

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
    (select max(x.resubmitted_at) from public.review_resubmission_email_outbox x where x.org_id = target_org)
  );
$$;
revoke all on function public.review_submission_key(uuid) from public, anon, authenticated;
grant execute on function public.review_submission_key(uuid) to service_role;

-- { state: 'claimed' | 'done' | 'busy' | 'capped', submissionKey, lease } (lease only when claimed)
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
begin
  if acting_user is null or not exists (select 1 from public.platform_admins a where a.user_id = acting_user) then
    raise exception 'only platform staff ask for review help' using errcode = '42501';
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

  if run.status = 'done' then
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
     set status = 'running', failed_attempts = run.failed_attempts, lease_until = now() + interval '30 seconds', lease_token = token, updated_at = now()
   where r.org_id = target_org and r.submission_key = key;
  return jsonb_build_object('state', 'claimed', 'submissionKey', key::text, 'lease', token);
end;
$$;
revoke all on function public.claim_review_ai_run(uuid, uuid) from public, anon, authenticated;
grant execute on function public.claim_review_ai_run(uuid, uuid) to service_role;

create or replace function public.finish_review_ai_run(
  target_org uuid, submission text, model_name text, assist jsonb, acting_user uuid, lease uuid
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  key timestamptz := submission::timestamptz;
  held boolean;
begin
  if acting_user is null or not exists (select 1 from public.platform_admins a where a.user_id = acting_user) then
    raise exception 'only platform staff ask for review help' using errcode = '42501';
  end if;
  -- Only the page that still holds the claim stores a result: a late finish
  -- from a lease that ran out (and was taken over) changes nothing.
  update public.org_review_ai_runs r
     set status = 'done', lease_until = null, lease_token = null, updated_at = now()
   where r.org_id = target_org and r.submission_key = key and r.status = 'running' and r.lease_token = lease
  returning true into held;
  if not coalesce(held, false) then
    return false;
  end if;
  insert into public.org_review_assists (org_id, kind, model, output, created_by, submission_key)
  values (target_org, 'check', model_name, assist, acting_user, key);
  return true;
end;
$$;
revoke all on function public.finish_review_ai_run(uuid, text, text, jsonb, uuid, uuid) from public, anon, authenticated;
grant execute on function public.finish_review_ai_run(uuid, text, text, jsonb, uuid, uuid) to service_role;

create or replace function public.fail_review_ai_run(target_org uuid, submission text, acting_user uuid, lease uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if acting_user is null or not exists (select 1 from public.platform_admins a where a.user_id = acting_user) then
    raise exception 'only platform staff ask for review help' using errcode = '42501';
  end if;
  update public.org_review_ai_runs r
     set status = 'failed', failed_attempts = r.failed_attempts + 1, lease_until = null, lease_token = null, updated_at = now()
   where r.org_id = target_org and r.submission_key = submission::timestamptz and r.status = 'running' and r.lease_token = lease;
end;
$$;
revoke all on function public.fail_review_ai_run(uuid, text, uuid, uuid) from public, anon, authenticated;
grant execute on function public.fail_review_ai_run(uuid, text, uuid, uuid) to service_role;

-- What the page shows: the result for the latest submission only, and where
-- the run stands ('none' | 'running' | 'done' | 'failed' | 'capped').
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
begin
  if not public.is_platform_admin() then
    raise exception 'review help is limited to platform staff' using errcode = '42501';
  end if;
  key := public.review_submission_key(target_org);
  select * into run from public.org_review_ai_runs r where r.org_id = target_org and r.submission_key = key;

  return jsonb_build_object(
    'check', (select jsonb_build_object('output', a.output, 'model', a.model, 'createdAt', a.created_at)
                from public.org_review_assists a
               where a.org_id = target_org and a.kind = 'check' and a.submission_key = key
               order by a.created_at desc limit 1),
    'run', case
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

-- A result recorded the older way (the server's manual "check" and "draft")
-- belongs to the company's current submission too, so it is shown for it.
create or replace function public.record_review_assist(
  target_org  uuid,
  assist_kind text,
  model_name  text,
  assist      jsonb,
  acting_user uuid
)
returns public.org_review_assists
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  saved public.org_review_assists;
begin
  if acting_user is null or not exists (select 1 from public.platform_admins a where a.user_id = acting_user) then
    raise exception 'only platform staff ask for review help' using errcode = '42501';
  end if;

  insert into public.org_review_assists (org_id, kind, model, output, created_by, submission_key)
  values (target_org, assist_kind, model_name, assist, acting_user, public.review_submission_key(target_org))
  returning * into saved;
  return saved;
end;
$$;
revoke all on function public.record_review_assist(uuid, text, text, jsonb, uuid) from public, anon, authenticated;
grant execute on function public.record_review_assist(uuid, text, text, jsonb, uuid) to service_role;
