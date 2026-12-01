-- The AI review's key (20261201161300): an upload or a profile edit by a
-- company member moves it; the page-open photo check, a staff edit of the
-- profile and a member's unrelated file do not. Fixtures prefixed pgtap-aim-.
begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

insert into auth.users (id, email) values
  ('c2912014-0000-0000-0000-000000000001', 'pgtap-aim-admin@example.com'),
  ('c2912014-0000-0000-0000-000000000002', 'pgtap-aim-owner@example.com');
insert into public.platform_admins (user_id) values ('c2912014-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo) values
  ('d2912014-0000-0000-0000-0000000000f1', 'factory', 'AIM Mill', 'pgtap-aim-mill', false);
insert into public.org_members (org_id, user_id, role) values
  ('d2912014-0000-0000-0000-0000000000f1', 'c2912014-0000-0000-0000-000000000002', 'owner');
insert into public.factory_profiles (org_id, country_code, onboarding_completed_at) values
  ('d2912014-0000-0000-0000-0000000000f1', 'GB', '2026-11-20 10:00:00+00');

create or replace function pg_temp.key() returns timestamptz language sql as
  $$ select public.review_submission_key('d2912014-0000-0000-0000-0000000000f1') $$;
create or replace function pg_temp.member_change() returns timestamptz language sql as
  $$ select changed_at from public.review_member_changes where org_id = 'd2912014-0000-0000-0000-0000000000f1' $$;

select is(pg_temp.key(), '2026-11-20 10:00:00+00'::timestamptz, 'the key starts at the submission');

-- The page-open photo check (the server) and a staff edit of the profile: no move.
insert into public.photo_checks (org_id, result, checked_by)
values ('d2912014-0000-0000-0000-0000000000f1', '{"key":"photos"}', 'c2912014-0000-0000-0000-000000000001');
set local request.jwt.claims = '{"sub":"c2912014-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
update public.factory_profiles set intro = 'Edited by staff.' where org_id = 'd2912014-0000-0000-0000-0000000000f1';
reset role;
select is(pg_temp.member_change(), null, 'neither the page-open photo check nor a staff edit counts as the company''s change');
select is(pg_temp.key(), '2026-11-20 10:00:00+00'::timestamptz, 'so the key does not move');

-- A member's file the review does not read: no move.
set local request.jwt.claims = '{"sub":"c2912014-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
insert into public.documents (org_id, kind, bucket, storage_path, file_name)
values ('d2912014-0000-0000-0000-0000000000f1', 'tech_pack', 'org-private', 'd2912014-0000-0000-0000-0000000000f1/pack.pdf', 'pack.pdf');
reset role;
select is(pg_temp.member_change(), null, 'a tech pack is not part of the review');

-- The member uploads its licence: the key moves.
set local request.jwt.claims = '{"sub":"c2912014-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
insert into public.documents (org_id, kind, bucket, storage_path, file_name)
values ('d2912014-0000-0000-0000-0000000000f1', 'business_registration', 'org-private', 'd2912014-0000-0000-0000-0000000000f1/licence.pdf', 'licence.pdf');
reset role;
select ok(pg_temp.key() > '2026-11-20 10:00:00+00'::timestamptz and pg_temp.key() = pg_temp.member_change(), 'a licence uploaded by a member moves the key');

-- The member edits its profile: the key moves again.
update public.review_member_changes set changed_at = '2026-11-25 10:00:00+00' where org_id = 'd2912014-0000-0000-0000-0000000000f1';
set local request.jwt.claims = '{"sub":"c2912014-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
update public.factory_profiles set intro = 'Edited by the company.' where org_id = 'd2912014-0000-0000-0000-0000000000f1';
reset role;
select ok(pg_temp.key() > '2026-11-25 10:00:00+00'::timestamptz, 'a profile edit by a member moves the key');

set local role authenticated;
select throws_ok($$ select * from public.review_member_changes $$, '42501', null, 'the table is not readable by signed-in users');
reset role;

select * from finish();
rollback;
