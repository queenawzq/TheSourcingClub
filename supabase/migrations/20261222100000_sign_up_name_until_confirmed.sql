-- ============================================================================
-- The name on a new account is the one its owner typed.
-- ----------------------------------------------------------------------------
-- user_profiles.full_name is copied once, when the auth.users row is created
-- (handle_new_user). With "Confirm email" on, that row exists before the
-- address is proved, and signing up again with the same address does not
-- create it anew. So the first name typed stayed for good: a typo corrected
-- with Back, or a stranger's name on somebody else's address.
--
-- After the code is entered the app saves what this person typed to their
-- metadata. This copies that name to their profile, only while they belong to
-- no company yet: once colleagues and partners know them by a name, changing
-- metadata does not change it.
--
-- One new function and one new trigger. No existing row, table, policy or
-- function changes, and nothing happens for an account already in a company.
-- ============================================================================

create or replace function public.follow_sign_up_name()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  typed text := nullif(btrim(new.raw_user_meta_data ->> 'full_name'), '');
begin
  if typed is not null
     and not exists (select 1 from public.org_members m where m.user_id = new.id) then
    update public.user_profiles set full_name = typed
     where id = new.id and full_name is distinct from typed;
  end if;
  return new;
end;
$$;

revoke all on function public.follow_sign_up_name() from public, anon, authenticated;

create trigger follow_sign_up_name
  after update of raw_user_meta_data on auth.users
  for each row
  when (old.raw_user_meta_data ->> 'full_name' is distinct from new.raw_user_meta_data ->> 'full_name')
  execute function public.follow_sign_up_name();
