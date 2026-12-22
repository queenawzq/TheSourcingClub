-- ============================================================================
-- The verification queue: latest activity, why each company is waiting, and
-- live updates.
-- ----------------------------------------------------------------------------
-- 1. admin_verification_queue_activity(): per company in the queue, the latest
--    event that needs staff and its kind, and the facts its waiting reason is
--    read from. Never a profile's updated_at: a bulk touch made every row on
--    production read "Updated ~22 hours ago".
--
--      signed_up     orgs.created_at
--      submitted     onboarding_completed_at on the company's profile
--      resubmitted   review_resubmission_email_outbox.resubmitted_at
--      document      documents.created_at of an evidence kind (is_evidence_kind)
--
--    The facts: has_registration (a business_registration document),
--    terms_signed (any terms_acceptances row), info_requested_at (the latest
--    "needs information" decision: org_review_changes, or for requests before
--    those were recorded, the notification the company received), and
--    replied_at (the latest submission or evidence upload; the screen says
--    "Replied" only when it is after the request).
--
-- 2. admin_queue_signals: one row per company, stamped whenever one of those
--    events happens or staff change its review. Staff read it, nobody writes
--    it, and it is in supabase_realtime, so the queue hears a change without
--    a refresh. It carries no data but the company's id and a time.
--
-- Additive: one new function, one new table, triggers. verification_queue_rows()
-- and the two queue functions are unchanged, so the live site keeps working
-- while this is applied.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Latest activity and waiting facts
-- ---------------------------------------------------------------------------

create or replace function public.admin_verification_queue_activity()
returns table (
  org_id            uuid,
  activity_at       timestamptz,
  activity_kind     text,
  has_registration  boolean,
  terms_signed      boolean,
  info_requested_at timestamptz,
  replied_at        timestamptz
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  -- First statement, before any select (see admin_verification_queue).
  if not public.is_platform_admin() then
    raise exception 'this queue is limited to platform staff' using errcode = '42501';
  end if;
  return query
  with companies as (
    select o.id, o.created_at, coalesce(f.onboarding_completed_at, b.onboarding_completed_at) as submitted_at
      from public.orgs o
      left join public.factory_profiles f on f.org_id = o.id
      left join public.brand_profiles b on b.org_id = o.id
     where o.is_demo = false
       and (f.org_id is not null or b.org_id is not null)
  ),
  facts as (
    select c.id,
           c.created_at,
           c.submitted_at,
           (select max(x.resubmitted_at) from public.review_resubmission_email_outbox x where x.org_id = c.id) as resubmitted_at,
           (select max(d.created_at) from public.documents d
             where d.org_id = c.id and public.is_evidence_kind(d.kind)) as document_at,
           exists (select 1 from public.documents d
                    where d.org_id = c.id and d.kind = 'business_registration') as has_registration,
           exists (select 1 from public.terms_acceptances t where t.org_id = c.id) as terms_signed,
           case when r.state = 'needs_information' then coalesce(
             (select max(ch.changed_at) from public.org_review_changes ch
               where ch.org_id = c.id and ch.kind = 'decision' and ch.details->>'state' = 'needs_information'),
             (select max(n.created_at) from public.notifications n
               where n.org_id = c.id and n.kind = 'verification_needs_information'),
             r.updated_at
           ) end as info_requested_at,
           (select max(s.submitted_at) from public.org_review_submissions s where s.org_id = c.id) as submission_at
      from companies c
      left join public.org_reviews r on r.org_id = c.id
  )
  select f.id,
         ev.at,
         ev.kind,
         f.has_registration,
         f.terms_signed,
         f.info_requested_at,
         greatest(f.submission_at, f.resubmitted_at, f.document_at)
    from facts f
    cross join lateral (
      -- The latest of the four; on a tie the more specific event wins.
      select e.at, e.kind
        from (values
          (f.resubmitted_at, 'resubmitted', 1),
          (f.submitted_at,   'submitted',   2),
          (f.document_at,    'document',    3),
          (f.created_at,     'signed_up',   4)
        ) as e(at, kind, rank)
       where e.at is not null
       order by e.at desc, e.rank
       limit 1
    ) ev;
end;
$$;

revoke all on function public.admin_verification_queue_activity() from public, anon;
grant execute on function public.admin_verification_queue_activity() to authenticated;

-- ---------------------------------------------------------------------------
-- 2. A signal staff's open queue listens to
-- ---------------------------------------------------------------------------

create table if not exists public.admin_queue_signals (
  org_id     uuid primary key references public.orgs (id) on delete cascade,
  changed_at timestamptz not null default now()
);
alter table public.admin_queue_signals enable row level security;
revoke all on public.admin_queue_signals from public, anon, authenticated;
grant select on public.admin_queue_signals to authenticated;
grant all on public.admin_queue_signals to service_role;

drop policy if exists admin_queue_signals_staff_read on public.admin_queue_signals;
create policy admin_queue_signals_staff_read on public.admin_queue_signals
  for select to authenticated
  using (public.is_platform_admin());

create or replace function public.signal_admin_queue()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  -- orgs has no org_id: a record field is resolved even in a branch not taken.
  target uuid := (case when tg_table_name = 'orgs' then to_jsonb(new)->>'id' else to_jsonb(new)->>'org_id' end)::uuid;
begin
  insert into public.admin_queue_signals (org_id, changed_at)
  values (target, clock_timestamp())
  on conflict (org_id) do update set changed_at = excluded.changed_at;
  return null;
end;
$$;
revoke all on function public.signal_admin_queue() from public, anon, authenticated;

drop trigger if exists orgs_signal_admin_queue on public.orgs;
create trigger orgs_signal_admin_queue
  after insert on public.orgs
  for each row execute function public.signal_admin_queue();

drop trigger if exists factory_profiles_signal_admin_queue on public.factory_profiles;
create trigger factory_profiles_signal_admin_queue
  after insert or update of onboarding_completed_at, verification_status on public.factory_profiles
  for each row execute function public.signal_admin_queue();

drop trigger if exists brand_profiles_signal_admin_queue on public.brand_profiles;
create trigger brand_profiles_signal_admin_queue
  after insert or update of onboarding_completed_at, verification_status on public.brand_profiles
  for each row execute function public.signal_admin_queue();

drop trigger if exists documents_signal_admin_queue on public.documents;
create trigger documents_signal_admin_queue
  after insert on public.documents
  for each row when (public.is_evidence_kind(new.kind))
  execute function public.signal_admin_queue();

drop trigger if exists terms_acceptances_signal_admin_queue on public.terms_acceptances;
create trigger terms_acceptances_signal_admin_queue
  after insert on public.terms_acceptances
  for each row execute function public.signal_admin_queue();

drop trigger if exists org_reviews_signal_admin_queue on public.org_reviews;
create trigger org_reviews_signal_admin_queue
  after insert or update of state, owner_user_id on public.org_reviews
  for each row execute function public.signal_admin_queue();

drop trigger if exists resubmission_signal_admin_queue on public.review_resubmission_email_outbox;
create trigger resubmission_signal_admin_queue
  after insert on public.review_resubmission_email_outbox
  for each row execute function public.signal_admin_queue();

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'admin_queue_signals'
  ) then
    alter publication supabase_realtime add table public.admin_queue_signals;
  end if;
end;
$$;
