-- A company's profile is of the company's type (review of 20261129100100).
--
-- A staff switch deletes the old type's profile, but a member's open tab still
-- shows the old type's onboarding, which saves every step as an upsert. The
-- profile policies let any member insert, so the old profile came back: two
-- profiles, two queue rows, and (factory turned brand) an approval refused by
-- the registry guard, which reads any factory profile as a factory.
--
-- A signed-in user may insert a profile, or move one to another company, only
-- when the company is that type. Reading the type FOR SHARE waits for a switch
-- in progress, as guard_party_org_type does. Staff are let through: the switch
-- itself inserts the new type's profile a statement before it sets the type.
-- Functions running as the server (service role, the seed) are not signed-in
-- users and are not affected.

create or replace function public.guard_profile_org_type()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  wanted public.org_type := case tg_table_name when 'factory_profiles' then 'factory'::public.org_type else 'brand'::public.org_type end;
begin
  if coalesce(current_setting('role', true), '') <> 'authenticated' then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.org_id is not distinct from old.org_id then
    return new;
  end if;
  if public.is_platform_admin() then
    return new;
  end if;
  perform 1 from public.orgs o where o.id = new.org_id and o.type = wanted for share;
  if not found then
    raise exception 'This company''s account type was changed. Refresh the page.'
      using errcode = '42501', hint = 'org_type_changed';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_profile_org_type() from public, anon, authenticated;

drop trigger if exists factory_profiles_org_type on public.factory_profiles;
create trigger factory_profiles_org_type before insert or update of org_id on public.factory_profiles
  for each row execute function public.guard_profile_org_type();
drop trigger if exists brand_profiles_org_type on public.brand_profiles;
create trigger brand_profiles_org_type before insert or update of org_id on public.brand_profiles
  for each row execute function public.guard_profile_org_type();
