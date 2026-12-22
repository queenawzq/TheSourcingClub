-- The name typed at sign-up reaches the profile until the person is in a
-- company (20261222100000).
begin;
select plan(5);

insert into auth.users (id, email, raw_user_meta_data) values
  ('5a5a0000-0000-4000-8000-000000000001', 'pgtap-name-1@example.com', '{"full_name":"First Typed"}'),
  ('5a5a0000-0000-4000-8000-000000000002', 'pgtap-name-2@example.com', '{"full_name":"Known Colleague"}');
insert into public.orgs (id, type, name, slug) values
  ('5a5a0000-0000-4000-8000-0000000000a1', 'brand', 'pgTAP Name Co', 'pgtap-name-co');
insert into public.org_members (org_id, user_id, role) values
  ('5a5a0000-0000-4000-8000-0000000000a1', '5a5a0000-0000-4000-8000-000000000002', 'owner');

update auth.users set raw_user_meta_data = raw_user_meta_data || '{"full_name":"Real Owner"}'
 where id = '5a5a0000-0000-4000-8000-000000000001';
select is((select full_name from public.user_profiles where id = '5a5a0000-0000-4000-8000-000000000001'),
  'Real Owner', 'with no company yet, the name typed last is the profile''s');

update auth.users set raw_user_meta_data = raw_user_meta_data || '{"full_name":"  "}'
 where id = '5a5a0000-0000-4000-8000-000000000001';
select is((select full_name from public.user_profiles where id = '5a5a0000-0000-4000-8000-000000000001'),
  'Real Owner', 'a blank name changes nothing');

update auth.users set raw_user_meta_data = raw_user_meta_data || '{"full_name":"Somebody Else"}'
 where id = '5a5a0000-0000-4000-8000-000000000002';
select is((select full_name from public.user_profiles where id = '5a5a0000-0000-4000-8000-000000000002'),
  'Known Colleague', 'someone in a company keeps the name their colleagues know');

select ok(not has_function_privilege('authenticated', 'public.follow_sign_up_name()', 'execute'), 'signed-in users cannot call it');
select ok(not has_function_privilege('anon', 'public.follow_sign_up_name()', 'execute'), 'nor can visitors');

select * from finish();
rollback;
