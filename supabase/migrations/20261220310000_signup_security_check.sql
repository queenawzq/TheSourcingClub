-- ============================================================================
-- Sign-up security check (Cloudflare Turnstile), checked by the database.
-- ----------------------------------------------------------------------------
-- The sign-up form gets a Turnstile token from Cloudflare and sends it in the
-- sign-up's user metadata (`turnstile_token`). Supabase Auth calls
-- `public.hook_before_user_created` before it creates any user; the hook asks
-- Cloudflare whether the token is good.
--
-- It fails open, on purpose. A vendor in mainland China whose browser cannot
-- load Cloudflare's check must still be able to sign up, so:
--   - token good                                  -> allowed, recorded 'passed';
--   - Cloudflare says the token is bad or reused  -> refused (a bot);
--   - no token, and the page says the check could not run
--     (`turnstile_unavailable`)                   -> allowed, recorded 'not_run';
--   - Cloudflare does not answer in time          -> allowed, recorded 'not_run';
--   - no token and no reason at all               -> refused: the form always
--     sends one or the other, so only a script sends neither.
-- Staff see 'not_run' on the company's review page
-- (`admin_signup_check_flags`).
--
-- Off until the secret is in Vault under 'turnstile_secret_key' AND the hook is
-- turned on in the project's Auth settings (see CLAUDE.md, Auth). With no
-- secret the hook allows everything and records nothing, so turning the hook
-- on first changes nothing.
--
-- Only email sign-ups are checked; Google sign-ups are let through. Users made
-- with the server key's `admin.createUser` (seed, smoke, e2e) never reach the
-- hook at all. `admin.generateLink` for an address with no account does, with
-- no fields, and is refused like a bare sign-up: nothing here uses it that way.
--
-- Postgres hooks have a 2 s budget in total; Cloudflare's answer is waited for
-- 1.5 s at most. `security definer` (against Supabase's usual advice for
-- hooks) because the hook reads a Vault secret and calls the `http`
-- extension, neither of which supabase_auth_admin can reach; it is granted to
-- supabase_auth_admin alone.
-- ============================================================================

create extension if not exists http with schema extensions;

create table public.signup_security_checks (
  -- The id Auth gives the user it is about to create. No foreign key: the hook
  -- runs before the row exists.
  user_id    uuid primary key,
  outcome    text not null check (outcome in ('passed', 'not_run')),
  -- Why it did not run: what the page reported ('load_failed', 'timeout',
  -- 'error'), 'verify_unreachable' when Cloudflare did not answer us, or
  -- 'hook_error' when the hook itself failed.
  reason     text,
  created_at timestamptz not null default now()
);

alter table public.signup_security_checks enable row level security;
revoke all on public.signup_security_checks from public, anon, authenticated;

comment on table public.signup_security_checks is
  'One row per sign-up checked by Cloudflare Turnstile (hook_before_user_created). Staff read it through admin_signup_check_flags().';

create or replace function public.signup_security_decision(event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  secret     text;
  new_user   uuid := nullif(event #>> '{user,id}', '')::uuid;
  provider   text := coalesce(event #>> '{user,app_metadata,provider}', 'email');
  meta       jsonb := coalesce(event #> '{user,user_metadata}', '{}'::jsonb);
  token      text := nullif(btrim(coalesce(meta ->> 'turnstile_token', '')), '');
  unavailable text := nullif(btrim(coalesce(meta ->> 'turnstile_unavailable', '')), '');
  ip         text := nullif(event #>> '{metadata,ip_address}', '');
  answer     extensions.http_response;
  verdict    jsonb;
  refused    constant jsonb := jsonb_build_object('error', jsonb_build_object(
    'http_code', 400,
    'message', 'security_check_failed: The security check didn''t finish. Try again.'));
begin
  select s.decrypted_secret into secret
    from vault.decrypted_secrets s
   where s.name = 'turnstile_secret_key'
   order by s.created_at desc
   limit 1;
  if secret is null or btrim(secret) = '' then
    return '{}'::jsonb;
  end if;

  -- Google and any other provider: Cloudflare's check is on the email form only.
  if provider <> 'email' then
    return '{}'::jsonb;
  end if;

  -- Neither field: the form always sends one or the other, so this is a
  -- script calling the sign-up endpoint directly.
  if token is null and unavailable is null then
    return refused;
  end if;

  if token is null then
    insert into public.signup_security_checks (user_id, outcome, reason)
    values (new_user, 'not_run', left(unavailable, 40))
    on conflict (user_id) do nothing;
    return '{}'::jsonb;
  end if;

  begin
    perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '1500');
    perform extensions.http_set_curlopt('CURLOPT_CONNECTTIMEOUT_MS', '1000');
    answer := extensions.http((
      'POST',
      'https://challenges.cloudflare.com/turnstile/v0/siteverify',
      array[]::extensions.http_header[],
      'application/x-www-form-urlencoded',
      'secret=' || extensions.urlencode(secret)
        || '&response=' || extensions.urlencode(token)
        || coalesce('&remoteip=' || extensions.urlencode(ip), '')
    )::extensions.http_request);
    perform extensions.http_reset_curlopt();
  exception when others then
    perform extensions.http_reset_curlopt();
    answer := null;
  end;

  if answer is null or answer.status <> 200 then
    insert into public.signup_security_checks (user_id, outcome, reason)
    values (new_user, 'not_run', 'verify_unreachable')
    on conflict (user_id) do nothing;
    return '{}'::jsonb;
  end if;

  begin
    verdict := answer.content::jsonb;
  exception when others then
    verdict := null;
  end;

  if verdict is null or (verdict ->> 'success') is null
     or (coalesce((verdict ->> 'success')::boolean, false) = false
         and verdict -> 'error-codes' ? 'internal-error') then
    -- Cloudflare answered but could not decide: its fault, not the person's.
    insert into public.signup_security_checks (user_id, outcome, reason)
    values (new_user, 'not_run', 'verify_unreachable')
    on conflict (user_id) do nothing;
    return '{}'::jsonb;
  end if;

  if (verdict ->> 'success')::boolean then
    insert into public.signup_security_checks (user_id, outcome, reason)
    values (new_user, 'passed', null)
    on conflict (user_id) do nothing;
    return '{}'::jsonb;
  end if;

  return refused;
end;
$$;

revoke all on function public.signup_security_decision(jsonb) from public, anon, authenticated;

-- The hook Auth calls. Any error of ours would refuse every sign-up (Auth
-- treats a failing hook as a refusal), so an unexpected error lets the
-- sign-up through and is recorded like a check that did not run.
create or replace function public.hook_before_user_created(event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return public.signup_security_decision(event);
exception when others then
  begin
    insert into public.signup_security_checks (user_id, outcome, reason)
    values (nullif(event #>> '{user,id}', '')::uuid, 'not_run', 'hook_error')
    on conflict (user_id) do nothing;
  exception when others then
    null;
  end;
  return '{}'::jsonb;
end;
$$;

revoke all on function public.hook_before_user_created(jsonb) from public, anon, authenticated;
grant execute on function public.hook_before_user_created(jsonb) to supabase_auth_admin;

-- ---------------------------------------------------------------------------
-- The token and the marker are for the hook only: keep them out of the
-- account's stored metadata.
-- ---------------------------------------------------------------------------
create or replace function public.strip_signup_check_fields()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.raw_user_meta_data ? 'turnstile_token' or new.raw_user_meta_data ? 'turnstile_unavailable' then
    new.raw_user_meta_data := new.raw_user_meta_data - 'turnstile_token' - 'turnstile_unavailable';
  end if;
  return new;
end;
$$;

revoke all on function public.strip_signup_check_fields() from public, anon, authenticated;

-- Auth writes the metadata again after the insert, so on update too.
create trigger strip_signup_check_fields
  before insert or update of raw_user_meta_data on auth.users
  for each row execute function public.strip_signup_check_fields();

-- ---------------------------------------------------------------------------
-- Staff: companies one of whose members signed up without the check running.
-- `target_org` null lists every such company (for the verification queue).
-- ---------------------------------------------------------------------------
create or replace function public.admin_signup_check_flags(target_org uuid default null)
returns table (org_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return query
    select distinct on (m.org_id) m.org_id, c.reason
      from public.org_members m
      join public.signup_security_checks c on c.user_id = m.user_id
     where c.outcome = 'not_run'
       and (target_org is null or m.org_id = target_org)
     order by m.org_id, c.created_at;
end;
$$;

revoke all on function public.admin_signup_check_flags(uuid) from public, anon;
grant execute on function public.admin_signup_check_flags(uuid) to authenticated;
