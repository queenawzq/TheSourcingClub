-- ============================================================================
-- The sign-up check (Cap): Auth's "Before user created" hook and its table
-- (20261220300000_signup_check.sql).
--
-- The hook accepts an email sign-up only with a token whose SHA-256 is an
-- unexpired 'token' row, and spends it. Everything else is refused, with the
-- message the app words as "The security check didn't finish. Try again."
-- Keys are stamped 'pgtap-cap-' so the suite only reads its own rows.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(21);

create function pg_temp.event(token text, provider text default 'email')
returns jsonb language sql as $$
  select jsonb_build_object(
    'metadata', jsonb_build_object('name', 'before-user-created'),
    'user', jsonb_build_object(
      'id', gen_random_uuid(),
      'app_metadata', jsonb_build_object('provider', provider),
      'user_metadata', case when token is null then '{}'::jsonb else jsonb_build_object('cap_token', token) end
    )
  )
$$;

create function pg_temp.keep(token text, kind text default 'token', ttl interval default '10 minutes')
returns void language sql as $$
  insert into public.signup_checks (key, kind, expires_at)
  values (encode(extensions.digest(token, 'sha256'), 'hex'), kind, now() + ttl)
$$;

create function pg_temp.refused(answer jsonb) returns boolean language sql as $$
  select (answer #>> '{error,http_code}') = '400'
     and (answer #>> '{error,message}') like 'security_check_failed:%'
$$;

-- Fixtures
select pg_temp.keep('pgtap-cap-valid');
select pg_temp.keep('pgtap-cap-expired', 'token', '-1 minute');
select pg_temp.keep('pgtap-cap-nonce', 'nonce');
select pg_temp.keep('pgtap-cap-google');

-- What the hook decides
select is(public.hook_before_user_created(pg_temp.event('pgtap-cap-valid')), '{}'::jsonb,
  'a valid token lets the sign-up through');
select is((select count(*)::int from public.signup_checks
           where key = encode(extensions.digest('pgtap-cap-valid', 'sha256'), 'hex')), 0,
  'and is spent');
select ok(pg_temp.refused(public.hook_before_user_created(pg_temp.event('pgtap-cap-valid'))),
  'the same token again is refused');
select ok(pg_temp.refused(public.hook_before_user_created(pg_temp.event(null))),
  'no token is refused');
select ok(pg_temp.refused(public.hook_before_user_created(pg_temp.event(''))),
  'an empty token is refused');
select ok(pg_temp.refused(public.hook_before_user_created(pg_temp.event('pgtap-cap-made-up'))),
  'a made-up token is refused');
select ok(pg_temp.refused(public.hook_before_user_created(pg_temp.event('pgtap-cap-expired'))),
  'an expired token is refused');
select ok(pg_temp.refused(public.hook_before_user_created(pg_temp.event('pgtap-cap-nonce'))),
  'a redeemed challenge is not a token');
select ok(pg_temp.refused(public.hook_before_user_created(
    pg_temp.event(encode(extensions.digest('pgtap-cap-google', 'sha256'), 'hex')))),
  'the stored hash itself is not a token');
select is(public.hook_before_user_created(pg_temp.event(null, 'google')), '{}'::jsonb,
  'Google sign-in is not checked');
select is((public.hook_before_user_created(pg_temp.event(null)) #>> '{error,message}'),
  'security_check_failed: The security check didn''t finish. Try again.',
  'the refusal carries the words the app maps');

-- The token does not stay in the account's metadata
insert into auth.users (id, email, raw_user_meta_data)
values ('c8000000-0000-4000-8000-000000000001', 'pgtap-cap-strip@example.test',
        '{"full_name":"Strip Test","cap_token":"pgtap-cap-x"}');
select is((select raw_user_meta_data from auth.users where id = 'c8000000-0000-4000-8000-000000000001'),
  '{"full_name":"Strip Test"}'::jsonb,
  'the token is removed from the metadata on insert');
update auth.users set raw_user_meta_data = raw_user_meta_data || '{"cap_token":"again"}'
where id = 'c8000000-0000-4000-8000-000000000001';
select ok(not (select raw_user_meta_data ? 'cap_token' from auth.users where id = 'c8000000-0000-4000-8000-000000000001'),
  'and on update');

-- Who can reach it
select ok(not has_function_privilege('authenticated', 'public.hook_before_user_created(jsonb)', 'execute'),
  'a signed-in user cannot run the hook');
select ok(has_function_privilege('supabase_auth_admin', 'public.hook_before_user_created(jsonb)', 'execute'),
  'Auth can run the hook');
select ok(has_schema_privilege('supabase_auth_admin', 'public', 'usage'),
  'Auth can reach the schema the hook is in');
select ok(not has_function_privilege('anon', 'public.hook_before_user_created(jsonb)', 'execute'),
  'a signed-out visitor cannot run the hook');
select ok(not exists (
    select 1 from information_schema.routine_privileges
    where routine_schema = 'public' and routine_name = 'hook_before_user_created' and grantee = 'PUBLIC'),
  'nobody can run the hook through PUBLIC');
select ok(not has_table_privilege('authenticated', 'public.signup_checks', 'select'),
  'a signed-in user cannot read the table');
select ok(not has_table_privilege('authenticated', 'public.signup_checks', 'insert'),
  'a signed-in user cannot write to the table');

set local role anon;
select throws_ok($$ select count(*) from public.signup_checks $$, '42501', null,
  'a signed-out visitor cannot read the table');
reset role;

select * from finish();
rollback;
