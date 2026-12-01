-- ============================================================================
-- A published request never goes back to draft, and only a request nobody
-- has seen can be deleted (20261201960000, audit TSC-23). Prefix
-- `pgtap-rstay-`, every count scoped to these fixtures.
--
-- The attack: a brand sets its open request back to 'draft' and deletes it,
-- and the cascade erases every factory's quote and every conversation on it.
-- Also: clearing the publish date to fake "never published", and deleting a
-- draft factories were invited to or saved.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(30);

insert into auth.users (id, email) values
  ('c9290000-0000-0000-0000-000000000001', 'rstay-brand@example.com'),
  ('c9290000-0000-0000-0000-000000000002', 'rstay-factory@example.com'),
  ('c9290000-0000-0000-0000-000000000003', 'rstay-staff@example.com'),
  ('c9290000-0000-0000-0000-000000000004', 'rstay-brand-two@example.com'),
  ('c9290000-0000-0000-0000-000000000005', 'rstay-brand-member@example.com');

insert into public.platform_admins (user_id) values ('c9290000-0000-0000-0000-000000000003');

insert into public.orgs (id, type, name, slug) values
  ('d9290000-0000-0000-0000-0000000000b1', 'brand',   'RStay Brand',     'pgtap-rstay-brand'),
  ('d9290000-0000-0000-0000-0000000000b2', 'brand',   'RStay Brand Two', 'pgtap-rstay-brand-two'),
  ('d9290000-0000-0000-0000-0000000000f1', 'factory', 'RStay Factory',   'pgtap-rstay-factory');

-- The member holds Approve samples only: no Quote flow.
insert into public.org_members (org_id, user_id, role, permissions) values
  ('d9290000-0000-0000-0000-0000000000b1', 'c9290000-0000-0000-0000-000000000001', 'owner',  null),
  ('d9290000-0000-0000-0000-0000000000b1', 'c9290000-0000-0000-0000-000000000005', 'member', '{approve}'),
  ('d9290000-0000-0000-0000-0000000000b2', 'c9290000-0000-0000-0000-000000000004', 'owner',  null),
  ('d9290000-0000-0000-0000-0000000000f1', 'c9290000-0000-0000-0000-000000000002', 'owner',  null);

insert into public.brand_profiles (org_id, verification_status) values
  ('d9290000-0000-0000-0000-0000000000b1', 'verified'),
  ('d9290000-0000-0000-0000-0000000000b2', 'verified');
insert into public.factory_profiles (org_id, country_code, moq, published_at, verification_status) values
  ('d9290000-0000-0000-0000-0000000000f1', 'PT', 100, now(), 'verified');

insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total, published_at) values
  -- the attack's target: open, quoted, with a conversation
  ('e9290000-0000-0000-0000-000000000001', 'd9290000-0000-0000-0000-0000000000b1', 'Quoted request',           'open',  'open_to_all',  300, now()),
  -- a real draft: never published, only the brand's own parts
  ('e9290000-0000-0000-0000-000000000002', 'd9290000-0000-0000-0000-0000000000b1', 'Real draft',               'draft', 'open_to_all',  100, null),
  -- already set back to draft before this migration, nothing attached
  ('e9290000-0000-0000-0000-000000000003', 'd9290000-0000-0000-0000-0000000000b1', 'Unpublished earlier',      'draft', 'open_to_all',  100, now()),
  -- a draft that somehow carries a factory's quote
  ('e9290000-0000-0000-0000-000000000004', 'd9290000-0000-0000-0000-0000000000b1', 'Draft with a quote',       'draft', 'open_to_all',  100, null),
  -- a draft to publish
  ('e9290000-0000-0000-0000-000000000005', 'd9290000-0000-0000-0000-0000000000b1', 'To publish',               'draft', 'open_to_all',  100, null),
  -- an open request to cancel
  ('e9290000-0000-0000-0000-000000000006', 'd9290000-0000-0000-0000-0000000000b1', 'To cancel',                'open',  'open_to_all',  100, now()),
  -- a draft with a conversation the factory wrote in
  ('e9290000-0000-0000-0000-000000000007', 'd9290000-0000-0000-0000-0000000000b1', 'Draft with a chat',        'draft', 'open_to_all',  100, null),
  -- the second brand's draft with a conversation, for staff's delete tool
  ('e9290000-0000-0000-0000-000000000008', 'd9290000-0000-0000-0000-0000000000b2', 'Brand two draft',          'draft', 'open_to_all',  100, null),
  -- a draft with an empty conversation the brand opened itself
  ('e9290000-0000-0000-0000-000000000009', 'd9290000-0000-0000-0000-0000000000b1', 'Draft with an empty chat', 'draft', 'open_to_all',  100, null),
  -- a draft a factory was invited to
  ('e9290000-0000-0000-0000-000000000010', 'd9290000-0000-0000-0000-0000000000b1', 'Draft with an invitation', 'draft', 'invited_only', 100, null),
  -- a draft a factory saved
  ('e9290000-0000-0000-0000-000000000011', 'd9290000-0000-0000-0000-0000000000b1', 'Draft a factory saved',    'draft', 'open_to_all',  100, null);

insert into public.quotes
  (id, rfq_id, factory_org_id, status, unit_price_cents, production_quantity,
   bulk_lead_time_days, deposit_pct, balance_pct, valid_until, submitted_at)
values
  ('f9290000-0000-0000-0000-000000000001', 'e9290000-0000-0000-0000-000000000001',
   'd9290000-0000-0000-0000-0000000000f1', 'submitted', 2150, 300, 30, 30, 70, current_date + 30, now()),
  ('f9290000-0000-0000-0000-000000000004', 'e9290000-0000-0000-0000-000000000004',
   'd9290000-0000-0000-0000-0000000000f1', 'draft', 2150, 100, 30, 30, 70, current_date + 30, null),
  ('f9290000-0000-0000-0000-000000000006', 'e9290000-0000-0000-0000-000000000006',
   'd9290000-0000-0000-0000-0000000000f1', 'submitted', 2150, 100, 30, 30, 70, current_date + 30, now());

insert into public.message_threads (id, rfq_id, brand_org_id, factory_org_id) values
  ('b9290000-0000-0000-0000-000000000001', 'e9290000-0000-0000-0000-000000000001',
   'd9290000-0000-0000-0000-0000000000b1', 'd9290000-0000-0000-0000-0000000000f1'),
  ('b9290000-0000-0000-0000-000000000007', 'e9290000-0000-0000-0000-000000000007',
   'd9290000-0000-0000-0000-0000000000b1', 'd9290000-0000-0000-0000-0000000000f1'),
  ('b9290000-0000-0000-0000-000000000008', 'e9290000-0000-0000-0000-000000000008',
   'd9290000-0000-0000-0000-0000000000b2', 'd9290000-0000-0000-0000-0000000000f1'),
  ('b9290000-0000-0000-0000-000000000009', 'e9290000-0000-0000-0000-000000000009',
   'd9290000-0000-0000-0000-0000000000b1', 'd9290000-0000-0000-0000-0000000000f1');

insert into public.messages (thread_id, sender_org_id, sender_user_id, body) values
  ('b9290000-0000-0000-0000-000000000001', 'd9290000-0000-0000-0000-0000000000f1',
   'c9290000-0000-0000-0000-000000000002', 'We can do it for $21.50, as quoted.'),
  ('b9290000-0000-0000-0000-000000000007', 'd9290000-0000-0000-0000-0000000000f1',
   'c9290000-0000-0000-0000-000000000002', 'Happy to quote once it is ready.'),
  ('b9290000-0000-0000-0000-000000000008', 'd9290000-0000-0000-0000-0000000000f1',
   'c9290000-0000-0000-0000-000000000002', 'Hello from the factory.');

insert into public.rfq_invitations (rfq_id, factory_org_id) values
  ('e9290000-0000-0000-0000-000000000010', 'd9290000-0000-0000-0000-0000000000f1');
insert into public.saved_rfqs (org_id, rfq_id, saved_by) values
  ('d9290000-0000-0000-0000-0000000000f1', 'e9290000-0000-0000-0000-000000000011', 'c9290000-0000-0000-0000-000000000002');

-- The real draft's own parts.
insert into public.rfq_questions (rfq_id, prompt) values ('e9290000-0000-0000-0000-000000000002', 'Lead time?');
insert into public.rfq_colour_splits (rfq_id, colour, quantity) values ('e9290000-0000-0000-0000-000000000002', 'White', 100);

select ok(not has_function_privilege('authenticated', 'public.guard_rfq_lifecycle()', 'execute'),
  'signed-in users cannot call the guard');

-- ---------------------------------------------------------------------------
-- A member without Quote flow is told about the permission first
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9290000-0000-0000-0000-000000000005","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ update public.rfqs set status = 'draft' where id = 'e9290000-0000-0000-0000-000000000001' $$,
  '42501', null,
  'a member without Quote flow setting an open request back to draft is refused for the permission');

select throws_ok(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000003' $$,
  '42501', null,
  'and so is its delete of a once-published draft, not told to "cancel it instead"');

reset role;

-- ---------------------------------------------------------------------------
-- The brand
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9290000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ update public.rfqs set status = 'draft' where id = 'e9290000-0000-0000-0000-000000000001' $$,
  '22023', 'a published request cannot go back to draft; cancel it instead',
  'the attack, step 1: the brand CANNOT set its open request back to draft');

select is_empty(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000001' returning id $$,
  'and an open request cannot be deleted (as before)');

select lives_ok(
  $$ update public.rfqs set title = 'Quoted request, edited' where id = 'e9290000-0000-0000-0000-000000000001' $$,
  'the brand still edits its open request');

select lives_ok(
  $$ update public.rfqs set published_at = now() + interval '1 minute' where id = 'e9290000-0000-0000-0000-000000000001' $$,
  'and its publish date may move forward (the composer stamps it again when inviting more vendors)');

select throws_ok(
  $$ update public.rfqs set published_at = null where id = 'e9290000-0000-0000-0000-000000000003' $$,
  '22023', 'a published request keeps its publish date',
  'the brand CANNOT clear a publish date to fake "never published"');

select throws_ok(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000003' $$,
  '22023', 'only a request nobody has seen can be deleted; cancel it instead',
  'a draft that was once published CANNOT be deleted');

select throws_ok(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000004' $$,
  '22023', 'only a request nobody has seen can be deleted; cancel it instead',
  'nor a draft that carries a factory''s quote');

select throws_ok(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000007' $$,
  '22023', 'only a request nobody has seen can be deleted; cancel it instead',
  'nor a draft with a conversation the factory wrote in');

select throws_ok(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000010' $$,
  '22023', 'only a request nobody has seen can be deleted; cancel it instead',
  'nor a draft a factory was invited to');

select throws_ok(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000011' $$,
  '22023', 'only a request nobody has seen can be deleted; cancel it instead',
  'nor a draft a factory saved');

select lives_ok(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000002' $$,
  'a real draft (never published, nothing from anyone else) IS deleted, as you would expect');

select lives_ok(
  $$ delete from public.rfqs where id = 'e9290000-0000-0000-0000-000000000009' $$,
  'and so is a draft with only an empty conversation the brand opened itself');

select lives_ok(
  $$ update public.rfqs set status = 'open', published_at = now() where id = 'e9290000-0000-0000-0000-000000000005' $$,
  'the brand still publishes a draft');

select lives_ok(
  $$ select public.cancel_rfq('e9290000-0000-0000-0000-000000000006', 'Changed our plans') $$,
  'and still cancels an open request, the way to close one');

reset role;

select is(
  (select status::text from public.rfqs where id = 'e9290000-0000-0000-0000-000000000001'),
  'open', 'the quoted request is still open');

select is(
  (select count(*)::int from public.quotes where rfq_id = 'e9290000-0000-0000-0000-000000000001')
  + (select count(*)::int from public.message_threads where rfq_id = 'e9290000-0000-0000-0000-000000000001')
  + (select count(*)::int from public.messages where thread_id = 'b9290000-0000-0000-0000-000000000001'),
  3, 'and the factory''s quote, the conversation and its message are all still there');

select is(
  (select count(*)::int from public.rfqs where id in ('e9290000-0000-0000-0000-000000000003',
                                                      'e9290000-0000-0000-0000-000000000004',
                                                      'e9290000-0000-0000-0000-000000000007',
                                                      'e9290000-0000-0000-0000-000000000010',
                                                      'e9290000-0000-0000-0000-000000000011')),
  5, 'the five refused deletes deleted nothing');

select is(
  (select published_at is not null from public.rfqs where id = 'e9290000-0000-0000-0000-000000000003'),
  true, 'the once-published draft still has its publish date');

select is(
  (select count(*)::int from public.rfq_invitations where rfq_id = 'e9290000-0000-0000-0000-000000000010')
  + (select count(*)::int from public.saved_rfqs where rfq_id = 'e9290000-0000-0000-0000-000000000011'),
  2, 'the factory''s invitation and saved entry are still there');

select is(
  (select count(*)::int from public.rfqs where id in ('e9290000-0000-0000-0000-000000000002', 'e9290000-0000-0000-0000-000000000009'))
  + (select count(*)::int from public.rfq_questions where rfq_id = 'e9290000-0000-0000-0000-000000000002')
  + (select count(*)::int from public.rfq_colour_splits where rfq_id = 'e9290000-0000-0000-0000-000000000002')
  + (select count(*)::int from public.message_threads where id = 'b9290000-0000-0000-0000-000000000009'),
  0, 'the real draft went with its own question and colour split, and the empty-chat draft with its empty conversation');

select is(
  (select status::text from public.rfqs where id = 'e9290000-0000-0000-0000-000000000005'),
  'open', 'the published draft is open');

select is(
  (select status::text from public.rfqs where id = 'e9290000-0000-0000-0000-000000000006'),
  'cancelled', 'the cancelled request is cancelled');

select is(
  (select count(*)::int from public.quotes where rfq_id = 'e9290000-0000-0000-0000-000000000006'),
  1, 'and cancelling kept the factory''s quote');

-- ---------------------------------------------------------------------------
-- Not checked: the server key, and staff deleting a company
-- ---------------------------------------------------------------------------

set local role service_role;
select lives_ok(
  $$ update public.rfqs set status = 'draft' where id = 'e9290000-0000-0000-0000-000000000005' $$,
  'the server key can still write a status (the seed and scripts do)');
reset role;

set local request.jwt.claims = '{"sub":"c9290000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select lives_ok(
  $$ select public.admin_delete_brand('d9290000-0000-0000-0000-0000000000b2', 'RStay Brand Two') $$,
  'staff still delete a brand whose draft has a conversation (its requests go with the company)');
reset role;

select is(
  (select count(*)::int from public.rfqs where id = 'e9290000-0000-0000-0000-000000000008'),
  0, 'and its request went with it');

select is(
  (select count(*)::int from public.orgs where id = 'd9290000-0000-0000-0000-0000000000b2'),
  0, 'the brand is deleted');

select * from finish();
rollback;
