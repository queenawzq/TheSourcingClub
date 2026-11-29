-- Staff can switch a company between brand and factory, before approval only
-- (Nov 29). 20261127100000 made a company's type fixed for the company itself
-- (signed-in users hold no UPDATE on orgs); this is the one staff-only path.
--
-- admin_set_org_type(target_org, new_type):
--   * staff only, the check first, before any select
--   * refused once the company was ever approved (a review, a credit grant, a
--     reopening, an approval notice or a recorded approval decision), when new_type is the
--     current type, and when the company has any request, quote or order
--     (a request, an invitation to quote, a quote, or a production order)
--   * in one transaction, under the company's row lock: sets the type; moves
--     the answers that exist on both sides (legal name, website, location,
--     year founded, introduction) to the new type's profile; removes the old
--     side's profile, its chips, capacity and matching answers; the new side
--     starts unfinished (not complete, not published); the review row goes
--     (it asked for the old type's things) and the audit row keeps it
--   * keeps the people, the email and password, files and the registration
--     document, and any terms it signed (a record of what was signed)
--   * writes an audit row, readable by staff only
-- The company lands in the new type's onboarding at its next sign-in, since
-- onboarding follows orgs.type.

create table public.org_type_changes (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.orgs (id) on delete cascade,
  from_type    public.org_type not null,
  to_type      public.org_type not null,
  changed_by   uuid references auth.users (id) on delete set null,
  changed_at   timestamptz not null default now(),
  prior_review_state public.org_review_state,
  prior_review_note  text,
  cleared      jsonb not null default '{}'::jsonb
);
create index org_type_changes_org_idx on public.org_type_changes (org_id, changed_at desc);

alter table public.org_type_changes enable row level security;
revoke all on public.org_type_changes from anon, authenticated;
grant select on public.org_type_changes to authenticated;
create policy org_type_changes_staff_read on public.org_type_changes
  for select to authenticated using (public.is_platform_admin());

create or replace function public.admin_set_org_type(target_org uuid, new_type public.org_type)
returns public.org_type_changes
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  company public.orgs;
  review  public.org_reviews;
  entry   public.org_type_changes;
  links   integer := 0;
  gone    integer := 0;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may change a company''s type' using errcode = '42501';
  end if;

  select * into company from public.orgs o where o.id = target_org for update;
  if not found then
    raise exception 'org not found' using errcode = 'P0002';
  end if;
  if company.type = new_type then
    raise exception 'the company is already a %', new_type using errcode = '22023';
  end if;

  select * into review from public.org_reviews r where r.org_id = target_org;
  -- Ever approved, not only approved now: a verified company that renames
  -- itself or changes its number is reopened and then looks unapproved.
  if review.state = 'approved'
     or exists (select 1 from public.credit_ledger l where l.org_id = target_org and l.reason = 'onboarding_grant')
     or exists (select 1 from public.verification_reopenings v where v.org_id = target_org)
     or exists (select 1 from public.notifications n where n.org_id = target_org and n.kind = 'verification_approved')
     or exists (select 1 from public.org_review_changes c where c.org_id = target_org and c.kind = 'decision' and c.details ->> 'state' = 'approved')
     or exists (select 1 from public.factory_profiles f where f.org_id = target_org and f.verification_status = 'verified')
     or exists (select 1 from public.brand_profiles b where b.org_id = target_org and b.verification_status = 'verified') then
    raise exception 'the type can''t be changed after approval' using errcode = '22023';
  end if;

  if exists (select 1 from public.rfqs where brand_org_id = target_org)
     or exists (select 1 from public.rfq_invitations where factory_org_id = target_org)
     or exists (select 1 from public.quotes where factory_org_id = target_org)
     or exists (select 1 from public.production_orders
                 where brand_org_id = target_org or factory_org_id = target_org) then
    raise exception 'the company has requests, quotes or orders, so its type can''t be changed'
      using errcode = '22023';
  end if;

  -- Answers that exist on both sides travel; the rest of the old side goes.
  if company.type = 'brand' then
    delete from public.taxonomy_links where org_id = target_org and subject_type = 'brand_profile';
    get diagnostics links = row_count;
    insert into public.factory_profiles (org_id, legal_name, website_url, location, founded_year, intro)
    select b.org_id, b.legal_name, b.website_url, b.hq_location, b.founded_year, b.intro
      from public.brand_profiles b where b.org_id = target_org
    on conflict (org_id) do nothing;
    insert into public.factory_profiles (org_id) values (target_org) on conflict (org_id) do nothing;
    delete from public.brand_profiles where org_id = target_org;
    get diagnostics gone = row_count;
  else
    delete from public.taxonomy_links where org_id = target_org and subject_type = 'factory_profile';
    get diagnostics links = row_count;
    delete from public.factory_capacity_months where org_id = target_org;
    delete from public.factory_capacity where org_id = target_org;
    delete from public.factory_rfq_organization where org_id = target_org;
    insert into public.brand_profiles (org_id, legal_name, website_url, hq_location, founded_year, intro)
    select f.org_id, f.legal_name, f.website_url, f.location, f.founded_year, f.intro
      from public.factory_profiles f where f.org_id = target_org
    on conflict (org_id) do nothing;
    insert into public.brand_profiles (org_id) values (target_org) on conflict (org_id) do nothing;
    -- matching facts and evidence go with the profile (on delete cascade)
    delete from public.factory_profiles where org_id = target_org;
    get diagnostics gone = row_count;
  end if;

  -- A "profile submitted" email not yet sent (pending, sending or failed: the
  -- server retries all three) is for the old type; its key (company,
  -- recipient) would block the new type's.
  delete from public.onboarding_submission_email_outbox o where o.org_id = target_org and o.status <> 'sent';

  update public.orgs set type = new_type where id = target_org;
  delete from public.org_reviews where org_id = target_org;

  insert into public.org_type_changes (org_id, from_type, to_type, changed_by, prior_review_state, prior_review_note, cleared)
  values (target_org, company.type, new_type, auth.uid(), review.state, review.note,
          jsonb_build_object('chips', links, 'profile_rows', gone))
  returning * into entry;
  return entry;
end;
$$;

revoke all on function public.admin_set_org_type(uuid, public.org_type) from public, anon;
grant execute on function public.admin_set_org_type(uuid, public.org_type) to authenticated;

-- A request, an invitation to quote, a quote or an order is made by the right
-- type of company. An insert takes only a key-share lock on the company, so
-- one racing a switch could land after it: reading the type FOR SHARE waits
-- for the switch (which holds the row FOR UPDATE) and sees the new type.
create or replace function public.guard_party_org_type()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  brand_id uuid;
  factory_id uuid;
  wrong text;
begin
  if tg_table_name in ('rfqs', 'production_orders') then
    brand_id := (to_jsonb(new) ->> 'brand_org_id')::uuid;
  end if;
  if tg_table_name in ('rfq_invitations', 'quotes', 'production_orders') then
    factory_id := (to_jsonb(new) ->> 'factory_org_id')::uuid;
  end if;
  if brand_id is not null then
    perform 1 from public.orgs o where o.id = brand_id and o.type = 'brand' for share;
    if not found then wrong := 'brand'; end if;
  end if;
  if factory_id is not null and wrong is null then
    perform 1 from public.orgs o where o.id = factory_id and o.type = 'factory' for share;
    if not found then wrong := 'factory'; end if;
  end if;
  if wrong is not null then
    raise exception 'the company is not a % (its type may have just changed)', wrong using errcode = '22023';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_party_org_type() from public, anon, authenticated;

create trigger rfqs_party_org_type before insert on public.rfqs
  for each row execute function public.guard_party_org_type();
create trigger rfq_invitations_party_org_type before insert on public.rfq_invitations
  for each row execute function public.guard_party_org_type();
create trigger quotes_party_org_type before insert on public.quotes
  for each row execute function public.guard_party_org_type();
create trigger production_orders_party_org_type before insert on public.production_orders
  for each row execute function public.guard_party_org_type();
