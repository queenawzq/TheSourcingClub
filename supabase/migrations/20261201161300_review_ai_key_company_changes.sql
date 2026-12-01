-- The automatic AI review's key (20261201161200), reviewed: a change the
-- company makes itself while it waits for review (uploading its licence,
-- editing its profile, adding a certificate) starts a fresh run, so a
-- "no registration document" written before the upload does not stay.
--
-- A profile's updated_at is not used: it moves on every update, staff and
-- server writes included. Instead review_member_changes holds, per company,
-- the last time a signed-in member who is not staff changed its profile, a
-- document the review reads, or a certificate. Inserts, edits and deletes
-- all count. Staff edits (already in the key through org_review_changes),
-- server jobs and automatic checks (the photo check) never write it, and
-- nothing writes it on a page view. Staff-only table; same key signature.

create table if not exists public.review_member_changes (
  org_id     uuid primary key references public.orgs (id) on delete cascade,
  changed_at timestamptz not null default now()
);
alter table public.review_member_changes enable row level security;
revoke all on public.review_member_changes from public, anon, authenticated;
grant all on public.review_member_changes to service_role;

create or replace function public.note_review_member_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  row_org uuid;
  row_doc public.documents;
begin
  if coalesce(current_setting('role', true), '') <> 'authenticated' or public.is_platform_admin() then
    return null;
  end if;
  if tg_table_name = 'documents' then
    row_doc := case when tg_op = 'DELETE' then old else new end;
    if row_doc.message_id is not null or row_doc.milestone_update_id is not null or row_doc.order_id is not null
       or row_doc.kind::text not in ('business_registration', 'certificate', 'walkthrough', 'factory_photo', 'logo',
                                     'product_image', 'brand_direction', 'capability_evidence', 'authorisation') then
      return null;
    end if;
    row_org := row_doc.org_id;
  elsif tg_op = 'DELETE' then
    row_org := old.org_id;
  else
    row_org := new.org_id;
  end if;
  if row_org is null then
    return null;
  end if;
  insert into public.review_member_changes as c (org_id, changed_at) values (row_org, clock_timestamp())
  on conflict (org_id) do update set changed_at = greatest(c.changed_at, excluded.changed_at);
  return null;
end;
$$;
revoke all on function public.note_review_member_change() from public, anon, authenticated;

drop trigger if exists factory_profiles_review_member_change on public.factory_profiles;
create trigger factory_profiles_review_member_change after insert or update on public.factory_profiles
  for each row execute function public.note_review_member_change();
drop trigger if exists brand_profiles_review_member_change on public.brand_profiles;
create trigger brand_profiles_review_member_change after insert or update on public.brand_profiles
  for each row execute function public.note_review_member_change();
drop trigger if exists documents_review_member_change on public.documents;
create trigger documents_review_member_change after insert or update or delete on public.documents
  for each row execute function public.note_review_member_change();
drop trigger if exists factory_certifications_review_member_change on public.factory_certifications;
create trigger factory_certifications_review_member_change after insert or update or delete on public.factory_certifications
  for each row execute function public.note_review_member_change();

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
    (select max(c.recorded_at) from public.company_facts c where c.org_id = target_org),
    (select max(e.edited_at) from public.verification_field_edits e where e.org_id = target_org),
    (select max(n.entered_at) from public.registration_number_entries n where n.org_id = target_org),
    (select max(t.reviewed_at) from public.registry_trader_reviews t where t.org_id = target_org),
    (select max(g.checked_at) from public.registry_checks g where g.org_id = target_org and not g.automatic),
    (select max(h.changed_at) from public.org_review_changes h where h.org_id = target_org and h.changed_by is not null),
    (select m.changed_at from public.review_member_changes m where m.org_id = target_org)
  );
$$;
revoke all on function public.review_submission_key(uuid) from public, anon, authenticated;
grant execute on function public.review_submission_key(uuid) to service_role;
