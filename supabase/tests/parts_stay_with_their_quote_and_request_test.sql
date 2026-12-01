-- ============================================================================
-- A draft quote's parts and a request's tags stay with their company
-- (20261201950000, same mistake as audit TSC-22). Prefix `pgtap-pstay-`,
-- every count scoped to these fixtures.
--
-- The attack: someone restricted in one company (no RFQ flow / Quote flow)
-- who runs a second company moves the first company's draft quote lines and
-- answers, or its request's tags and matching details, into the second. The
-- permission was checked only where the row went.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(15);

insert into auth.users (id, email) values
  ('c9280000-0000-0000-0000-000000000001', 'pstay-fmember@example.com'),
  ('c9280000-0000-0000-0000-000000000002', 'pstay-bmember@example.com'),
  ('c9280000-0000-0000-0000-000000000003', 'pstay-fa-owner@example.com'),
  ('c9280000-0000-0000-0000-000000000004', 'pstay-x-owner@example.com');

insert into public.orgs (id, type, name, slug) values
  ('d9280000-0000-0000-0000-0000000000f1', 'factory', 'PStay FA', 'pgtap-pstay-fa'),
  ('d9280000-0000-0000-0000-0000000000f2', 'factory', 'PStay FB', 'pgtap-pstay-fb'),
  ('d9280000-0000-0000-0000-0000000000b1', 'brand',   'PStay X',  'pgtap-pstay-x'),
  ('d9280000-0000-0000-0000-0000000000b2', 'brand',   'PStay Y',  'pgtap-pstay-y');

-- Each member is restricted in the first company and owns the second.
insert into public.org_members (org_id, user_id, role, permissions) values
  ('d9280000-0000-0000-0000-0000000000f1', 'c9280000-0000-0000-0000-000000000001', 'member', '{addUpdate}'),
  ('d9280000-0000-0000-0000-0000000000f2', 'c9280000-0000-0000-0000-000000000001', 'owner',  null),
  ('d9280000-0000-0000-0000-0000000000f1', 'c9280000-0000-0000-0000-000000000003', 'owner',  null),
  ('d9280000-0000-0000-0000-0000000000b1', 'c9280000-0000-0000-0000-000000000002', 'member', '{approve}'),
  ('d9280000-0000-0000-0000-0000000000b2', 'c9280000-0000-0000-0000-000000000002', 'owner',  null),
  ('d9280000-0000-0000-0000-0000000000b1', 'c9280000-0000-0000-0000-000000000004', 'owner',  null);

insert into public.brand_profiles (org_id, verification_status) values
  ('d9280000-0000-0000-0000-0000000000b1', 'verified'),
  ('d9280000-0000-0000-0000-0000000000b2', 'verified');
insert into public.factory_profiles (org_id, country_code, moq, published_at, verification_status) values
  ('d9280000-0000-0000-0000-0000000000f1', 'PT', 100, now(), 'verified'),
  ('d9280000-0000-0000-0000-0000000000f2', 'PT', 100, now(), 'verified');

insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total) values
  ('e9280000-0000-0000-0000-0000000000a1', 'd9280000-0000-0000-0000-0000000000b1', 'PStay X request',  'open', 'open_to_all', 100),
  ('e9280000-0000-0000-0000-0000000000a2', 'd9280000-0000-0000-0000-0000000000b1', 'PStay X second',   'open', 'open_to_all', 100),
  ('e9280000-0000-0000-0000-0000000000b1', 'd9280000-0000-0000-0000-0000000000b2', 'PStay Y request',  'open', 'open_to_all', 100);

insert into public.rfq_questions (id, rfq_id, prompt) values
  ('a9280000-0000-0000-0000-000000000001', 'e9280000-0000-0000-0000-0000000000a1', 'Can you hold the lot?');

insert into public.quotes (id, rfq_id, factory_org_id, status) values
  ('f9280000-0000-0000-0000-0000000000a1', 'e9280000-0000-0000-0000-0000000000a1', 'd9280000-0000-0000-0000-0000000000f1', 'draft'),
  ('f9280000-0000-0000-0000-0000000000b1', 'e9280000-0000-0000-0000-0000000000a1', 'd9280000-0000-0000-0000-0000000000f2', 'draft');

insert into public.quote_sample_lines (id, quote_id, stage, cost_cents) values
  ('a9280000-0000-0000-0000-0000000000c1', 'f9280000-0000-0000-0000-0000000000a1', 'Fit sample', 6500);
insert into public.quote_material_lines (id, quote_id, material, cost_cents) values
  ('a9280000-0000-0000-0000-0000000000c2', 'f9280000-0000-0000-0000-0000000000a1', 'Poplin', 400);
insert into public.quote_question_answers (id, quote_id, question_id, answer_text) values
  ('a9280000-0000-0000-0000-0000000000c3', 'f9280000-0000-0000-0000-0000000000a1', 'a9280000-0000-0000-0000-000000000001', 'FA: yes, six months.');

insert into public.taxonomy_links (subject_type, subject_id, term_id, org_id)
select 'rfq', 'e9280000-0000-0000-0000-0000000000a1', t.id, 'd9280000-0000-0000-0000-0000000000b1'
  from public.taxonomy_terms t where t.kind = 'product_category' and t.org_id is null order by t.slug limit 2;
insert into public.matching_requirements (subject_type, subject_id, org_id, quantity)
values ('rfq', 'e9280000-0000-0000-0000-0000000000a1', 'd9280000-0000-0000-0000-0000000000b1', 100);

-- ---------------------------------------------------------------------------
-- A draft quote's parts
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9280000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ update public.quote_sample_lines set quote_id = 'f9280000-0000-0000-0000-0000000000b1'
      where id = 'a9280000-0000-0000-0000-0000000000c1' $$,
  '42501', null,
  'a factory member without RFQ flow CANNOT move its factory''s sample line into the other factory''s quote');

select throws_ok(
  $$ update public.quote_material_lines set quote_id = 'f9280000-0000-0000-0000-0000000000b1'
      where id = 'a9280000-0000-0000-0000-0000000000c2' $$,
  '42501', null,
  'nor its material line');

select throws_ok(
  $$ update public.quote_question_answers set quote_id = 'f9280000-0000-0000-0000-0000000000b1'
      where id = 'a9280000-0000-0000-0000-0000000000c3' $$,
  '42501', null,
  'nor its answer');

select lives_ok(
  $$ insert into public.quote_sample_lines (quote_id, stage, cost_cents)
     values ('f9280000-0000-0000-0000-0000000000b1', 'Fit sample', 7000) $$,
  'it still writes the quote of the factory it runs');

reset role;

select is(
  (select count(*)::int from public.quote_sample_lines   where quote_id = 'f9280000-0000-0000-0000-0000000000a1')
  + (select count(*)::int from public.quote_material_lines where quote_id = 'f9280000-0000-0000-0000-0000000000a1')
  + (select count(*)::int from public.quote_question_answers where quote_id = 'f9280000-0000-0000-0000-0000000000a1'),
  3, 'the first factory''s draft quote keeps its sample line, material line and answer');

-- What the quote form does is unchanged.
set local request.jwt.claims = '{"sub":"c9280000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;

select lives_ok(
  $$ update public.quote_sample_lines set cost_cents = 6800 where id = 'a9280000-0000-0000-0000-0000000000c1' $$,
  'the factory''s owner edits its sample line in place');

select lives_ok(
  $$ insert into public.quote_question_answers (quote_id, question_id, answer_text)
     values ('f9280000-0000-0000-0000-0000000000a1', 'a9280000-0000-0000-0000-000000000001', 'FA: yes, twelve months.')
     on conflict (quote_id, question_id) do update set answer_text = excluded.answer_text $$,
  'and saves its answer on the same quote, as the quote form does (upsert)');

reset role;

-- ---------------------------------------------------------------------------
-- A request's tags and matching details
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9280000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ update public.taxonomy_links set subject_id = 'e9280000-0000-0000-0000-0000000000b1', org_id = 'd9280000-0000-0000-0000-0000000000b2'
      where subject_type = 'rfq' and subject_id = 'e9280000-0000-0000-0000-0000000000a1' $$,
  '42501', null,
  'a brand member without Quote flow CANNOT move its brand''s request tags onto the other brand''s request');

select throws_ok(
  $$ update public.matching_requirements set subject_id = 'e9280000-0000-0000-0000-0000000000b1', org_id = 'd9280000-0000-0000-0000-0000000000b2'
      where subject_type = 'rfq' and subject_id = 'e9280000-0000-0000-0000-0000000000a1' $$,
  '42501', null,
  'nor its request''s matching details');

select lives_ok(
  $$ insert into public.taxonomy_links (subject_type, subject_id, term_id, org_id)
     select 'rfq', 'e9280000-0000-0000-0000-0000000000b1', t.id, 'd9280000-0000-0000-0000-0000000000b2'
       from public.taxonomy_terms t where t.kind = 'product_category' and t.org_id is null order by t.slug limit 1 $$,
  'it still tags the request of the brand it runs');

reset role;

select is(
  (select count(*)::int from public.taxonomy_links where subject_type = 'rfq' and subject_id = 'e9280000-0000-0000-0000-0000000000a1'),
  2, 'the first brand''s request keeps its tags');

select is(
  (select count(*)::int from public.matching_requirements where subject_type = 'rfq' and subject_id = 'e9280000-0000-0000-0000-0000000000a1'),
  1, 'and its matching details');

-- What the composer does is unchanged.
set local request.jwt.claims = '{"sub":"c9280000-0000-0000-0000-000000000004","role":"authenticated"}';
set local role authenticated;

select lives_ok(
  $$ update public.matching_requirements set quantity = 150
      where subject_type = 'rfq' and subject_id = 'e9280000-0000-0000-0000-0000000000a1' $$,
  'the brand''s owner edits its request''s matching details in place');

select lives_ok(
  $$ delete from public.taxonomy_links
      where subject_type = 'rfq' and subject_id = 'e9280000-0000-0000-0000-0000000000a1'
        and term_id = (select min(term_id::text)::uuid from public.taxonomy_links
                        where subject_type = 'rfq' and subject_id = 'e9280000-0000-0000-0000-0000000000a1') $$,
  'and removes a tag, as the composer does');

select lives_ok(
  $$ update public.taxonomy_links set subject_id = 'e9280000-0000-0000-0000-0000000000a2'
      where subject_type = 'rfq' and subject_id = 'e9280000-0000-0000-0000-0000000000a1' $$,
  'moving a tag between two requests of the same brand, with Quote flow there, is still allowed');

reset role;

select * from finish();
rollback;
