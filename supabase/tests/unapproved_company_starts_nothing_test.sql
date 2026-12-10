-- ============================================================================
-- A company TSC has not approved starts no business (20261130400000, audit
-- TSC-25). Prefix `pgtap-approval-`, every count scoped to these fixtures.
--
-- The attack: a brand nobody approved (or one staff declined) uses the API the
-- screens hide from it: publishes requests, invites and messages factories,
-- rings them, awards a quote. A factory waiting for review messages and rings
-- the brand behind any open request.
--
-- And what must not break: a company staff send back for more information
-- keeps the order it already has.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(38);

insert into auth.users (id, email) values
  ('c9250000-0000-0000-0000-000000000001', 'approval-ok-brand@example.com'),
  ('c9250000-0000-0000-0000-000000000002', 'approval-new-brand@example.com'),
  ('c9250000-0000-0000-0000-000000000003', 'approval-pending-brand@example.com'),
  ('c9250000-0000-0000-0000-000000000004', 'approval-declined-brand@example.com'),
  ('c9250000-0000-0000-0000-000000000005', 'approval-ok-factory@example.com'),
  ('c9250000-0000-0000-0000-000000000006', 'approval-pending-factory@example.com');

insert into public.orgs (id, type, name, slug) values
  ('d9250000-0000-0000-0000-0000000000b1', 'brand',   'Approval OK Brand',        'pgtap-approval-ok-brand'),
  ('d9250000-0000-0000-0000-0000000000b2', 'brand',   'Approval New Brand',       'pgtap-approval-new-brand'),
  ('d9250000-0000-0000-0000-0000000000b3', 'brand',   'Approval Pending Brand',   'pgtap-approval-pending-brand'),
  ('d9250000-0000-0000-0000-0000000000b4', 'brand',   'Approval Declined Brand',  'pgtap-approval-declined-brand'),
  ('d9250000-0000-0000-0000-0000000000f1', 'factory', 'Approval OK Factory',      'pgtap-approval-ok-factory'),
  ('d9250000-0000-0000-0000-0000000000f2', 'factory', 'Approval Pending Factory', 'pgtap-approval-pending-factory');

insert into public.org_members (org_id, user_id, role) values
  ('d9250000-0000-0000-0000-0000000000b1', 'c9250000-0000-0000-0000-000000000001', 'owner'),
  ('d9250000-0000-0000-0000-0000000000b2', 'c9250000-0000-0000-0000-000000000002', 'owner'),
  ('d9250000-0000-0000-0000-0000000000b3', 'c9250000-0000-0000-0000-000000000003', 'owner'),
  ('d9250000-0000-0000-0000-0000000000b4', 'c9250000-0000-0000-0000-000000000004', 'owner'),
  ('d9250000-0000-0000-0000-0000000000f1', 'c9250000-0000-0000-0000-000000000005', 'owner'),
  ('d9250000-0000-0000-0000-0000000000f2', 'c9250000-0000-0000-0000-000000000006', 'owner');

-- The new brand has no profile at all, as after sign-up. The pending brand is
-- approved until it has awarded, below. The declined brand also holds a
-- verified factory profile: approval follows the type it is now.
insert into public.brand_profiles (org_id, verification_status) values
  ('d9250000-0000-0000-0000-0000000000b1', 'verified'),
  ('d9250000-0000-0000-0000-0000000000b3', 'verified'),
  ('d9250000-0000-0000-0000-0000000000b4', 'rejected');

insert into public.factory_profiles (org_id, country_code, moq, published_at, verification_status) values
  ('d9250000-0000-0000-0000-0000000000f1', 'PT', 100, now(), 'verified'),
  ('d9250000-0000-0000-0000-0000000000f2', 'PT', 100, now(), 'pending'),
  ('d9250000-0000-0000-0000-0000000000b4', 'PT', 100, null,  'verified');

insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total) values
  ('e9250000-0000-0000-0000-000000000001', 'd9250000-0000-0000-0000-0000000000b2', 'New brand draft',    'draft', 'open_to_all',  100),
  ('e9250000-0000-0000-0000-000000000002', 'd9250000-0000-0000-0000-0000000000b2', 'New brand private',  'open',  'invited_only', 100),
  ('e9250000-0000-0000-0000-000000000003', 'd9250000-0000-0000-0000-0000000000b2', 'New brand open',     'open',  'open_to_all',  100),
  ('e9250000-0000-0000-0000-000000000004', 'd9250000-0000-0000-0000-0000000000b1', 'OK brand open',      'open',  'open_to_all',  100),
  ('e9250000-0000-0000-0000-000000000005', 'd9250000-0000-0000-0000-0000000000b3', 'Pending brand open', 'open',  'open_to_all',  100);

-- Conversations that already exist, with no order behind them.
insert into public.message_threads (id, rfq_id, brand_org_id, factory_org_id) values
  ('b9250000-0000-0000-0000-000000000001', 'e9250000-0000-0000-0000-000000000003',
   'd9250000-0000-0000-0000-0000000000b2', 'd9250000-0000-0000-0000-0000000000f1'),
  ('b9250000-0000-0000-0000-000000000002', 'e9250000-0000-0000-0000-000000000004',
   'd9250000-0000-0000-0000-0000000000b1', 'd9250000-0000-0000-0000-0000000000f2');

insert into public.quotes
  (id, rfq_id, factory_org_id, status, unit_price_cents, production_quantity,
   bulk_lead_time_days, deposit_pct, balance_pct, valid_until, submitted_at)
values
  ('f9250000-0000-0000-0000-000000000001', 'e9250000-0000-0000-0000-000000000003',
   'd9250000-0000-0000-0000-0000000000f1', 'submitted', 2000, 100, 28, 30, 70, current_date + 30, now()),
  ('f9250000-0000-0000-0000-000000000004', 'e9250000-0000-0000-0000-000000000004',
   'd9250000-0000-0000-0000-0000000000f1', 'submitted', 2000, 100, 28, 30, 70, current_date + 30, now()),
  ('f9250000-0000-0000-0000-000000000005', 'e9250000-0000-0000-0000-000000000005',
   'd9250000-0000-0000-0000-0000000000f1', 'submitted', 2000, 100, 28, 30, 70, current_date + 30, now());

do $$
begin
  perform public.record_call_text_check('c9250000-0000-0000-0000-000000000002', array['Approval talk']);
  perform public.record_call_text_check('c9250000-0000-0000-0000-000000000001', array['Approval talk']);
end;
$$;

-- The pending brand awards while approved; then staff send it back for more
-- information, which makes it pending again.
set local request.jwt.claims = '{"sub":"c9250000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select public.award_quote('f9250000-0000-0000-0000-000000000005');
reset role;
update public.brand_profiles set verification_status = 'pending'
 where org_id = 'd9250000-0000-0000-0000-0000000000b3';

-- ---------------------------------------------------------------------------
-- Who is approved
-- ---------------------------------------------------------------------------

select ok(public.org_is_approved('d9250000-0000-0000-0000-0000000000b1'), 'a verified brand is approved');
select ok(not public.org_is_approved('d9250000-0000-0000-0000-0000000000b2'), 'a brand with no profile is not');
select ok(not public.org_is_approved('d9250000-0000-0000-0000-0000000000b3'), 'a pending brand is not');
select ok(not public.org_is_approved('d9250000-0000-0000-0000-0000000000b4'),
  'a declined brand is not, even holding a verified factory profile: approval follows its type');
select ok(not public.org_is_approved('d9250000-0000-0000-0000-0000000000f2'), 'a pending factory is not');
select ok(not has_function_privilege('authenticated', 'public.org_is_approved(uuid)', 'execute')
          and not has_function_privilege('authenticated', 'public.guard_company_approved()', 'execute'),
  'signed-in users cannot call the helper or the guard');

-- ---------------------------------------------------------------------------
-- A brand nobody approved
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9250000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ insert into public.rfqs (brand_org_id, status, visibility, title) values
       ('d9250000-0000-0000-0000-0000000000b2', 'draft', 'open_to_all', 'Urgent: confirm your TSC payout details') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT create a request');

select throws_ok(
  $$ update public.rfqs set status = 'open', published_at = now() where id = 'e9250000-0000-0000-0000-000000000001' $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT publish a request it already had');

select throws_ok(
  $$ update public.rfqs set visibility = 'open_to_all' where id = 'e9250000-0000-0000-0000-000000000002' $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT open a private request to every factory (that tells up to 20 of them)');

select lives_ok(
  $$ update public.rfqs set title = 'New brand draft, edited' where id = 'e9250000-0000-0000-0000-000000000001' $$,
  'it CAN still edit a draft it has: that starts nothing');

select throws_ok(
  $$ insert into public.rfq_invitations (rfq_id, factory_org_id) values
       ('e9250000-0000-0000-0000-000000000002', 'd9250000-0000-0000-0000-0000000000f1') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT invite a factory');

select throws_ok(
  $$ select public.open_rfq_thread('e9250000-0000-0000-0000-000000000002', 'd9250000-0000-0000-0000-0000000000f1') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT open a conversation with a factory');

select lives_ok(
  $$ select public.open_rfq_thread('e9250000-0000-0000-0000-000000000003', 'd9250000-0000-0000-0000-0000000000f1') $$,
  'reopening a conversation it already has is not new (but it cannot write there, next)');

select throws_ok(
  $$ insert into public.messages (thread_id, sender_org_id, sender_user_id, body) values
       ('b9250000-0000-0000-0000-000000000001', 'd9250000-0000-0000-0000-0000000000b2',
        'c9250000-0000-0000-0000-000000000002', 'Hello, can we talk about a large order?') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT message a factory where no order exists');

select throws_ok(
  $$ select public.start_call_now('b9250000-0000-0000-0000-000000000001') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT ring the factory');

select throws_ok(
  $$ select public.propose_call('b9250000-0000-0000-0000-000000000001', now() + interval '2 days', 30,
                                'Approval talk', null, 'Europe/London') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT propose a call');

select throws_ok(
  $$ select public.award_quote('f9250000-0000-0000-0000-000000000001') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT award a quote, so no order starts');

reset role;

select is(
  (select count(*)::int from public.production_orders where quote_id = 'f9250000-0000-0000-0000-000000000001'),
  0, 'no order was started for the refused award');

select is(
  (select count(*)::int from public.rfqs where brand_org_id = 'd9250000-0000-0000-0000-0000000000b2'),
  3, 'no request was created');

-- ---------------------------------------------------------------------------
-- A brand staff sent back for more information keeps its order
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9250000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ insert into public.rfqs (brand_org_id, status, visibility, title) values
       ('d9250000-0000-0000-0000-0000000000b3', 'draft', 'open_to_all', 'Pending request') $$,
  '42501', 'TSC has not approved this company yet',
  'a pending brand CANNOT create a request');

select lives_ok(
  $$ select public.open_order_thread((select id from public.production_orders
                                       where quote_id = 'f9250000-0000-0000-0000-000000000005')) $$,
  'its order''s conversation still opens');

select lives_ok(
  $$ insert into public.messages (thread_id, sender_org_id, sender_user_id, body)
     select t.id, 'd9250000-0000-0000-0000-0000000000b3', 'c9250000-0000-0000-0000-000000000003', 'About our order'
       from public.message_threads t
      where t.order_id = (select id from public.production_orders where quote_id = 'f9250000-0000-0000-0000-000000000005') $$,
  'it CAN still message about its order');

select lives_ok(
  $$ select public.start_call_now(t.id)
       from public.message_threads t
      where t.order_id = (select id from public.production_orders where quote_id = 'f9250000-0000-0000-0000-000000000005') $$,
  'and ring the factory about it');

select lives_ok(
  $$ select public.open_rfq_thread('e9250000-0000-0000-0000-000000000005', 'd9250000-0000-0000-0000-0000000000f1') $$,
  'the request conversation behind its order opens too');

select lives_ok(
  $$ insert into public.messages (thread_id, sender_org_id, sender_user_id, body)
     select t.id, 'd9250000-0000-0000-0000-0000000000b3', 'c9250000-0000-0000-0000-000000000003', 'About the order'
       from public.message_threads t
      where t.rfq_id = 'e9250000-0000-0000-0000-000000000005' and t.factory_org_id = 'd9250000-0000-0000-0000-0000000000f1' $$,
  'and it CAN write there: that request has an order');

reset role;

-- ---------------------------------------------------------------------------
-- A declined brand
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9250000-0000-0000-0000-000000000004","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ insert into public.rfqs (brand_org_id, status, visibility, title) values
       ('d9250000-0000-0000-0000-0000000000b4', 'open', 'open_to_all', 'Declined request') $$,
  '42501', 'TSC has not approved this company yet',
  'a declined brand CANNOT create or publish a request');

reset role;

-- ---------------------------------------------------------------------------
-- A factory waiting for review
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9250000-0000-0000-0000-000000000006","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ select public.open_rfq_thread('e9250000-0000-0000-0000-000000000003', 'd9250000-0000-0000-0000-0000000000f2') $$,
  '42501', 'TSC has not approved this company yet',
  'a pending factory CANNOT open a conversation on an open request');

select throws_ok(
  $$ insert into public.messages (thread_id, sender_org_id, sender_user_id, body) values
       ('b9250000-0000-0000-0000-000000000002', 'd9250000-0000-0000-0000-0000000000f2',
        'c9250000-0000-0000-0000-000000000006', 'We can make this. Can we talk?') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT message the brand');

select throws_ok(
  $$ select public.start_call_now('b9250000-0000-0000-0000-000000000002') $$,
  '42501', 'TSC has not approved this company yet',
  'it CANNOT ring the brand');

reset role;

-- ---------------------------------------------------------------------------
-- Approved companies are unaffected
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9250000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;

select lives_ok(
  $$ insert into public.rfqs (id, brand_org_id, status, visibility, title, quantity_total) values
       ('e9250000-0000-0000-0000-000000000009', 'd9250000-0000-0000-0000-0000000000b1', 'draft', 'invited_only', 'OK brand new', 100) $$,
  'an approved brand creates a request');

select lives_ok(
  $$ update public.rfqs set status = 'open', visibility = 'open_to_all', published_at = now()
      where id = 'e9250000-0000-0000-0000-000000000009' $$,
  'and publishes it to every factory');

select lives_ok(
  $$ insert into public.rfq_invitations (rfq_id, factory_org_id) values
       ('e9250000-0000-0000-0000-000000000004', 'd9250000-0000-0000-0000-0000000000f1') $$,
  'invites a factory');

select lives_ok(
  $$ select public.open_rfq_thread('e9250000-0000-0000-0000-000000000004', 'd9250000-0000-0000-0000-0000000000f1') $$,
  'opens a conversation with it');

select lives_ok(
  $$ insert into public.messages (thread_id, sender_org_id, sender_user_id, body)
     select t.id, 'd9250000-0000-0000-0000-0000000000b1', 'c9250000-0000-0000-0000-000000000001', 'Hello'
       from public.message_threads t
      where t.rfq_id = 'e9250000-0000-0000-0000-000000000004' and t.factory_org_id = 'd9250000-0000-0000-0000-0000000000f1' $$,
  'messages it');

select lives_ok(
  $$ select public.propose_call(t.id, now() + interval '2 days', 30, 'Approval talk', null, 'Europe/London')
       from public.message_threads t
      where t.rfq_id = 'e9250000-0000-0000-0000-000000000004' and t.factory_org_id = 'd9250000-0000-0000-0000-0000000000f1' $$,
  'proposes a call');

select lives_ok(
  $$ select public.award_quote('f9250000-0000-0000-0000-000000000004') $$,
  'and awards a quote');

reset role;

select is(
  (select status::text from public.production_orders where quote_id = 'f9250000-0000-0000-0000-000000000004'),
  'pending_schedule', 'its order started');

-- The server key is not checked: the seed and server jobs write as it.
set local role service_role;
select lives_ok(
  $$ insert into public.rfqs (brand_org_id, status, visibility, title) values
       ('d9250000-0000-0000-0000-0000000000b2', 'draft', 'open_to_all', 'Written by the server') $$,
  'the server key can still write a request for any company');
reset role;

select * from finish();
rollback;
