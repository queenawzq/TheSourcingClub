-- ============================================================================
-- Sign-up security check (20261220310000): the hook's decisions that need no
-- network, who may run what, and the staff flag.
-- ----------------------------------------------------------------------------
-- A token is never sent here: verifying one calls Cloudflare. The token paths
-- (good, bad, reused, Cloudflare unreachable) are checked against a live Auth
-- with Cloudflare's test secrets; see the PR.
-- `pgtapst-` prefixed, every count scoped to its own fixtures.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(14);

insert into auth.users (id, email) values
  ('c7000000-0000-0000-0000-000000000001', 'pst-admin@example.com'),
  ('c7000000-0000-0000-0000-000000000002', 'pst-owner@example.com'),
  ('c7000000-0000-0000-0000-000000000003', 'pst-other@example.com');
insert into public.platform_admins (user_id, note)
values ('c7000000-0000-0000-0000-000000000001', 'pgtapst fixture');
insert into public.orgs (id, type, name, slug) values
  ('d7000000-0000-0000-0000-0000000000f1', 'factory', 'PST Flagged', 'pgtapst-flagged'),
  ('d7000000-0000-0000-0000-0000000000f2', 'factory', 'PST Clear',   'pgtapst-clear');
insert into public.org_members (org_id, user_id, role) values
  ('d7000000-0000-0000-0000-0000000000f1', 'c7000000-0000-0000-0000-000000000002', 'owner'),
  ('d7000000-0000-0000-0000-0000000000f2', 'c7000000-0000-0000-0000-000000000003', 'owner');

-- With no secret, the check is off: everything passes, nothing is recorded.
delete from vault.secrets where name = 'turnstile_secret_key';
select is(
  public.hook_before_user_created('{"user":{"id":"c7000000-0000-0000-0000-0000000000a1","app_metadata":{"provider":"email"},"user_metadata":{}}}'),
  '{}'::jsonb, 'no secret: a sign-up with nothing is let through');
select is((select count(*) from public.signup_security_checks where user_id = 'c7000000-0000-0000-0000-0000000000a1'), 0::bigint,
  'no secret: nothing recorded');

select vault.create_secret('1x0000000000000000000000000000000AA', 'turnstile_secret_key');

select is(
  public.hook_before_user_created('{"user":{"id":"c7000000-0000-0000-0000-0000000000a2","app_metadata":{"provider":"email"},"user_metadata":{"account_type":"brand"}}}') #>> '{error,http_code}',
  '400', 'on: neither a token nor a reason is refused');
select is(
  public.hook_before_user_created('{"user":{"id":"c7000000-0000-0000-0000-0000000000a3","app_metadata":{"provider":"email"},"user_metadata":{"turnstile_unavailable":"load_failed"}}}'),
  '{}'::jsonb, 'on: the check could not run, so the sign-up goes through');
select is((select outcome || '/' || reason from public.signup_security_checks where user_id = 'c7000000-0000-0000-0000-0000000000a3'),
  'not_run/load_failed', '... and it is recorded with the reason');
select is(
  public.hook_before_user_created('{"user":{"id":"c7000000-0000-0000-0000-0000000000a4","app_metadata":{"provider":"google"},"user_metadata":{}}}'),
  '{}'::jsonb, 'on: Google sign-ups are not checked');
select is(
  public.hook_before_user_created('{"user":{"id":"not-a-uuid","app_metadata":{"provider":"email"},"user_metadata":{"turnstile_unavailable":"x"}}}'),
  '{}'::jsonb, 'an error inside the hook lets the sign-up through');

-- The browser's fields never stay on the account.
insert into auth.users (id, email, raw_user_meta_data)
values ('c7000000-0000-0000-0000-0000000000a5', 'pst-strip@example.com',
        '{"full_name":"P","turnstile_token":"t","turnstile_unavailable":"x"}');
select is((select raw_user_meta_data from auth.users where id = 'c7000000-0000-0000-0000-0000000000a5'),
  '{"full_name":"P"}'::jsonb, 'token and reason are removed from the stored metadata');

-- Only Auth runs the hook.
select ok(not has_function_privilege('authenticated', 'public.hook_before_user_created(jsonb)', 'execute'), 'authenticated cannot run the hook');
select ok(not has_function_privilege('anon', 'public.hook_before_user_created(jsonb)', 'execute'), 'anon cannot run the hook');
select ok(has_function_privilege('supabase_auth_admin', 'public.hook_before_user_created(jsonb)', 'execute'), 'Auth can run the hook');

-- The staff flag.
insert into public.signup_security_checks (user_id, outcome, reason)
values ('c7000000-0000-0000-0000-000000000002', 'not_run', 'timeout'),
       ('c7000000-0000-0000-0000-000000000003', 'passed', null);

set local request.jwt.claims = '{"sub":"c7000000-0000-0000-0000-000000000003","email":"pst-other@example.com","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select * from public.admin_signup_check_flags('d7000000-0000-0000-0000-0000000000f1')$$, '42501',
  null, 'a company member cannot read the flags');
select throws_ok($$select count(*) from public.signup_security_checks$$, '42501',
  null, 'nor the table');

set local request.jwt.claims = '{"sub":"c7000000-0000-0000-0000-000000000001","email":"pst-admin@example.com","role":"authenticated"}';
select results_eq(
  $$select org_id, reason from public.admin_signup_check_flags() where org_id in ('d7000000-0000-0000-0000-0000000000f1', 'd7000000-0000-0000-0000-0000000000f2')$$,
  $$values ('d7000000-0000-0000-0000-0000000000f1'::uuid, 'timeout'::text)$$,
  'staff see the flagged company only');

select * from finish();
rollback;
