-- ============================================================================
-- A question stays on its request, and an answered sensitive question stays
-- sensitive (20261201100000, audit TSC-22). Prefix `pgtap-qstay-`, every
-- count scoped to these fixtures.
--
-- The attack: a restricted member of Brand X (no Quote flow) who holds Quote
-- flow in Brand Y moves X's answered sensitive question onto Y's open request
-- and marks it not sensitive, so competing factories read every factory's
-- confidential answer.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(18);

insert into auth.users (id, email) values
  ('c9260000-0000-0000-0000-000000000001', 'qstay-x-owner@example.com'),
  ('c9260000-0000-0000-0000-000000000002', 'qstay-member@example.com'),
  ('c9260000-0000-0000-0000-000000000003', 'qstay-f1@example.com'),
  ('c9260000-0000-0000-0000-000000000004', 'qstay-f2@example.com'),
  ('c9260000-0000-0000-0000-000000000005', 'qstay-f3@example.com');

insert into public.orgs (id, type, name, slug) values
  ('d9260000-0000-0000-0000-0000000000b1', 'brand',   'QStay Brand X',   'pgtap-qstay-brand-x'),
  ('d9260000-0000-0000-0000-0000000000b2', 'brand',   'QStay Brand Y',   'pgtap-qstay-brand-y'),
  ('d9260000-0000-0000-0000-0000000000f1', 'factory', 'QStay Factory 1', 'pgtap-qstay-factory-1'),
  ('d9260000-0000-0000-0000-0000000000f2', 'factory', 'QStay Factory 2', 'pgtap-qstay-factory-2'),
  ('d9260000-0000-0000-0000-0000000000f3', 'factory', 'QStay Factory 3', 'pgtap-qstay-factory-3');

-- The member has only Approve samples at X, and owns Y.
insert into public.org_members (org_id, user_id, role, permissions) values
  ('d9260000-0000-0000-0000-0000000000b1', 'c9260000-0000-0000-0000-000000000001', 'owner',  null),
  ('d9260000-0000-0000-0000-0000000000b1', 'c9260000-0000-0000-0000-000000000002', 'member', '{approve}'),
  ('d9260000-0000-0000-0000-0000000000b2', 'c9260000-0000-0000-0000-000000000002', 'owner',  null),
  ('d9260000-0000-0000-0000-0000000000f1', 'c9260000-0000-0000-0000-000000000003', 'owner',  null),
  ('d9260000-0000-0000-0000-0000000000f2', 'c9260000-0000-0000-0000-000000000004', 'owner',  null),
  ('d9260000-0000-0000-0000-0000000000f3', 'c9260000-0000-0000-0000-000000000005', 'owner',  null);

insert into public.brand_profiles (org_id, verification_status) values
  ('d9260000-0000-0000-0000-0000000000b1', 'verified'),
  ('d9260000-0000-0000-0000-0000000000b2', 'verified');

insert into public.factory_profiles (org_id, country_code, moq, published_at, verification_status) values
  ('d9260000-0000-0000-0000-0000000000f1', 'PT', 100, now(), 'verified'),
  ('d9260000-0000-0000-0000-0000000000f2', 'PT', 100, now(), 'verified'),
  ('d9260000-0000-0000-0000-0000000000f3', 'PT', 100, now(), 'verified');

insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total, published_at) values
  ('e9260000-0000-0000-0000-0000000000a1', 'd9260000-0000-0000-0000-0000000000b1', 'X shirting',    'open', 'open_to_all', 300, now()),
  ('e9260000-0000-0000-0000-0000000000a2', 'd9260000-0000-0000-0000-0000000000b1', 'X second',      'open', 'open_to_all', 300, now()),
  ('e9260000-0000-0000-0000-0000000000b1', 'd9260000-0000-0000-0000-0000000000b2', 'Y open request', 'open', 'open_to_all', 100, now());

insert into public.rfq_questions (id, rfq_id, prompt, is_sensitive) values
  ('a9260000-0000-0000-0000-000000000001', 'e9260000-0000-0000-0000-0000000000a1', 'Your lowest price, and who else you make this for?', true),
  ('a9260000-0000-0000-0000-000000000002', 'e9260000-0000-0000-0000-0000000000a1', 'Can you hold the same lot?', false),
  ('a9260000-0000-0000-0000-000000000003', 'e9260000-0000-0000-0000-0000000000a1', 'Your current utilisation?', true);

insert into public.rfq_colour_splits (id, rfq_id, colour, quantity) values
  ('a9260000-0000-0000-0000-0000000000c1', 'e9260000-0000-0000-0000-0000000000a1', 'White', 150);

insert into public.quotes
  (id, rfq_id, factory_org_id, status, unit_price_cents, production_quantity,
   bulk_lead_time_days, deposit_pct, balance_pct, valid_until, submitted_at)
values
  ('f9260000-0000-0000-0000-0000000000f1', 'e9260000-0000-0000-0000-0000000000a1',
   'd9260000-0000-0000-0000-0000000000f1', 'submitted', 2150, 300, 30, 30, 70, current_date + 30, now()),
  ('f9260000-0000-0000-0000-0000000000f2', 'e9260000-0000-0000-0000-0000000000a1',
   'd9260000-0000-0000-0000-0000000000f2', 'submitted', 2100, 300, 30, 30, 70, current_date + 30, now());

-- Both factories answer the sensitive question; one answers the open one.
insert into public.quote_question_answers (quote_id, question_id, answer_text) values
  ('f9260000-0000-0000-0000-0000000000f1', 'a9260000-0000-0000-0000-000000000001', 'Floor $11.20; we also make this for two US brands.'),
  ('f9260000-0000-0000-0000-0000000000f2', 'a9260000-0000-0000-0000-000000000001', 'Floor $10.80.'),
  ('f9260000-0000-0000-0000-0000000000f1', 'a9260000-0000-0000-0000-000000000002', 'Yes, for six months.');

select ok(not has_function_privilege('authenticated', 'public.guard_rfq_question_change()', 'execute'),
  'signed-in users cannot call the question guard');

-- ---------------------------------------------------------------------------
-- The restricted member
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9260000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ update public.rfq_questions set rfq_id = 'e9260000-0000-0000-0000-0000000000b1', is_sensitive = false
      where id = 'a9260000-0000-0000-0000-000000000001' $$,
  '42501', null,
  'the attack: a member without Quote flow at X CANNOT move X''s question to its own brand''s request and unmark it');

select throws_ok(
  $$ update public.rfq_questions set rfq_id = 'e9260000-0000-0000-0000-0000000000b1'
      where id = 'a9260000-0000-0000-0000-000000000001' $$,
  '42501', null,
  'nor only move it');

select throws_ok(
  $$ update public.rfq_questions set is_sensitive = false where id = 'a9260000-0000-0000-0000-000000000001' $$,
  '42501', null,
  'nor unmark it where it is (as before)');

select throws_ok(
  $$ update public.rfq_colour_splits set rfq_id = 'e9260000-0000-0000-0000-0000000000b1'
      where id = 'a9260000-0000-0000-0000-0000000000c1' $$,
  '42501', null,
  'nor move X''s colour split to its own brand''s request');

select lives_ok(
  $$ insert into public.rfq_questions (rfq_id, prompt) values ('e9260000-0000-0000-0000-0000000000b1', 'Y''s own question') $$,
  'it still writes its own brand''s request, where it has Quote flow');

reset role;

select is(
  (select rfq_id::text || ' / ' || is_sensitive::text from public.rfq_questions where id = 'a9260000-0000-0000-0000-000000000001'),
  'e9260000-0000-0000-0000-0000000000a1 / true',
  'the question is still on X''s request, still sensitive');

select is(
  (select rfq_id::text from public.rfq_colour_splits where id = 'a9260000-0000-0000-0000-0000000000c1'),
  'e9260000-0000-0000-0000-0000000000a1',
  'the colour split is still on X''s request');

-- ---------------------------------------------------------------------------
-- The competing factory still reads only its own answer
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9260000-0000-0000-0000-000000000004","role":"authenticated"}';
set local role authenticated;

select is(
  (select array_agg(answer_text) from public.quote_question_answers where question_id = 'a9260000-0000-0000-0000-000000000001'),
  array['Floor $10.80.'],
  'the competing factory reads only its own answer to the sensitive question');

reset role;
set local request.jwt.claims = '{"sub":"c9260000-0000-0000-0000-000000000005","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::int from public.quote_question_answers where question_id = 'a9260000-0000-0000-0000-000000000001'),
  0, 'a factory that did not quote reads none');

reset role;

-- ---------------------------------------------------------------------------
-- The owner, who holds Quote flow at X
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9260000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ update public.rfq_questions set rfq_id = 'e9260000-0000-0000-0000-0000000000a2'
      where id = 'a9260000-0000-0000-0000-000000000001' $$,
  '22023', 'a question stays on its request',
  'even the owner CANNOT move a question to another of its requests');

select throws_ok(
  $$ update public.rfq_questions set is_sensitive = false where id = 'a9260000-0000-0000-0000-000000000001' $$,
  '22023', 'factories answered this question in confidence, so it stays sensitive',
  'nor make an answered sensitive question public');

select lives_ok(
  $$ update public.rfq_questions set prompt = 'Your lowest price at 1,000+ units, and who else you make this for?'
      where id = 'a9260000-0000-0000-0000-000000000001' $$,
  'the owner CAN still edit its wording');

select lives_ok(
  $$ update public.rfq_questions set is_sensitive = true where id = 'a9260000-0000-0000-0000-000000000002' $$,
  'and make an answered open question sensitive (more private is fine)');

select lives_ok(
  $$ update public.rfq_questions set is_sensitive = false where id = 'a9260000-0000-0000-0000-000000000003' $$,
  'and make a sensitive question nobody has answered yet public');

select lives_ok(
  $$ delete from public.rfq_questions where id = 'a9260000-0000-0000-0000-000000000003' $$,
  'and delete a question');

reset role;

-- The rule holds for everyone, the server key included.
set local role service_role;
select throws_ok(
  $$ update public.rfq_questions set rfq_id = 'e9260000-0000-0000-0000-0000000000b1'
      where id = 'a9260000-0000-0000-0000-000000000001' $$,
  '22023', 'a question stays on its request',
  'the server key CANNOT move a question either');
reset role;

-- After all of it, the competitor still reads only its own answer.
set local request.jwt.claims = '{"sub":"c9260000-0000-0000-0000-000000000004","role":"authenticated"}';
set local role authenticated;
select is(
  (select array_agg(answer_text) from public.quote_question_answers where question_id = 'a9260000-0000-0000-0000-000000000001'),
  array['Floor $10.80.'],
  'and still only its own answer at the end');
reset role;

select * from finish();
rollback;
