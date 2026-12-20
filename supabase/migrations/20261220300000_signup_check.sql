-- Creating an account takes a solved check (Cap, self-hosted proof of work).
--
-- The sign-up page solves a small proof-of-work puzzle in the background
-- (api/cap-challenge.js, api/cap-redeem.js). The redeem route hands the page a
-- one-time token and keeps only its SHA-256 here. The page sends the token in
-- the sign-up's metadata (`cap_token`), and Auth's "Before user created" hook
-- below accepts the sign-up only if that token's hash is here, unexpired, and
-- not used before; it is deleted as it is used.
--
-- There is no fail-open: the check is served from our own domain, so a page
-- that can reach Create account can reach the check too.
--
-- The hook does nothing until it is turned on (Authentication > Auth Hooks >
-- Before User Created > Postgres > public.hook_before_user_created; locally,
-- supabase/config.toml). Accounts made with the server key
-- (auth.admin.createUser: the seed, e2e, smoke) never reach it.
-- auth.admin.generateLink for a new address does, and is refused while it is on.

create table public.signup_checks (
  -- 'token': the SHA-256 (hex) of a token given to a page that solved the check.
  -- 'nonce': a redeemed challenge, so the same solution cannot be redeemed twice.
  key text primary key,
  kind text not null check (kind in ('token', 'nonce')),
  expires_at timestamptz not null
);

comment on table public.signup_checks is
  'Sign-up check (Cap): redeemed challenges and the hashes of unused sign-up tokens. Server key only.';

alter table public.signup_checks enable row level security;
-- No policies, and no grants: only the server key (api/cap-redeem.js) and the
-- hook below touch it.
revoke all on public.signup_checks from public, anon, authenticated;

create index signup_checks_expires_at on public.signup_checks (expires_at);

-- Auth's "Before user created" hook. Plain SQL: no network, no secret.
create or replace function public.hook_before_user_created(event jsonb)
returns jsonb
language sql
volatile
-- Definer, not invoker: the table then needs no grant to any role, Auth's
-- included, and this function (search_path empty, names qualified, executable
-- by Auth alone) is the only way to read or spend a token.
security definer
set search_path = ''
as $$
  with used as (
    delete from public.signup_checks
    where kind = 'token'
      and expires_at > now()
      and key = encode(
        extensions.digest(coalesce(event #>> '{user,user_metadata,cap_token}', ''), 'sha256'),
        'hex'
      )
      and coalesce(event #>> '{user,user_metadata,cap_token}', '') <> ''
    returning 1
  )
  select case
    -- Only email sign-ups are checked; Google (when turned on) is not.
    when coalesce(event #>> '{user,app_metadata,provider}', 'email') <> 'email' then '{}'::jsonb
    when exists (select 1 from used) then '{}'::jsonb
    else jsonb_build_object(
      'error', jsonb_build_object(
        'http_code', 400,
        'message', 'security_check_failed: The security check didn''t finish. Try again.'
      )
    )
  end
$$;

revoke all on function public.hook_before_user_created(jsonb) from public, anon, authenticated;
grant execute on function public.hook_before_user_created(jsonb) to supabase_auth_admin;
-- Auth must be able to reach the schema to call the hook at all (Supabase's
-- hook docs list this grant). Most projects already allow it through PUBLIC;
-- granting it here means no hosted project depends on that.
grant usage on schema public to supabase_auth_admin;

-- The token is spent by then; it does not belong in the account's metadata.
-- On update too: Auth writes the metadata again after the insert.
create or replace function public.strip_signup_check_token()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.raw_user_meta_data ? 'cap_token' then
    new.raw_user_meta_data := new.raw_user_meta_data - 'cap_token';
  end if;
  return new;
end;
$$;

revoke all on function public.strip_signup_check_token() from public, anon, authenticated;

create trigger strip_signup_check_token
  before insert or update of raw_user_meta_data on auth.users
  for each row execute function public.strip_signup_check_token();
