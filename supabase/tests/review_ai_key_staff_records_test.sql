-- The AI review's key (20261201161200): a staff registry check and a staff
-- edit move it; the photo check, an automatic registry check and a change no
-- person made do not. Fixtures prefixed pgtap-aik-; every read is per fixture.
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

insert into auth.users (id, email) values
  ('c2912013-0000-0000-0000-000000000001', 'pgtap-aik-admin@example.com');
insert into public.platform_admins (user_id) values ('c2912013-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo) values
  ('d2912013-0000-0000-0000-0000000000f1', 'factory', 'AIK Mill', 'pgtap-aik-mill', false);
insert into public.factory_profiles (org_id, country_code, onboarding_completed_at) values
  ('d2912013-0000-0000-0000-0000000000f1', 'GB', '2026-11-20 10:00:00+00');

create or replace function pg_temp.key() returns timestamptz language sql as
  $$ select public.review_submission_key('d2912013-0000-0000-0000-0000000000f1') $$;

select is(pg_temp.key(), '2026-11-20 10:00:00+00'::timestamptz, 'the key starts at the submission');

insert into public.photo_checks (org_id, result, checked_by, created_at)
values ('d2912013-0000-0000-0000-0000000000f1', '{"key":"photos"}', 'c2912013-0000-0000-0000-000000000001', '2026-11-21 10:00:00+00');
select is(pg_temp.key(), '2026-11-20 10:00:00+00'::timestamptz, 'the photo check run on page open does not move the key');

insert into public.registry_checks (org_id, source, result, automatic, checked_at)
values ('d2912013-0000-0000-0000-0000000000f1', 'vies', 'could_not_check', true, '2026-11-22 10:00:00+00');
insert into public.org_review_changes (org_id, kind, details, changed_by, changed_at)
values ('d2912013-0000-0000-0000-0000000000f1', 'address', '{}', null, '2026-11-22 11:00:00+00');
select is(pg_temp.key(), '2026-11-20 10:00:00+00'::timestamptz, 'neither does an automatic registry check or a change no person made');

insert into public.registry_checks (org_id, source, result, automatic, checked_by, checked_at)
values ('d2912013-0000-0000-0000-0000000000f1', 'staff', 'found', false, 'c2912013-0000-0000-0000-000000000001', '2026-11-23 10:00:00+00');
select is(pg_temp.key(), '2026-11-23 10:00:00+00'::timestamptz, 'Record check on the official registry moves the key');

insert into public.org_review_changes (org_id, kind, details, changed_by, changed_at)
values ('d2912013-0000-0000-0000-0000000000f1', 'address', '{"legal_name":"AIK Mill Ltd"}', 'c2912013-0000-0000-0000-000000000001', '2026-11-24 10:00:00+00');
select is(pg_temp.key(), '2026-11-24 10:00:00+00'::timestamptz, 'a staff edit moves the key');

create temp table c1 as select public.claim_review_ai_run('d2912013-0000-0000-0000-0000000000f1', 'c2912013-0000-0000-0000-000000000001') as c;
select is((select (c ->> 'submissionKey')::timestamptz from c1), '2026-11-24 10:00:00+00'::timestamptz, 'and the next run is claimed under it');

select * from finish();
rollback;
