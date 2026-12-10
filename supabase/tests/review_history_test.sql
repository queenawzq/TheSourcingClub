-- The verification History tab (20261210300000): only staff read it, the
-- refusal comes before any read, and staff get the company's events in order
-- with who did what. Fixtures prefixed pgtap1210-; every count filters on them.
begin;
create extension if not exists pgtap with schema extensions;
select plan(31);

insert into auth.users (id, email) values
  ('c1210000-0000-0000-0000-000000000001', 'p1210-admin@example.com'),
  ('c1210000-0000-0000-0000-000000000002', 'p1210-owner@example.com'),
  ('c1210000-0000-0000-0000-000000000003', 'p1210-brand@example.com');
update public.user_profiles set full_name = 'P1210 Reviewer' where id = 'c1210000-0000-0000-0000-000000000001';
update public.user_profiles set full_name = 'P1210 Owner' where id = 'c1210000-0000-0000-0000-000000000002';
insert into public.platform_admins (user_id) values ('c1210000-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug) values
  ('d1210000-0000-0000-0000-0000000000f1', 'factory', 'P1210 Mill', 'pgtap1210-mill'),
  ('d1210000-0000-0000-0000-0000000000f2', 'factory', 'P1210 Other Mill', 'pgtap1210-other'),
  ('d1210000-0000-0000-0000-0000000000b1', 'brand', 'P1210 Brand', 'pgtap1210-brand');
insert into public.org_members (org_id, user_id, role) values
  ('d1210000-0000-0000-0000-0000000000f1', 'c1210000-0000-0000-0000-000000000002', 'owner'),
  ('d1210000-0000-0000-0000-0000000000b1', 'c1210000-0000-0000-0000-000000000003', 'owner');
insert into public.factory_profiles (org_id, legal_name, country_code) values
  ('d1210000-0000-0000-0000-0000000000f1', 'P1210 Mill Co., Ltd.', 'CN'),
  ('d1210000-0000-0000-0000-0000000000f2', 'P1210 Other Mill Co., Ltd.', 'CN');
insert into public.brand_profiles (org_id) values ('d1210000-0000-0000-0000-0000000000b1');

-- Nobody but staff, refused before anything is read ---------------------------------
set local role anon;
select throws_ok($$select public.admin_review_history('d1210000-0000-0000-0000-0000000000f1')$$, '42501', null, 'signed out: refused');
reset role;
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.admin_review_history('d1210000-0000-0000-0000-0000000000f1')$$, '42501',
  'only platform admins may read the review history', 'the company cannot read its own review history');
select throws_ok($$select public.admin_review_history('00000000-0000-0000-0000-000000000000')$$, '42501',
  'only platform admins may read the review history', 'a company that does not exist: the same refusal (nothing leaks through P0002)');
select throws_ok($$select * from public.org_review_submissions$$, '42501', null, 'the submissions table is unreadable');
reset role;
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.admin_review_history('d1210000-0000-0000-0000-0000000000f1')$$, '42501',
  'only platform admins may read the review history', 'a brand cannot read a factory''s history');
reset role;

-- The company sends its profile: recorded with the person ------------------------------
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000002","role":"authenticated"}';
insert into public.terms_acceptances (org_id, terms_version, signature, accepted_by, accepted_at) values
  ('d1210000-0000-0000-0000-0000000000f1', 'pgtap1210 v1', 'P1210 Owner', 'c1210000-0000-0000-0000-000000000002', now() - interval '3 days 30 minutes');
insert into public.documents (id, org_id, kind, bucket, storage_path, file_name, uploaded_by, created_at) values
  ('a1210000-0000-0000-0000-000000000001', 'd1210000-0000-0000-0000-0000000000f1', 'business_registration', 'org-private',
   'd1210000-0000-0000-0000-0000000000f1/licence.pdf', 'licence.pdf', 'c1210000-0000-0000-0000-000000000002', now() - interval '3 days 1 hour');
update public.factory_profiles set onboarding_completed_at = now() - interval '3 days'
 where org_id = 'd1210000-0000-0000-0000-0000000000f1';
select is((select submitted_by from public.org_review_submissions where org_id = 'd1210000-0000-0000-0000-0000000000f1' and kind = 'submitted'),
  'c1210000-0000-0000-0000-000000000002'::uuid, 'the submission is recorded with the person who sent it');

-- Staff ask for more information; the company sends it back --------------------------------
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000001","role":"authenticated"}';
select lives_ok($$select public.admin_review_decision('d1210000-0000-0000-0000-0000000000f1', 'needs_information', 'Send a clearer licence')$$, 'staff ask for more information');
select is((select details ->> 'note' from public.org_review_changes where org_id = 'd1210000-0000-0000-0000-0000000000f1' and kind = 'decision'),
  'Send a clearer licence', 'the decision keeps its note');
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000002","role":"authenticated"}';
select lives_ok($$select public.resubmit_for_review('d1210000-0000-0000-0000-0000000000f1')$$, 'the company sends it back');
select is((select submitted_by from public.org_review_submissions where org_id = 'd1210000-0000-0000-0000-0000000000f1' and kind = 'resubmitted'),
  'c1210000-0000-0000-0000-000000000002'::uuid, 'the resubmission is recorded with the person');

-- Staff approve with a badge ------------------------------------------------------------------
insert into public.registry_checks (org_id, source, result, note, details, automatic)
values ('d1210000-0000-0000-0000-0000000000f1', 'site', 'found', 'Found on the register', '{}', false);
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000001","role":"authenticated"}';
select lives_ok($$select public.admin_review_decision_with_tier('d1210000-0000-0000-0000-0000000000f1', 'approved', 'Welcome aboard', null, 'basic')$$, 'staff approve as Basic');
select is((select details ->> 'tier' from public.org_review_changes where org_id = 'd1210000-0000-0000-0000-0000000000f1' and kind = 'decision' and details ->> 'state' = 'approved'),
  'basic', 'the approval keeps its badge');

-- One transaction stamps the resubmission at its start: put it between the two decisions, as it was.
update public.org_review_submissions
   set submitted_at = (select min(changed_at) + (max(changed_at) - min(changed_at)) / 2
                         from public.org_review_changes where org_id = 'd1210000-0000-0000-0000-0000000000f1' and kind = 'decision')
 where org_id = 'd1210000-0000-0000-0000-0000000000f1' and kind = 'resubmitted';

-- An approval that finishes a signup is not a submission ------------------------------------
select lives_ok($$select public.admin_review_decision('d1210000-0000-0000-0000-0000000000b1', 'approved')$$, 'staff approve a brand that never finished signup');
select is((select count(*)::int from public.org_review_submissions where org_id = 'd1210000-0000-0000-0000-0000000000b1'), 0,
  'no submission is recorded for it');

-- A decision from before the log: only the notification -------------------------------------
insert into public.notifications (org_id, kind, subject_type, subject_id, title, body, created_at) values
  ('d1210000-0000-0000-0000-0000000000f2', 'verification_declined', 'org', 'd1210000-0000-0000-0000-0000000000f2',
   'We could not verify your profile', 'The licence belongs to another company', now() - interval '10 days');

-- Staff read it ---------------------------------------------------------------------------------
set local role authenticated;
create temp table pgtap1210_events on commit drop as
  select e.ordinality::int as n, e.value as event
    from jsonb_array_elements(public.admin_review_history('d1210000-0000-0000-0000-0000000000f1')) with ordinality e;
reset role;

select is((select string_agg(event ->> 'kind', ',' order by n) from pgtap1210_events),
  'decision,resubmitted,decision,submitted,terms,upload', 'every event, newest first');
select is((select event -> 'data' ->> 'state' from pgtap1210_events where n = 1), 'approved', 'the newest is the approval');
select is((select event -> 'data' ->> 'tier' from pgtap1210_events where n = 1), 'basic', 'with its badge');
select is((select event -> 'data' ->> 'note' from pgtap1210_events where n = 1), 'Welcome aboard', 'and what the company was told');
select is((select (event ->> 'actorName') || ' / ' || (event ->> 'actorRole') from pgtap1210_events where n = 1),
  'P1210 Reviewer / staff', 'decided by the staff member, by name');
select is((select (event ->> 'actorName') || ' / ' || (event ->> 'actorRole') from pgtap1210_events where n = 2),
  'P1210 Owner / company', 'sent back by the company''s person');
select is((select event -> 'data' ->> 'note' from pgtap1210_events where n = 3), 'Send a clearer licence', 'the request with its note');
select is((select event -> 'data' ->> 'fileName' from pgtap1210_events where n = 6), 'licence.pdf', 'the uploaded licence');

set local role authenticated;
select is((select jsonb_agg(jsonb_build_array(e ->> 'kind', e ->> 'actorName', e -> 'data' ->> 'state', e -> 'data' ->> 'note'))
             from jsonb_array_elements(public.admin_review_history('d1210000-0000-0000-0000-0000000000f2')) e),
  '[["decision", null, "declined", "The licence belongs to another company"]]'::jsonb,
  'a decision from before the log reads from the notification, with no name made up, and nothing from the other company');
reset role;

-- A removed file stays in the history -------------------------------------------------------
insert into public.orgs (id, type, name, slug) values
  ('d1210000-0000-0000-0000-0000000000f3', 'factory', 'P1210 Third Mill', 'pgtap1210-third');
insert into public.org_members (org_id, user_id, role) values
  ('d1210000-0000-0000-0000-0000000000f3', 'c1210000-0000-0000-0000-000000000002', 'owner');
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000002","role":"authenticated"}';
insert into public.documents (id, org_id, kind, bucket, storage_path, file_name, uploaded_by, created_at) values
  ('a1210000-0000-0000-0000-000000000031', 'd1210000-0000-0000-0000-0000000000f3', 'business_registration', 'org-private',
   'd1210000-0000-0000-0000-0000000000f3/old-licence.pdf', 'old-licence.pdf', 'c1210000-0000-0000-0000-000000000002', now() - interval '2 days'),
  ('a1210000-0000-0000-0000-000000000032', 'd1210000-0000-0000-0000-0000000000f3', 'factory_photo', 'org-public',
   'd1210000-0000-0000-0000-0000000000f3/floor.jpg', 'floor.jpg', 'c1210000-0000-0000-0000-000000000002', now() - interval '2 days');
select is((select count(*)::int from public.org_document_events where org_id = 'd1210000-0000-0000-0000-0000000000f3' and event = 'uploaded'
            and actor = 'c1210000-0000-0000-0000-000000000002'), 2, 'each upload is logged with the person');
-- Staff review the licence and record a result on the photo.
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000001","role":"authenticated"}';
update public.documents set status = 'rejected', review_note = 'Unreadable', reviewed_by = 'c1210000-0000-0000-0000-000000000001', reviewed_at = now() - interval '1 day'
 where id = 'a1210000-0000-0000-0000-000000000031';
insert into public.verification_signals (org_id, kind, subject_id, result, checked_by, checked_at) values
  ('d1210000-0000-0000-0000-0000000000f3', 'photo', 'a1210000-0000-0000-0000-000000000032', 'found_elsewhere',
   'c1210000-0000-0000-0000-000000000001', now() - interval '1 day');
-- The company removes both.
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000002","role":"authenticated"}';
delete from public.documents where org_id = 'd1210000-0000-0000-0000-0000000000f3';

set local role authenticated;
set local request.jwt.claims = '{"sub":"c1210000-0000-0000-0000-000000000001","role":"authenticated"}';
create temp table pgtap1210_removed on commit drop as
  select e.value as event from jsonb_array_elements(public.admin_review_history('d1210000-0000-0000-0000-0000000000f3')) e;
reset role;
select is((select string_agg(event -> 'data' ->> 'fileName', ',' order by event -> 'data' ->> 'fileName') from pgtap1210_removed where event ->> 'kind' = 'removal'),
  'floor.jpg,old-licence.pdf', 'the removal is in the history, by file name');
select is((select distinct event ->> 'actorName' from pgtap1210_removed where event ->> 'kind' = 'removal'),
  'P1210 Owner', 'removed by the company''s person');
select is((select count(*)::int from pgtap1210_removed where event ->> 'kind' = 'upload'), 2, 'the uploads are still there');
select is((select (event -> 'data' ->> 'fileName') || ' / ' || (event -> 'data' ->> 'status') from pgtap1210_removed where event ->> 'kind' = 'file_review'),
  'old-licence.pdf / rejected', 'the staff review of a removed file keeps its file name');
select is((select event -> 'data' ->> 'fileName' from pgtap1210_removed where event ->> 'kind' = 'photo_check'),
  'floor.jpg', 'and so does a photo result');

-- Deleting a company with files still works, and takes its log with it.
insert into public.documents (org_id, kind, bucket, storage_path, file_name) values
  ('d1210000-0000-0000-0000-0000000000f3', 'certificate', 'org-private', 'd1210000-0000-0000-0000-0000000000f3/cert.pdf', 'cert.pdf');
select lives_ok($$delete from public.orgs where id = 'd1210000-0000-0000-0000-0000000000f3'$$, 'a company with evidence files can be deleted');
select is((select count(*)::int from public.org_document_events where org_id = 'd1210000-0000-0000-0000-0000000000f3'), 0, 'and its file log goes with it');

select * from finish();
rollback;
