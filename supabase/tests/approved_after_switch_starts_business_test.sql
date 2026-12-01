-- What staff approve here can then do business under guard_company_approved
-- (20261130400000): a company approved with signup unfinished and the terms
-- unsigned (20261129100000), and one whose type staff switched first
-- (20261129100100). Approval follows the type the company is now, on both
-- sides. Fixtures prefixed pgtap-asb-; every count filters on fixture ids.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

insert into auth.users (id, email) values
  ('c2912010-0000-0000-0000-000000000001', 'pgtap-asb-admin@example.com'),
  ('c2912010-0000-0000-0000-000000000002', 'pgtap-asb-brand@example.com'),
  ('c2912010-0000-0000-0000-000000000003', 'pgtap-asb-switched@example.com'),
  ('c2912010-0000-0000-0000-000000000004', 'pgtap-asb-factory@example.com'),
  ('c2912010-0000-0000-0000-000000000005', 'pgtap-asb-okbrand@example.com');
insert into public.platform_admins (user_id) values ('c2912010-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo) values
  ('d2912010-0000-0000-0000-0000000000b1', 'brand',   'ASB Unsigned Brand', 'pgtap-asb-brand', false),
  ('d2912010-0000-0000-0000-0000000000b2', 'factory', 'ASB Switched Brand', 'pgtap-asb-switched', false),
  ('d2912010-0000-0000-0000-0000000000f1', 'brand',   'ASB Switched Mill',  'pgtap-asb-mill', false),
  ('d2912010-0000-0000-0000-0000000000b9', 'brand',   'ASB OK Brand',       'pgtap-asb-okbrand', false);
insert into public.org_members (org_id, user_id, role) values
  ('d2912010-0000-0000-0000-0000000000b1', 'c2912010-0000-0000-0000-000000000002', 'owner'),
  ('d2912010-0000-0000-0000-0000000000b2', 'c2912010-0000-0000-0000-000000000003', 'owner'),
  ('d2912010-0000-0000-0000-0000000000f1', 'c2912010-0000-0000-0000-000000000004', 'owner'),
  ('d2912010-0000-0000-0000-0000000000b9', 'c2912010-0000-0000-0000-000000000005', 'owner');
-- Signup left open, nothing signed. b2 signed up as a factory, f1 as a brand.
insert into public.brand_profiles (org_id, hq_location, onboarding_completed_at) values
  ('d2912010-0000-0000-0000-0000000000b1', 'Porto, Portugal', null),
  ('d2912010-0000-0000-0000-0000000000f1', 'Barcelos, Portugal', null);
insert into public.brand_profiles (org_id, verification_status) values
  ('d2912010-0000-0000-0000-0000000000b9', 'verified');
insert into public.factory_profiles (org_id, country_code, location, onboarding_completed_at, published_at) values
  ('d2912010-0000-0000-0000-0000000000b2', 'PT', 'Lisbon, Portugal', null, null);
insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total) values
  ('e2912010-0000-0000-0000-000000000001', 'd2912010-0000-0000-0000-0000000000b9', 'ASB open request', 'open', 'open_to_all', 100);

-- Before approval: the guard refuses both kinds ------------------------------
set local request.jwt.claims = '{"sub":"c2912010-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select throws_ok($$insert into public.rfqs (brand_org_id, title, status, visibility, quantity_total)
  values ('d2912010-0000-0000-0000-0000000000b1', 'ASB before', 'open', 'open_to_all', 100)$$,
  '42501', 'TSC has not approved this company yet', 'an unsigned brand cannot publish before approval');
reset role;

-- Staff switch the two mis-typed companies, then approve all three ----------
set local tsc.skip_registry_guard = 'on';
set local request.jwt.claims = '{"sub":"c2912010-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.admin_set_org_type('d2912010-0000-0000-0000-0000000000b2', 'brand')$$, 'staff switch a factory to a brand');
select lives_ok($$select public.admin_set_org_type('d2912010-0000-0000-0000-0000000000f1', 'factory')$$, 'staff switch a brand to a factory');
reset role;

-- Switched but not yet approved: still refused as its new type
set local request.jwt.claims = '{"sub":"c2912010-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$insert into public.rfqs (brand_org_id, title, status, visibility, quantity_total)
  values ('d2912010-0000-0000-0000-0000000000b2', 'ASB switched before', 'open', 'open_to_all', 100)$$,
  '42501', 'TSC has not approved this company yet', 'a switched brand cannot publish before approval');
reset role;
set local request.jwt.claims = '{"sub":"c2912010-0000-0000-0000-000000000004","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.open_rfq_thread('e2912010-0000-0000-0000-000000000001', 'd2912010-0000-0000-0000-0000000000f1')$$,
  '42501', 'TSC has not approved this company yet', 'a switched factory cannot open a conversation before approval');
reset role;

set local request.jwt.claims = '{"sub":"c2912010-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.admin_review_decision('d2912010-0000-0000-0000-0000000000b1', 'approved', null, null)$$, 'staff approve the unsigned brand');
select lives_ok($$select public.admin_review_decision('d2912010-0000-0000-0000-0000000000b2', 'approved', null, null)$$, 'staff approve the switched brand');
select lives_ok($$select public.admin_review_decision('d2912010-0000-0000-0000-0000000000f1', 'approved', null, null)$$, 'staff approve the switched factory');
reset role;

select is((select count(*)::int from public.terms_acceptances where org_id::text like 'd2912010-%'), 0, 'none of them signed the terms');

-- After approval: each starts business as the type it is now ---------------
set local request.jwt.claims = '{"sub":"c2912010-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select lives_ok($$insert into public.rfqs (brand_org_id, title, status, visibility, quantity_total)
  values ('d2912010-0000-0000-0000-0000000000b1', 'ASB after', 'open', 'open_to_all', 100)$$,
  'the approved unsigned brand publishes a request');
reset role;
set local request.jwt.claims = '{"sub":"c2912010-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select lives_ok($$insert into public.rfqs (brand_org_id, title, status, visibility, quantity_total)
  values ('d2912010-0000-0000-0000-0000000000b2', 'ASB switched after', 'open', 'open_to_all', 100)$$,
  'the approved switched brand publishes a request');
reset role;
set local request.jwt.claims = '{"sub":"c2912010-0000-0000-0000-000000000004","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.open_rfq_thread('e2912010-0000-0000-0000-000000000001', 'd2912010-0000-0000-0000-0000000000f1')$$,
  'the approved switched factory opens a conversation on an open request');
reset role;

select * from finish();
rollback;
