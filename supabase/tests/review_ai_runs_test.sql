-- The AI review runs once per submission, one at a time, two failed tries at
-- most, and an older result is never shown against a newer submission
-- (20261129100200). Fixtures prefixed pgtap-ai-; every count filters on ids.
begin;
create extension if not exists pgtap with schema extensions;
select plan(30);

insert into auth.users (id, email) values
  ('c2911292-0000-0000-0000-000000000001', 'pgtap-ai-admin@example.com'),
  ('c2911292-0000-0000-0000-000000000002', 'pgtap-ai-owner@example.com');
insert into public.platform_admins (user_id) values ('c2911292-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo) values
  ('d2911292-0000-0000-0000-0000000000f1', 'factory', 'AI Mill', 'pgtap-ai-mill', false);
insert into public.org_members (org_id, user_id, role) values
  ('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000002', 'owner');
insert into public.factory_profiles (org_id, country_code, onboarding_completed_at) values
  ('d2911292-0000-0000-0000-0000000000f1', 'PT', '2026-11-20 10:00:00+00');

-- Who may ---------------------------------------------------------------------------
select throws_ok($$select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000002')$$,
  '42501', null, 'a company member cannot start a run');
select throws_ok($$select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', null)$$, '42501', null, 'nobody at all cannot');
set local request.jwt.claims = '{"sub":"c2911292-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001')$$,
  '42501', null, 'the browser cannot call the claim at all');
select throws_ok($$select public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')$$, '42501', null, 'nor read the stored result unless staff');
reset role;

-- One run per submission, one at a time -----------------------------------------------
create temp table first_claim as select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001') as c;
select is((select c ->> 'state' from first_claim), 'claimed', 'the first page to open claims the run, and gets a lease');
create temp table second_claim as select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001') as c;
select is((select c ->> 'state' from second_claim), 'busy', 'a second page opened together waits: one call');
select is((select c ->> 'lease' from second_claim), null, 'and it is given no lease to store anything with');
select is((select count(*)::int from public.org_review_ai_runs where org_id = 'd2911292-0000-0000-0000-0000000000f1'), 1, 'there is one run row');

set local request.jwt.claims = '{"sub":"c2911292-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) ->> 'run', 'running', 'staff see it running');
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) -> 'check', 'null'::jsonb, 'and no result yet');
reset role;

-- A finish with the wrong lease changes nothing; the holder's finish stores the result
select is(public.finish_review_ai_run('d2911292-0000-0000-0000-0000000000f1', (select c ->> 'submissionKey' from first_claim), 'm', '{"findings":[{"topic":"wrong"}]}', 'c2911292-0000-0000-0000-000000000001', gen_random_uuid()), false, 'a finish without the claim''s lease stores nothing');
select is((select count(*)::int from public.org_review_assists where org_id = 'd2911292-0000-0000-0000-0000000000f1'), 0, 'no result exists');
select is(public.finish_review_ai_run('d2911292-0000-0000-0000-0000000000f1', (select c ->> 'submissionKey' from first_claim), 'm', '{"findings":[{"topic":"t","observation":"o","evidence":"e","ask":"a"}]}', 'c2911292-0000-0000-0000-000000000001', (select (c ->> 'lease')::uuid from first_claim)), true, 'the page that holds the claim stores its result');
select is((public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001')) ->> 'state', 'done', 'opening the page again calls nothing: it is done');
set local request.jwt.claims = '{"sub":"c2911292-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) #>> '{check,output,findings,0,topic}', 't', 'the stored finding is shown');
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) ->> 'run', 'done', 'as done');
reset role;

-- A resubmission is a new submission -------------------------------------------------------
insert into public.review_resubmission_email_outbox (org_id, resubmitted_at) values ('d2911292-0000-0000-0000-0000000000f1', '2026-11-25 09:00:00+00');
set local request.jwt.claims = '{"sub":"c2911292-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) -> 'check', 'null'::jsonb, 'the old finding is not shown against the newer submission');
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) ->> 'run', 'none', 'and nothing has run for it');
reset role;
create temp table claim_a as select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001') as c;
select is((select c ->> 'state' from claim_a), 'claimed', 'a new run is claimed for the resubmission');

-- Failures: two tries, then stop until the next submission --------------------------------------
select public.fail_review_ai_run('d2911292-0000-0000-0000-0000000000f1', '2026-11-25 09:00:00+00', 'c2911292-0000-0000-0000-000000000001', (select (c ->> 'lease')::uuid from claim_a));
set local request.jwt.claims = '{"sub":"c2911292-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) ->> 'run', 'failed', 'after one failure it may be tried again');
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) -> 'check', 'null'::jsonb, 'and a failure shows nothing');
reset role;
create temp table claim_a2 as select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001') as c;
select is((select c ->> 'state' from claim_a2), 'claimed', 'a later opening makes the second try');
select public.fail_review_ai_run('d2911292-0000-0000-0000-0000000000f1', '2026-11-25 09:00:00+00', 'c2911292-0000-0000-0000-000000000001', (select (c ->> 'lease')::uuid from claim_a2));
select is((public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001')) ->> 'state', 'capped', 'after two failures it stops');
set local request.jwt.claims = '{"sub":"c2911292-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is((public.admin_review_assists('d2911292-0000-0000-0000-0000000000f1')) ->> 'run', 'capped', 'the page is told so, and shows nothing');
reset role;
-- ... until the next submission
insert into public.review_resubmission_email_outbox (org_id, resubmitted_at) values ('d2911292-0000-0000-0000-0000000000f1', '2026-11-27 09:00:00+00');
create temp table claim_b as select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001') as c;
select is((select c ->> 'state' from claim_b), 'claimed', 'the next submission starts again');
-- A run whose page vanished (its lease ran out) counts as a failed try
update public.org_review_ai_runs set lease_until = now() - interval '1 minute' where org_id = 'd2911292-0000-0000-0000-0000000000f1' and submission_key = '2026-11-27 09:00:00+00';
create temp table claim_c as select public.claim_review_ai_run('d2911292-0000-0000-0000-0000000000f1', 'c2911292-0000-0000-0000-000000000001') as c;
select is((select c ->> 'state' from claim_c), 'claimed', 'an expired lease is taken over (one failed try counted)');

-- A late finish or fail from the claim whose lease ran out changes nothing
select is(public.finish_review_ai_run('d2911292-0000-0000-0000-0000000000f1', '2026-11-27 09:00:00+00', 'm', '{"findings":[]}', 'c2911292-0000-0000-0000-000000000001', (select (c ->> 'lease')::uuid from claim_b)), false, 'a late finish from the expired claim stores nothing');
select is((select count(*)::int from public.org_review_assists where org_id = 'd2911292-0000-0000-0000-0000000000f1' and submission_key = '2026-11-27 09:00:00+00'), 0, 'no result exists for that submission');
select public.fail_review_ai_run('d2911292-0000-0000-0000-0000000000f1', '2026-11-27 09:00:00+00', 'c2911292-0000-0000-0000-000000000001', (select (c ->> 'lease')::uuid from claim_b));
select is((select status from public.org_review_ai_runs where org_id = 'd2911292-0000-0000-0000-0000000000f1' and submission_key = '2026-11-27 09:00:00+00'), 'running', 'and a late fail changes nothing: the new claim still runs');
select is((select failed_attempts from public.org_review_ai_runs where org_id = 'd2911292-0000-0000-0000-0000000000f1' and submission_key = '2026-11-27 09:00:00+00'), 1, 'it counted nothing extra');

select * from finish();
rollback;
