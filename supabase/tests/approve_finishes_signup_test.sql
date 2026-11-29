-- Approving a company that left signup open finishes it (20261129100000).
-- Fixtures prefixed pgtap-a29-; every count filters on fixture ids.
begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

insert into auth.users (id, email) values
  ('c2911290-0000-0000-0000-000000000001', 'pgtap-a29-admin@example.com'),
  ('c2911290-0000-0000-0000-000000000002', 'pgtap-a29-factory@example.com'),
  ('c2911290-0000-0000-0000-000000000003', 'pgtap-a29-brand@example.com');
insert into public.platform_admins (user_id) values ('c2911290-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo) values
  ('d2911290-0000-0000-0000-0000000000f1', 'factory', 'A29 Open Mill', 'pgtap-a29-mill', false),
  ('d2911290-0000-0000-0000-0000000000b1', 'brand', 'A29 Open Brand', 'pgtap-a29-brand', false);
insert into public.org_members (org_id, user_id, role) values
  ('d2911290-0000-0000-0000-0000000000f1', 'c2911290-0000-0000-0000-000000000002', 'owner'),
  ('d2911290-0000-0000-0000-0000000000b1', 'c2911290-0000-0000-0000-000000000003', 'owner');
insert into public.factory_profiles (org_id, country_code, location, intro, onboarding_completed_at, published_at) values
  ('d2911290-0000-0000-0000-0000000000f1', 'PT', 'Barcelos, Portugal', null, null, null);
insert into public.brand_profiles (org_id, hq_location, onboarding_completed_at) values
  ('d2911290-0000-0000-0000-0000000000b1', 'Porto, Portugal', null);

-- Negatives first -------------------------------------------------------------
set local request.jwt.claims = '{"sub":"c2911290-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.admin_review_decision('d2911290-0000-0000-0000-0000000000b1', 'approved', null, null)$$,
  '42501', null, 'a company member cannot approve');
reset role;
set local request.jwt.claims = '{"sub":"c2911290-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$update public.brand_profiles set onboarding_completed_at = now() where org_id = 'd2911290-0000-0000-0000-0000000000b1'$$,
  '22023', null, 'the company itself still cannot finish signup without signing');
reset role;
select is((select onboarding_completed_at is null from public.brand_profiles where org_id = 'd2911290-0000-0000-0000-0000000000b1'), true,
  'and nothing was finished by the refused attempts');
select is((select count(*)::int from pg_trigger where tgname = 'org_reviews_approval_needs_terms'), 0, 'the terms guard is gone');
select is((select count(*)::int from public.terms_acceptances where org_id::text like 'd2911290-%'), 0, 'neither company has signed');

-- Staff approve an unfinished brand --------------------------------------------
set local request.jwt.claims = '{"sub":"c2911290-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.admin_review_decision('d2911290-0000-0000-0000-0000000000b1', 'approved', null, null)$$,
  'staff approve an unfinished brand with no signed terms');
reset role;
select is((select onboarding_completed_at is not null from public.brand_profiles where org_id = 'd2911290-0000-0000-0000-0000000000b1'), true,
  'its onboarding is now complete');
select is((select hq_location from public.brand_profiles where org_id = 'd2911290-0000-0000-0000-0000000000b1'), 'Porto, Portugal',
  'the answers it gave are unchanged');
select is((select count(*)::int from public.onboarding_submission_email_outbox where org_id = 'd2911290-0000-0000-0000-0000000000b1'), 0,
  'no "profile submitted" email is queued');
select is((select count(*)::int from public.notifications where org_id = 'd2911290-0000-0000-0000-0000000000b1' and kind = 'verification_approved'), 1,
  'it is told it is approved');

-- And an unfinished factory ------------------------------------------------------
set local tsc.skip_registry_guard = 'on';
set local request.jwt.claims = '{"sub":"c2911290-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.admin_review_decision('d2911290-0000-0000-0000-0000000000f1', 'approved', null, null)$$,
  'staff approve an unfinished factory');
reset role;
select is((select onboarding_completed_at is not null and published_at is not null from public.factory_profiles where org_id = 'd2911290-0000-0000-0000-0000000000f1'), true,
  'the factory is complete and published, as completing onboarding does');
select is((select intro from public.factory_profiles where org_id = 'd2911290-0000-0000-0000-0000000000f1'), null,
  'missing fields stay empty');
select is((select count(*)::int from public.onboarding_submission_email_outbox where org_id = 'd2911290-0000-0000-0000-0000000000f1'), 0,
  'no "profile submitted" email for the factory either');

select * from finish();
rollback;
