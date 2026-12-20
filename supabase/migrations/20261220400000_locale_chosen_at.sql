-- One language per company (Dec 20). A person's review emails are in the
-- language they chose; a person who never chose gets the company's language
-- (Chinese for a company in CN/HK/TW/MO, see src/shared/approval-message.mjs).
--
-- user_profiles.locale cannot say which: it is 'en' by default, so a person
-- who never chose reads exactly like one who chose English. locale_chosen_at
-- is set whenever locale is written (src/lib/email-language.js writes it only
-- when the person picked a language: ?lang= or the 中文 toggle), and on an
-- insert that sets a language other than the default.
--
-- Add only: the live site keeps reading locale as before, and a reader that
-- does not know this column treats every locale as chosen, as it did.

alter table public.user_profiles add column if not exists locale_chosen_at timestamptz;

-- Chinese was only ever written by someone choosing it. An existing 'en' row
-- cannot be told from the default, so it stays unknown: that person gets the
-- company's language until they choose again.
update public.user_profiles
   set locale_chosen_at = updated_at
 where locale = 'zh' and locale_chosen_at is null;

create or replace function public.stamp_locale_choice()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    -- Never trust a value sent with the row: only a language other than the default is a choice.
    new.locale_chosen_at := case when new.locale is distinct from 'en' then now() end;
  else
    new.locale_chosen_at := now();
  end if;
  return new;
end;
$$;

revoke all on function public.stamp_locale_choice() from public, anon, authenticated;

drop trigger if exists user_profiles_locale_chosen on public.user_profiles;
create trigger user_profiles_locale_chosen
  before insert or update of locale on public.user_profiles
  for each row execute function public.stamp_locale_choice();
