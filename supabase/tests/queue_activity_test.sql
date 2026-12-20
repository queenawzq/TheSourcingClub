-- The verification queue's latest activity, waiting facts and live signal
-- (20261220200000). Fixtures prefixed pgtap-qa20-; every read filters on
-- fixture ids.
begin;
create extension if not exists pgtap with schema extensions;
select plan(27);

insert into auth.users (id, email) values
  ('c2012200-0000-0000-0000-000000000001', 'pgtap-qa20-admin@example.com'),
  ('c2012200-0000-0000-0000-000000000002', 'pgtap-qa20-owner@example.com'),
  ('c2012200-0000-0000-0000-000000000003', 'pgtap-qa20-stranger@example.com');
insert into public.platform_admins (user_id) values ('c2012200-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo, created_at) values
  ('d2012200-0000-0000-0000-0000000000f1', 'factory', 'QA20 Signed Up', 'pgtap-qa20-signed-up', false, now() - interval '3 days'),
  ('d2012200-0000-0000-0000-0000000000f2', 'factory', 'QA20 Submitted', 'pgtap-qa20-submitted', false, now() - interval '5 days'),
  ('d2012200-0000-0000-0000-0000000000f3', 'factory', 'QA20 New Document', 'pgtap-qa20-document', false, now() - interval '5 days'),
  ('d2012200-0000-0000-0000-0000000000f4', 'factory', 'QA20 Asked', 'pgtap-qa20-asked', false, now() - interval '9 days'),
  ('d2012200-0000-0000-0000-0000000000b1', 'brand', 'QA20 Resubmitted', 'pgtap-qa20-resubmitted', false, now() - interval '9 days');
insert into public.org_members (org_id, user_id, role) values
  ('d2012200-0000-0000-0000-0000000000f4', 'c2012200-0000-0000-0000-000000000002', 'owner');
insert into public.factory_profiles (org_id, country_code, location, onboarding_completed_at) values
  ('d2012200-0000-0000-0000-0000000000f1', 'PT', 'Porto, Portugal', null),
  ('d2012200-0000-0000-0000-0000000000f2', 'PT', 'Porto, Portugal', now() - interval '2 days'),
  ('d2012200-0000-0000-0000-0000000000f3', 'PT', 'Porto, Portugal', now() - interval '4 days'),
  ('d2012200-0000-0000-0000-0000000000f4', 'PT', 'Porto, Portugal', now() - interval '8 days');
insert into public.brand_profiles (org_id, hq_location, onboarding_completed_at) values
  ('d2012200-0000-0000-0000-0000000000b1', 'Porto, Portugal', now() - interval '8 days');
insert into public.documents (org_id, kind, bucket, storage_path, file_name, mime_type, created_at)
select o, k, 'org-private', o || '/' || k || '/' || n, n, 'application/pdf', t
  from (values
    -- f3: evidence after its submission; f2: a logo (not evidence) after it.
    ('d2012200-0000-0000-0000-0000000000f3'::uuid, 'certificate'::public.document_kind, 'cert.pdf', now() - interval '1 day'),
    ('d2012200-0000-0000-0000-0000000000f2', 'logo', 'logo.pdf', now() - interval '1 hour'),
    ('d2012200-0000-0000-0000-0000000000b1', 'business_registration', 'reg.pdf', now() - interval '8 days')
  ) v(o, k, n, t);
insert into public.review_resubmission_email_outbox (org_id, resubmitted_at)
values ('d2012200-0000-0000-0000-0000000000b1', now() - interval '6 hours');

-- Who may read it --------------------------------------------------------------
set local request.jwt.claims = '{"sub":"c2012200-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select * from public.admin_verification_queue_activity()$$, '42501',
  'this queue is limited to platform staff', 'someone who is not staff cannot read the activity');
select is((select count(*)::int from public.admin_queue_signals where org_id::text like 'd2012200-%'), 0,
  'nor the live signal');
select throws_ok($$insert into public.admin_queue_signals (org_id) values ('d2012200-0000-0000-0000-0000000000f1')$$, '42501', null,
  'nobody signed in writes the signal');
reset role;

-- The latest event that needs staff --------------------------------------------
set local request.jwt.claims = '{"sub":"c2012200-0000-0000-0000-000000000001","role":"authenticated"}';
create temp table qa20 as select * from public.admin_verification_queue_activity() a where a.org_id::text like 'd2012200-%';
select is((select activity_kind from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000f1'), 'signed_up',
  'a company that only signed up: signed up');
select is((select activity_at from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000f1'), now() - interval '3 days',
  'at its sign-up time');
select is((select activity_kind from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000f2'), 'submitted',
  'a submitted company: submitted (a logo is not evidence)');
select is((select activity_kind from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000f3'), 'document',
  'evidence uploaded after the submission: new document');
select is((select activity_at from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000f3'), now() - interval '1 day',
  'at the upload time');
select is((select activity_kind from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000b1'), 'resubmitted',
  'a resubmission after everything else: resubmitted');

-- Never updated_at
update public.factory_profiles set updated_at = now() + interval '1 day' where org_id = 'd2012200-0000-0000-0000-0000000000f2';
set local role authenticated;
select is((select a.activity_at from public.admin_verification_queue_activity() a where a.org_id = 'd2012200-0000-0000-0000-0000000000f2'),
  now() - interval '2 days', 'touching the profile does not move its activity');
reset role;

-- Facts a waiting reason reads --------------------------------------------------
select is((select has_registration from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000f3'), false,
  'no business registration uploaded');
select is((select has_registration from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000b1'), true,
  'a business registration uploaded');
select is((select terms_signed from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000f2'), false,
  'terms not signed');
select is((select info_requested_at from qa20 where org_id = 'd2012200-0000-0000-0000-0000000000f2'), null,
  'nothing asked: no request date');

insert into public.terms_acceptances (org_id, terms_version, signature, accepted_by)
values ('d2012200-0000-0000-0000-0000000000f2', 'terms_factory v1', 'QA20', 'c2012200-0000-0000-0000-000000000002');
set local role authenticated;
select is((select a.terms_signed from public.admin_verification_queue_activity() a where a.org_id = 'd2012200-0000-0000-0000-0000000000f2'), true,
  'signed terms are seen');

-- Asked for more information, then a reply
select lives_ok($$select public.admin_review_decision('d2012200-0000-0000-0000-0000000000f4', 'needs_information',
  'Please upload your business licence.', null)$$, 'staff ask a company for more information');
select ok((select a.info_requested_at from public.admin_verification_queue_activity() a where a.org_id = 'd2012200-0000-0000-0000-0000000000f4') is not null,
  'the request has a date');
select ok((select coalesce(a.replied_at < a.info_requested_at, true) from public.admin_verification_queue_activity() a
            where a.org_id = 'd2012200-0000-0000-0000-0000000000f4'),
  'with no reply after it');
reset role;
insert into public.documents (org_id, kind, bucket, storage_path, file_name, mime_type, created_at)
values ('d2012200-0000-0000-0000-0000000000f4', 'business_registration', 'org-private',
        'd2012200-0000-0000-0000-0000000000f4/business_registration/reg.pdf', 'reg.pdf', 'application/pdf',
        clock_timestamp() + interval '1 minute');
set local role authenticated;
select ok((select a.replied_at > a.info_requested_at from public.admin_verification_queue_activity() a
            where a.org_id = 'd2012200-0000-0000-0000-0000000000f4'),
  'a document after the request is a reply');
select is((select a.activity_kind from public.admin_verification_queue_activity() a where a.org_id = 'd2012200-0000-0000-0000-0000000000f4'),
  'document', 'and the latest activity');

-- The live signal ----------------------------------------------------------------
select is((select count(*)::int from public.admin_queue_signals where org_id::text like 'd2012200-%'), 5,
  'staff read a signal for every company that changed');
reset role;
select ok((select changed_at from public.admin_queue_signals where org_id = 'd2012200-0000-0000-0000-0000000000f4')
          >= (select changed_at from public.admin_queue_signals where org_id = 'd2012200-0000-0000-0000-0000000000f1'),
  'the last change stamps the company again');
select ok(exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'admin_queue_signals'),
  'the signal is in supabase_realtime');
select is((select count(*)::int from pg_proc where proname = 'admin_verification_queue_activity'), 1, 'one activity function, no overloads');

-- Nobody but staff reads the signal; a signed-out visitor has no grant at all.
select ok(not has_table_privilege('anon', 'public.admin_queue_signals', 'select'),
  'a signed-out visitor cannot read the signal');
select ok(not has_table_privilege('authenticated', 'public.admin_queue_signals', 'insert'),
  'a signed-in person cannot write one');

-- Removing evidence signals too.
update public.admin_queue_signals set changed_at = '2000-01-01'
 where org_id = 'd2012200-0000-0000-0000-0000000000f4';
delete from public.documents
 where org_id = 'd2012200-0000-0000-0000-0000000000f4' and storage_path like '%/business_registration/reg.pdf';
select ok((select changed_at from public.admin_queue_signals where org_id = 'd2012200-0000-0000-0000-0000000000f4') > '2000-01-02',
  'deleting a document stamps the company again');

select * from finish();
rollback;
