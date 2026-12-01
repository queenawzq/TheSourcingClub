-- A company's profile is of the company's type (20261201161000): after staff
-- switch a company, a member's open tab cannot bring the old type's profile
-- back. Fixtures prefixed pgtap-pft-; every count filters on fixture ids.
begin;
create extension if not exists pgtap with schema extensions;
select plan(9);

insert into auth.users (id, email) values
  ('c2912011-0000-0000-0000-000000000001', 'pgtap-pft-admin@example.com'),
  ('c2912011-0000-0000-0000-000000000002', 'pgtap-pft-owner@example.com'),
  ('c2912011-0000-0000-0000-000000000003', 'pgtap-pft-brand@example.com');
insert into public.platform_admins (user_id) values ('c2912011-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo) values
  ('d2912011-0000-0000-0000-0000000000f1', 'factory', 'PFT Mill', 'pgtap-pft-mill', false),
  ('d2912011-0000-0000-0000-0000000000b1', 'brand', 'PFT Brand', 'pgtap-pft-brand', false);
insert into public.org_members (org_id, user_id, role) values
  ('d2912011-0000-0000-0000-0000000000f1', 'c2912011-0000-0000-0000-000000000002', 'owner'),
  ('d2912011-0000-0000-0000-0000000000b1', 'c2912011-0000-0000-0000-000000000003', 'owner');
insert into public.factory_profiles (org_id, country_code, location) values
  ('d2912011-0000-0000-0000-0000000000f1', 'PT', 'Porto, Portugal');
insert into public.brand_profiles (org_id, hq_location) values
  ('d2912011-0000-0000-0000-0000000000b1', 'Lisbon, Portugal');

-- Staff switch the factory to a brand.
set local request.jwt.claims = '{"sub":"c2912011-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.admin_set_org_type('d2912011-0000-0000-0000-0000000000f1', 'brand')$$, 'staff switch a factory to a brand (staff insert the new profile)');
reset role;

-- The member's tab still shows the factory onboarding and saves a step.
set local request.jwt.claims = '{"sub":"c2912011-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select throws_ok($$insert into public.factory_profiles (org_id, country_code, location) values ('d2912011-0000-0000-0000-0000000000f1', 'PT', 'Porto')
  on conflict (org_id) do update set location = excluded.location$$,
  '42501', 'This company''s account type was changed. Refresh the page.', 'the old tab CANNOT recreate the factory profile, and is told to refresh');
select lives_ok($$update public.brand_profiles set hq_location = 'Braga, Portugal' where org_id = 'd2912011-0000-0000-0000-0000000000f1'$$,
  'the member still saves the brand profile it now has');
reset role;
select is((select count(*)::int from public.factory_profiles where org_id = 'd2912011-0000-0000-0000-0000000000f1'), 0, 'the company has no factory profile');
select is((select count(*)::int from public.brand_profiles where org_id = 'd2912011-0000-0000-0000-0000000000f1'), 1, 'and one brand profile');

-- A brand's member cannot give it a factory profile, nor move a profile to it.
set local request.jwt.claims = '{"sub":"c2912011-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$insert into public.factory_profiles (org_id, country_code) values ('d2912011-0000-0000-0000-0000000000b1', 'PT')$$,
  '42501', null, 'a brand CANNOT add a factory profile');
select lives_ok($$update public.brand_profiles set hq_location = 'Faro, Portugal' where org_id = 'd2912011-0000-0000-0000-0000000000b1'$$,
  'an ordinary save of its own profile still works');
reset role;

-- The server and the seed (not signed-in users) are not affected.
select lives_ok($$insert into public.factory_profiles (org_id, country_code) values ('d2912011-0000-0000-0000-0000000000b1', 'PT')$$,
  'a server-side insert is not refused by this guard');
select is((select count(*)::int from pg_trigger where tgname in ('factory_profiles_org_type', 'brand_profiles_org_type')), 2, 'both profile tables carry the guard');

select * from finish();
rollback;
