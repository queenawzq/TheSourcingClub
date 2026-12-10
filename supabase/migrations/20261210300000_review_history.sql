-- ============================================================================
-- The verification History tab (staff only)
-- ----------------------------------------------------------------------------
-- The review page's History tab lists what happened to a company's review:
-- when it sent its profile (and sent it back), signed the terms, uploaded its
-- evidence, what staff checked and changed, and each decision with what the
-- company was told. Most of that is already recorded:
--
--   decisions and staff checks   org_review_changes (who and when, since Nov 24)
--   what the company was told    notifications (verification_* kinds)
--   sent back for review         review_resubmission_email_outbox (rows are kept)
--   first submission             onboarding_completed_at on the profile
--   terms                        terms_acceptances
--   files                        documents (only while the file exists)
--   automatic registry checks    registry_checks
--   staff photo results          verification_signals
--   reasons, read corrections    verification_check_reasons, verification_field_edits
--   account type changes         org_type_changes
--
-- What was missing, and is added here:
--   1. Who sent the profile. org_review_submissions records each submission
--      and resubmission with the person, from now on; earlier ones are copied
--      in without a person (the company is named instead).
--   2. The note and the badge of a decision. log_review_decision() now keeps
--      the note in the decision row, and an approval's trust tier is added to
--      it in the same transaction. Earlier decisions read their note from the
--      notification the company received.
--   3. What happened to the files. documents rows are deleted with the file,
--      so a file the company removed vanished from the history, with any
--      staff review of it. org_document_events records each upload, removal
--      and staff file review of the evidence kinds when it happens; files
--      already there are copied in once, at their upload time.
--
-- admin_review_history() reads it all, staff only: the is_platform_admin()
-- test is its first statement, before any select.
--
-- Additive: two new tables, new triggers, one replaced trigger function
-- (same trigger, the note added to its details) and one new function. Safe
-- with the old site live.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Who sent the profile, and when
-- ---------------------------------------------------------------------------

create table if not exists public.org_review_submissions (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.orgs (id) on delete cascade,
  kind         text not null check (kind in ('submitted', 'resubmitted')),
  submitted_by uuid references auth.users (id) on delete set null,
  submitted_at timestamptz not null,
  unique (org_id, kind, submitted_at)
);
create index if not exists org_review_submissions_org_idx on public.org_review_submissions (org_id, submitted_at);
alter table public.org_review_submissions enable row level security;
revoke all on public.org_review_submissions from public, anon, authenticated;
grant all on public.org_review_submissions to service_role;

-- The first submission: the profile's onboarding finished by the company.
-- An approval that finishes a signup left open (tsc.staff_approval) is staff's
-- decision, not a submission.
create or replace function public.log_profile_submission()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.onboarding_completed_at is not null
     and (tg_op = 'INSERT' or old.onboarding_completed_at is null)
     and coalesce(current_setting('tsc.staff_approval', true), '') <> 'on' then
    insert into public.org_review_submissions (org_id, kind, submitted_by, submitted_at)
    values (new.org_id, 'submitted', auth.uid(), new.onboarding_completed_at)
    on conflict do nothing;
  end if;
  return null;
end;
$$;
revoke all on function public.log_profile_submission() from public, anon, authenticated;

drop trigger if exists factory_profiles_submission_history on public.factory_profiles;
create trigger factory_profiles_submission_history
  after insert or update of onboarding_completed_at on public.factory_profiles
  for each row execute function public.log_profile_submission();

drop trigger if exists brand_profiles_submission_history on public.brand_profiles;
create trigger brand_profiles_submission_history
  after insert or update of onboarding_completed_at on public.brand_profiles
  for each row execute function public.log_profile_submission();

-- Sent back after a request for more information: the same moment the
-- resubmission email to the operations inbox records (new.updated_at).
create or replace function public.log_review_resubmission()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if old.state = 'needs_information' and new.state = 'ready_for_review' then
    insert into public.org_review_submissions (org_id, kind, submitted_by, submitted_at)
    values (new.org_id, 'resubmitted', auth.uid(), new.updated_at)
    on conflict do nothing;
  end if;
  return null;
end;
$$;
revoke all on function public.log_review_resubmission() from public, anon, authenticated;

drop trigger if exists org_reviews_resubmission_history on public.org_reviews;
create trigger org_reviews_resubmission_history
  after update of state on public.org_reviews
  for each row execute function public.log_review_resubmission();

-- What happened before this migration, without the person.
insert into public.org_review_submissions (org_id, kind, submitted_at)
select f.org_id, 'submitted', f.onboarding_completed_at
  from public.factory_profiles f
 where f.onboarding_completed_at is not null
   and not exists (select 1 from public.notifications n
                    where n.org_id = f.org_id and n.kind = 'verification_approved'
                      and n.created_at = f.onboarding_completed_at)
on conflict do nothing;

insert into public.org_review_submissions (org_id, kind, submitted_at)
select b.org_id, 'submitted', b.onboarding_completed_at
  from public.brand_profiles b
 where b.onboarding_completed_at is not null
   and not exists (select 1 from public.notifications n
                    where n.org_id = b.org_id and n.kind = 'verification_approved'
                      and n.created_at = b.onboarding_completed_at)
on conflict do nothing;

insert into public.org_review_submissions (org_id, kind, submitted_at)
select x.org_id, 'resubmitted', x.resubmitted_at
  from public.review_resubmission_email_outbox x
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- 2. A decision keeps its note, and an approval its badge
-- ---------------------------------------------------------------------------

-- 20261124350000's function, with the note the decision carried.
create or replace function public.log_review_decision()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.state in ('approved', 'declined', 'needs_information')
     and (tg_op = 'INSERT' or old.state is distinct from new.state) then
    insert into public.org_review_changes (org_id, kind, details, changed_by, changed_at)
    values (new.org_id, 'decision',
            jsonb_strip_nulls(jsonb_build_object('state', new.state::text, 'note', nullif(btrim(new.note), ''))),
            coalesce(new.decided_by, auth.uid()), clock_timestamp());
  end if;
  return null;
end;
$$;
revoke all on function public.log_review_decision() from public, anon, authenticated;

-- admin_review_decision_with_tier sets the tier after the decision, in the
-- same transaction: every decision row written in it has changed_at >= now(),
-- and none written before it does.
create or replace function public.log_approval_tier()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  -- Not only a change: Basic is the column's default, and approving as Basic
  -- sets it to the value it already holds.
  if new.trust_tier is not null then
    update public.org_review_changes c
       set details = c.details || jsonb_build_object('tier', new.trust_tier::text)
     where c.org_id = new.org_id
       and c.kind = 'decision'
       and c.details ->> 'state' = 'approved'
       and c.changed_at >= now();
  end if;
  return null;
end;
$$;
revoke all on function public.log_approval_tier() from public, anon, authenticated;

drop trigger if exists factory_profiles_approval_tier_history on public.factory_profiles;
create trigger factory_profiles_approval_tier_history
  after update of trust_tier on public.factory_profiles
  for each row execute function public.log_approval_tier();

-- ---------------------------------------------------------------------------
-- 3. What happened to the evidence files
-- ---------------------------------------------------------------------------

create table if not exists public.org_document_events (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.orgs (id) on delete cascade,
  document_id   uuid not null,
  event         text not null check (event in ('uploaded', 'removed', 'reviewed')),
  document_kind text not null,
  file_name     text not null,
  status        text,
  note          text,
  actor         uuid references auth.users (id) on delete set null,
  at            timestamptz not null default clock_timestamp()
);
create index if not exists org_document_events_org_idx on public.org_document_events (org_id, at);
create index if not exists org_document_events_document_idx on public.org_document_events (document_id);
alter table public.org_document_events enable row level security;
revoke all on public.org_document_events from public, anon, authenticated;
grant all on public.org_document_events to service_role;

create or replace function public.is_evidence_kind(kind public.document_kind)
returns boolean
language sql
immutable
as $$ select kind::text in ('business_registration', 'certificate', 'authorisation', 'factory_photo', 'walkthrough') $$;

create or replace function public.log_document_event()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_evidence_kind(case when tg_op = 'DELETE' then old.kind else new.kind end) then
    return null;
  end if;
  if tg_op = 'INSERT' then
    insert into public.org_document_events (org_id, document_id, event, document_kind, file_name, actor, at)
    values (new.org_id, new.id, 'uploaded', new.kind::text, new.file_name, coalesce(new.uploaded_by, auth.uid()), new.created_at);
  elsif tg_op = 'DELETE' then
    -- A company being deleted takes its files with it: nothing to record.
    if exists (select 1 from public.orgs o where o.id = old.org_id) then
      insert into public.org_document_events (org_id, document_id, event, document_kind, file_name, actor)
      values (old.org_id, old.id, 'removed', old.kind::text, old.file_name, auth.uid());
    end if;
  elsif new.reviewed_at is not null and new.reviewed_at is distinct from old.reviewed_at then
    insert into public.org_document_events (org_id, document_id, event, document_kind, file_name, status, note, actor, at)
    values (new.org_id, new.id, 'reviewed', new.kind::text, new.file_name, new.status::text, new.review_note,
            coalesce(new.reviewed_by, auth.uid()), new.reviewed_at);
  end if;
  return null;
end;
$$;
revoke all on function public.log_document_event() from public, anon, authenticated;

drop trigger if exists documents_history on public.documents;
create trigger documents_history
  after insert or delete or update of reviewed_at on public.documents
  for each row execute function public.log_document_event();

-- The files already there, once.
insert into public.org_document_events (org_id, document_id, event, document_kind, file_name, actor, at)
select d.org_id, d.id, 'uploaded', d.kind::text, d.file_name, d.uploaded_by, d.created_at
  from public.documents d
 where public.is_evidence_kind(d.kind)
   and not exists (select 1 from public.org_document_events e where e.document_id = d.id and e.event = 'uploaded');
insert into public.org_document_events (org_id, document_id, event, document_kind, file_name, status, note, actor, at)
select d.org_id, d.id, 'reviewed', d.kind::text, d.file_name, d.status::text, d.review_note, d.reviewed_by, d.reviewed_at
  from public.documents d
 where public.is_evidence_kind(d.kind) and d.reviewed_at is not null
   and not exists (select 1 from public.org_document_events e where e.document_id = d.id and e.event = 'reviewed');

-- ---------------------------------------------------------------------------
-- 4. The history, newest first
-- ---------------------------------------------------------------------------
-- [{ id, kind, at, actorName, actorRole, data }]
--   kind       submitted | resubmitted | terms | decision | change | upload |
--              removal | file_review | photo_check | check_reason | field_edit |
--              type_change | registry_auto
--   actorRole  company | staff | system; actorName null when not recorded.
-- Staff-only content (notes, who checked what) never leaves this function for
-- anyone but staff.

create or replace function public.admin_review_history(target_org uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may read the review history' using errcode = '42501';
  end if;

  return coalesce((
    with decisions as (
      select c.id, c.changed_at, c.changed_by, c.details
        from public.org_review_changes c
       where c.org_id = target_org and c.kind = 'decision'
    ),
    events as (
      -- Sent for review, and sent back.
      select s.id::text as id, s.kind, s.submitted_at as at, s.submitted_by as actor,
             'company'::text as role, '{}'::jsonb as data
        from public.org_review_submissions s
       where s.org_id = target_org

      union all
      -- The terms.
      select t.id::text, 'terms', t.accepted_at, t.accepted_by, 'company',
             jsonb_build_object('version', t.terms_version)
        from public.terms_acceptances t
       where t.org_id = target_org

      union all
      -- Decisions logged since Nov 24, with the note the company was told
      -- (kept in the row from this migration; before it, the notification
      -- written in the same transaction).
      select d.id::text, 'decision', d.changed_at, d.changed_by, 'staff',
             jsonb_strip_nulls(jsonb_build_object(
               'state', d.details ->> 'state',
               'tier', d.details ->> 'tier',
               'note', coalesce(d.details ->> 'note', (
                 select n.body from public.notifications n
                  where n.org_id = target_org
                    and n.kind = 'verification_' || (d.details ->> 'state')
                    and n.created_at between d.changed_at - interval '1 minute' and d.changed_at
                  order by n.created_at desc limit 1))))
        from decisions d

      union all
      -- Decisions from before Nov 24: the notification is the only record.
      select n.id::text, 'decision', n.created_at, null::uuid, 'staff',
             jsonb_strip_nulls(jsonb_build_object(
               'state', substr(n.kind, length('verification_') + 1), 'note', n.body))
        from public.notifications n
       where n.org_id = target_org
         and n.kind in ('verification_approved', 'verification_declined', 'verification_needs_information')
         and not exists (select 1 from decisions d
                          where d.details ->> 'state' = substr(n.kind, length('verification_') + 1)
                            and d.changed_at between n.created_at and n.created_at + interval '1 minute')

      union all
      -- Staff checks and corrections (the lines the review page already words).
      select c.id::text, 'change', c.changed_at, c.changed_by, 'staff',
             jsonb_build_object('kind', c.kind, 'details', c.details)
        from public.org_review_changes c
       where c.org_id = target_org and c.kind <> 'decision'

      union all
      -- Evidence uploaded and removed, and files staff reviewed on their own
      -- (review_document): the log, which keeps a removed file's name.
      select f.id::text,
             case f.event when 'uploaded' then 'upload' when 'removed' then 'removal' else 'file_review' end,
             f.at, f.actor, case when f.event = 'reviewed' then 'staff' else 'company' end,
             jsonb_strip_nulls(jsonb_build_object('documentKind', f.document_kind, 'fileName', f.file_name,
                                                  'status', f.status, 'note', f.note))
        from public.org_document_events f
       where f.org_id = target_org

      union all
      -- Staff's result on a photo.
      select v.id::text, 'photo_check', v.checked_at, v.checked_by, 'staff',
             jsonb_strip_nulls(jsonb_build_object('result', v.result, 'note', v.note,
               'fileName', (select f.file_name from public.org_document_events f
                             where f.org_id = target_org and f.document_id = v.subject_id
                             order by f.at desc limit 1)))
        from public.verification_signals v
       where v.org_id = target_org and v.kind = 'photo' and not v.automatic

      union all
      select r.id::text, 'check_reason', r.reasoned_at, r.reasoned_by, 'staff',
             jsonb_strip_nulls(jsonb_build_object('check', r.check_key, 'note', r.note,
               'certificate', (select t.label_en from public.factory_certifications c
                                 join public.taxonomy_terms t on t.id = c.term_id
                                where c.org_id = target_org and c.id = r.subject_id)))
        from public.verification_check_reasons r
       where r.org_id = target_org

      union all
      select e.id::text, 'field_edit', e.edited_at, e.edited_by, 'staff',
             jsonb_strip_nulls(jsonb_build_object('group', e.group_key, 'field', e.field_key, 'to', e.value_after))
        from public.verification_field_edits e
       where e.org_id = target_org

      union all
      select t.id::text, 'type_change', t.changed_at, t.changed_by, 'staff',
             jsonb_build_object('from', t.from_type::text, 'to', t.to_type::text)
        from public.org_type_changes t
       where t.org_id = target_org

      union all
      -- Registry checks the server ran; staff's own are in org_review_changes.
      select g.id::text, 'registry_auto', g.checked_at, null::uuid, 'system',
             jsonb_strip_nulls(jsonb_build_object('source', g.source, 'result', g.result, 'country', g.country_code))
        from public.registry_checks g
       where g.org_id = target_org and g.automatic
    )
    select jsonb_agg(jsonb_build_object(
             'id', e.kind || ':' || e.id,
             'kind', e.kind,
             'at', e.at,
             'actorName', coalesce(nullif(btrim(p.full_name), ''), u.email::text),
             'actorRole', case when e.role = 'company' and a.user_id is not null then 'staff' else e.role end,
             'data', e.data)
             order by e.at desc, e.kind, e.id)
      from events e
      left join auth.users u on u.id = e.actor
      left join public.user_profiles p on p.id = e.actor
      left join public.platform_admins a on a.user_id = e.actor
  ), '[]'::jsonb);
end;
$$;
revoke all on function public.admin_review_history(uuid) from public, anon;
grant execute on function public.admin_review_history(uuid) to authenticated;
