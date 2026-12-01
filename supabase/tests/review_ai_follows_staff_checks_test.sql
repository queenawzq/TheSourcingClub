-- The automatic AI review, reviewed (20261201161100): a staff check is a new
-- key, an approved company gets no new run and keeps its last result, the
-- lease outlasts the route, and a key with a result is never claimed again.
-- Fixtures prefixed pgtap-aic-; every count filters on fixture ids.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

insert into auth.users (id, email) values
  ('c2912012-0000-0000-0000-000000000001', 'pgtap-aic-admin@example.com'),
  ('c2912012-0000-0000-0000-000000000002', 'pgtap-aic-owner@example.com');
insert into public.platform_admins (user_id) values ('c2912012-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo) values
  ('d2912012-0000-0000-0000-0000000000f1', 'factory', 'AIC Mill', 'pgtap-aic-mill', false);
insert into public.org_members (org_id, user_id, role) values
  ('d2912012-0000-0000-0000-0000000000f1', 'c2912012-0000-0000-0000-000000000002', 'owner');
insert into public.factory_profiles (org_id, country_code, onboarding_completed_at) values
  ('d2912012-0000-0000-0000-0000000000f1', 'PT', '2026-11-20 10:00:00+00');

create temp table c1 as select public.claim_review_ai_run('d2912012-0000-0000-0000-0000000000f1', 'c2912012-0000-0000-0000-000000000001') as c;
select is((select c ->> 'state' from c1), 'claimed', 'the first page claims the run');
select is((select (c ->> 'leaseSeconds')::int from c1), 300, 'with a 5-minute lease, longer than the route''s 4-minute deadline');
select ok((select lease_until > now() + interval '4 minutes' from public.org_review_ai_runs where org_id = 'd2912012-0000-0000-0000-0000000000f1'),
  'the lease runs past the route''s deadline');

-- Stored; even with the lease run out, the key is not claimed again.
select ok(public.finish_review_ai_run('d2912012-0000-0000-0000-0000000000f1', (select c ->> 'submissionKey' from c1), 'fake', '{"findings":[{"observation":"First."}]}',
  'c2912012-0000-0000-0000-000000000001', (select (c ->> 'lease')::uuid from c1)), 'the run stores its result');
update public.org_review_ai_runs set status = 'running', lease_until = now() - interval '1 minute' where org_id = 'd2912012-0000-0000-0000-0000000000f1';
select is((public.claim_review_ai_run('d2912012-0000-0000-0000-0000000000f1', 'c2912012-0000-0000-0000-000000000001')) ->> 'state', 'done',
  'a key that has a result is never claimed again, whatever its run row says');
select is((select count(*)::int from public.org_review_assists where org_id = 'd2912012-0000-0000-0000-0000000000f1'), 1, 'one result stored');

-- A staff check moves the key: one new run for it.
insert into public.verification_check_reasons (org_id, check_key, note, reasoned_by)
values ('d2912012-0000-0000-0000-0000000000f1', 'registry', 'Found on the registry by hand.', 'c2912012-0000-0000-0000-000000000001');
create temp table c2 as select public.claim_review_ai_run('d2912012-0000-0000-0000-0000000000f1', 'c2912012-0000-0000-0000-000000000001') as c;
select is((select c ->> 'state' from c2), 'claimed', 'after a staff check the review runs again');
select isnt((select c ->> 'submissionKey' from c2), (select c ->> 'submissionKey' from c1), 'under a new key');
set local request.jwt.claims = '{"sub":"c2912012-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is((public.admin_review_assists('d2912012-0000-0000-0000-0000000000f1')) -> 'check', 'null'::jsonb, 'the older result is not shown against the new key');
reset role;
select is((public.claim_review_ai_run('d2912012-0000-0000-0000-0000000000f1', 'c2912012-0000-0000-0000-000000000001')) ->> 'state', 'busy', 'still one at a time');

-- Approved: no new run, and the last result stays on the page.
update public.factory_profiles set verification_status = 'verified' where org_id = 'd2912012-0000-0000-0000-0000000000f1';
update public.org_review_ai_runs set status = 'failed', lease_until = null where org_id = 'd2912012-0000-0000-0000-0000000000f1';
select is((public.claim_review_ai_run('d2912012-0000-0000-0000-0000000000f1', 'c2912012-0000-0000-0000-000000000001')) ->> 'state', 'capped', 'an approved company gets no new run');
set local request.jwt.claims = '{"sub":"c2912012-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is((public.admin_review_assists('d2912012-0000-0000-0000-0000000000f1')) #>> '{check,output,findings,0,observation}', 'First.', 'and its last stored result is shown');
reset role;

select * from finish();
rollback;
