-- ============================================================================
-- Emails to platform staff (20261210200000)
-- ----------------------------------------------------------------------------
-- Prefix `pgtap-admmail-`, ids `ad…`; every count is scoped to these fixtures
-- (other suites and the smoke test leave admins and events behind).
--
-- Negative first: nobody in a browser, staff included, reads or writes the
-- queue or runs its functions. Then each event is queued exactly once, and a
-- write that is not the event queues nothing.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(53);

insert into auth.users (id, email) values
  ('ad110000-0000-0000-0000-000000000001', 'admmail-staff-one@tsc-staff.com'),
  ('ad110000-0000-0000-0000-000000000002', 'admmail-staff-two@tsc-staff.com'),
  ('ad110000-0000-0000-0000-000000000003', 'admmail-brand@acme-apparel.com'),
  ('ad110000-0000-0000-0000-000000000004', 'admmail-factory@porto-knits.com'),
  ('ad110000-0000-0000-0000-000000000005', 'admmail-demo@example.com'),
  ('ad110000-0000-0000-0000-000000000006', 'admmail-newco@new-label.com'),
  ('ad110000-0000-0000-0000-000000000007', 'admmail-broken@broken-queue.com');

insert into public.platform_admins (user_id) values
  ('ad110000-0000-0000-0000-000000000001'),
  ('ad110000-0000-0000-0000-000000000002');

-- Every admin in this database, whoever else's suite added one.
create temporary table admmail_admins as
  select count(*)::int as n from public.platform_admins a join auth.users u on u.id = a.user_id;
grant select on admmail_admins to public;

insert into public.orgs (id, type, name, slug) values
  ('ad120000-0000-0000-0000-0000000000b1', 'brand',   'Admmail Brand',   'pgtap-admmail-brand'),
  ('ad120000-0000-0000-0000-0000000000f1', 'factory', 'Admmail Factory', 'pgtap-admmail-factory'),
  ('ad120000-0000-0000-0000-0000000000d1', 'brand',   'Admmail Demo',    'pgtap-admmail-demo');

insert into public.org_members (org_id, user_id, role) values
  ('ad120000-0000-0000-0000-0000000000b1', 'ad110000-0000-0000-0000-000000000003', 'owner'),
  ('ad120000-0000-0000-0000-0000000000f1', 'ad110000-0000-0000-0000-000000000004', 'owner'),
  ('ad120000-0000-0000-0000-0000000000d1', 'ad110000-0000-0000-0000-000000000005', 'owner');

-- ---------------------------------------------------------------------------
-- Nobody in a browser
-- ---------------------------------------------------------------------------

set local role anon;
select throws_ok($$select count(*) from public.admin_email_events$$, '42501', null, 'anon cannot read the staff events');
select throws_ok($$select count(*) from public.admin_email_outbox$$, '42501', null, 'anon cannot read the staff outbox');
reset role;

set local request.jwt.claims = '{"sub":"ad110000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select count(*) from public.admin_email_events$$, '42501', null, 'a company member cannot read the staff events');
select throws_ok($$select count(*) from public.admin_email_outbox$$, '42501', null, 'nor the staff outbox');
select throws_ok($$insert into public.admin_email_events (kind, dedupe_key) values ('rfq_published', 'x')$$, '42501', null, 'nor write an event');
select throws_ok($$insert into public.admin_email_outbox (event_id, recipient_user_id, recipient_email)
                   values (gen_random_uuid(), 'ad110000-0000-0000-0000-000000000003', 'me@acme-apparel.com')$$,
  '42501', null, 'nor add themselves as a recipient');
select throws_ok($$select * from public.claim_admin_emails(10)$$, '42501', null, 'nor claim the staff emails');
select throws_ok($$select public.enqueue_admin_email('rfq_published', 'x', null, null)$$, '42501', null, 'nor queue one');
reset role;

-- Staff read nothing either: only the server sends.
set local request.jwt.claims = '{"sub":"ad110000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select count(*) from public.admin_email_outbox$$, '42501', null, 'a platform admin cannot read the outbox from a browser');
select throws_ok($$select * from public.claim_admin_emails(10)$$, '42501', null, 'nor claim it');
reset role;

select ok(not has_function_privilege('authenticated', p.oid, 'execute'), 'a signed-in account cannot run ' || p.proname)
  from pg_proc p
 where p.pronamespace = 'public'::regnamespace
   and p.proname in ('enqueue_admin_email', 'queue_admin_attention_emails', 'admin_email_test_company',
                     'claim_admin_emails', 'finish_admin_email', 'skip_admin_email')
 order by p.proname;

-- ---------------------------------------------------------------------------
-- A company is created: once, through create_org, one row per admin
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"ad110000-0000-0000-0000-000000000006","role":"authenticated"}';
set local role authenticated;
select public.create_org('Admmail New Label', 'brand');
-- The same signup sent twice returns the same company.
select public.create_org('Admmail New Label', 'brand');
reset role;

create temporary table admmail_new as
  select o.id from public.orgs o join public.org_members m on m.org_id = o.id
   where m.user_id = 'ad110000-0000-0000-0000-000000000006';
grant select on admmail_new to public;

select is((select count(*)::int from public.admin_email_events where kind = 'company_created' and org_id = (select id from admmail_new)),
  1, 'a new company is one event, however often the signup is sent');
select is((select count(*)::int from public.admin_email_outbox x join public.admin_email_events e on e.id = x.event_id
            where e.org_id = (select id from admmail_new) and e.kind = 'company_created'),
  (select n from admmail_admins), 'one email per platform admin');
select is((select count(*)::int from public.admin_email_outbox x join public.admin_email_events e on e.id = x.event_id
            where e.org_id = (select id from admmail_new)
              and x.recipient_email in ('admmail-staff-one@tsc-staff.com', 'admmail-staff-two@tsc-staff.com')),
  2, 'at each admin''s own address');

update public.orgs set name = 'Admmail New Label Ltd' where id = (select id from admmail_new);
select is((select count(*)::int from public.admin_email_events where org_id = (select id from admmail_new)),
  1, 'renaming the company queues nothing');

insert into public.orgs (id, type, name, slug, is_demo) values
  ('ad120000-0000-0000-0000-0000000000d2', 'brand', 'Admmail Flagged Demo', 'pgtap-admmail-flagged', true);
select is((select count(*)::int from public.admin_email_events where org_id = 'ad120000-0000-0000-0000-0000000000d2'),
  0, 'a demo company is not news');

-- ---------------------------------------------------------------------------
-- A profile is sent for review: once, when signup is finished
-- ---------------------------------------------------------------------------

insert into public.brand_profiles (org_id, hq_location) values ('ad120000-0000-0000-0000-0000000000b1', 'London, UK');
select is((select count(*)::int from public.admin_email_events where kind = 'profile_submitted' and org_id = 'ad120000-0000-0000-0000-0000000000b1'),
  0, 'a profile still being filled in queues nothing');

update public.brand_profiles set onboarding_completed_at = now() where org_id = 'ad120000-0000-0000-0000-0000000000b1';
select is((select count(*)::int from public.admin_email_events where kind = 'profile_submitted' and org_id = 'ad120000-0000-0000-0000-0000000000b1'),
  1, 'finishing signup is one event');

update public.brand_profiles set onboarding_completed_at = now() + interval '1 minute', hq_location = 'Leeds, UK'
 where org_id = 'ad120000-0000-0000-0000-0000000000b1';
select is((select count(*)::int from public.admin_email_events where kind = 'profile_submitted' and org_id = 'ad120000-0000-0000-0000-0000000000b1'),
  1, 'editing the finished profile queues nothing more');

insert into public.factory_profiles (org_id, country_code, moq, onboarding_completed_at) values
  ('ad120000-0000-0000-0000-0000000000f1', 'PT', 100, now());
select is((select count(*)::int from public.admin_email_events where kind = 'profile_submitted' and org_id = 'ad120000-0000-0000-0000-0000000000f1'),
  1, 'a factory profile saved finished is one event too');

-- Staff finishing an unfinished signup by approving it: nobody sent anything.
insert into public.brand_profiles (org_id, hq_location) values ('ad120000-0000-0000-0000-0000000000d1', 'Paris, FR');
select set_config('tsc.staff_approval', 'on', true);
update public.brand_profiles set onboarding_completed_at = now() where org_id = 'ad120000-0000-0000-0000-0000000000d1';
select set_config('tsc.staff_approval', '', true);
select is((select count(*)::int from public.admin_email_events where kind = 'profile_submitted' and org_id = 'ad120000-0000-0000-0000-0000000000d1'),
  0, 'staff approving an unfinished signup is not a submission');

-- ---------------------------------------------------------------------------
-- A profile sent back: once per resubmission
-- ---------------------------------------------------------------------------

insert into public.review_resubmission_email_outbox (org_id, resubmitted_at) values
  ('ad120000-0000-0000-0000-0000000000b1', '2026-12-10 10:00:00+00');
select is((select count(*)::int from public.admin_email_events where kind = 'profile_resubmitted' and org_id = 'ad120000-0000-0000-0000-0000000000b1'),
  1, 'a resubmission is one event');
update public.review_resubmission_email_outbox set status = 'sent' where org_id = 'ad120000-0000-0000-0000-0000000000b1';
select is((select count(*)::int from public.admin_email_events where kind = 'profile_resubmitted' and org_id = 'ad120000-0000-0000-0000-0000000000b1'),
  1, 'the ops alert being sent queues nothing more');
insert into public.review_resubmission_email_outbox (org_id, resubmitted_at) values
  ('ad120000-0000-0000-0000-0000000000b1', '2026-12-11 10:00:00+00');
select is((select count(*)::int from public.admin_email_events where kind = 'profile_resubmitted' and org_id = 'ad120000-0000-0000-0000-0000000000b1'),
  2, 'sending it back again is a second one');

-- ---------------------------------------------------------------------------
-- A request is published: once
-- ---------------------------------------------------------------------------

insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total) values
  ('ad130000-0000-0000-0000-000000000001', 'ad120000-0000-0000-0000-0000000000b1', 'Admmail linen shirts', 'draft', 'open_to_all', 100);
select is((select count(*)::int from public.admin_email_events where kind = 'rfq_published' and subject_id = 'ad130000-0000-0000-0000-000000000001'),
  0, 'a draft queues nothing');
update public.rfqs set title = 'Admmail linen shirts, white' where id = 'ad130000-0000-0000-0000-000000000001';
select is((select count(*)::int from public.admin_email_events where kind = 'rfq_published' and subject_id = 'ad130000-0000-0000-0000-000000000001'),
  0, 'nor editing it');
update public.rfqs set status = 'open', published_at = now() where id = 'ad130000-0000-0000-0000-000000000001';
select is((select count(*)::int from public.admin_email_events where kind = 'rfq_published' and subject_id = 'ad130000-0000-0000-0000-000000000001'),
  1, 'publishing it is one event');
-- Inviting more vendors stamps the publish date again.
update public.rfqs set published_at = now() + interval '1 hour' where id = 'ad130000-0000-0000-0000-000000000001';
select is((select count(*)::int from public.admin_email_events where kind = 'rfq_published' and subject_id = 'ad130000-0000-0000-0000-000000000001'),
  1, 'stamping the publish date again is not a new request');
insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total, published_at) values
  ('ad130000-0000-0000-0000-000000000002', 'ad120000-0000-0000-0000-0000000000b1', 'Admmail knit tops', 'open', 'open_to_all', 100, now());
select is((select count(*)::int from public.admin_email_events where kind = 'rfq_published' and subject_id = 'ad130000-0000-0000-0000-000000000002'),
  1, 'a request saved already published is one event');

-- ---------------------------------------------------------------------------
-- Money waiting on staff: read when the sender runs, once per item
-- ---------------------------------------------------------------------------

insert into public.factory_withdrawals (id, org_id, provider, amount_cents, currency, paid_to) values
  ('ad140000-0000-0000-0000-000000000001', 'ad120000-0000-0000-0000-0000000000f1', 'wise', 125000, 'USD', 'Porto Bank ending 4417');
select is((select count(*)::int from public.admin_email_events where kind = 'withdrawal_requested' and subject_id = 'ad140000-0000-0000-0000-000000000001'),
  0, 'a withdrawal is not queued by its insert');
select public.queue_admin_attention_emails();
select public.queue_admin_attention_emails();
select is((select count(*)::int from public.admin_email_events where kind = 'withdrawal_requested' and subject_id = 'ad140000-0000-0000-0000-000000000001'),
  1, 'the sender''s read queues it once, however often it reads');
select is((select data ->> 'amount_cents' from public.admin_email_events where subject_id = 'ad140000-0000-0000-0000-000000000001'),
  '125000', 'with its amount');
update public.factory_withdrawals set status = 'declined', reason = 'Wrong account' where id = 'ad140000-0000-0000-0000-000000000001';
select public.queue_admin_attention_emails();
select is((select count(*)::int from public.admin_email_events where kind = 'withdrawal_requested' and org_id = 'ad120000-0000-0000-0000-0000000000f1'),
  1, 'a declined withdrawal queues nothing more');

-- Money held on a cancelled order whose refund Stripe refused.
update public.brand_profiles set verification_status = 'verified' where org_id = 'ad120000-0000-0000-0000-0000000000b1';
update public.factory_profiles set verification_status = 'verified', published_at = now() where org_id = 'ad120000-0000-0000-0000-0000000000f1';
insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total, published_at) values
  ('ad130000-0000-0000-0000-000000000003', 'ad120000-0000-0000-0000-0000000000b1', 'Admmail order', 'open', 'open_to_all', 100, now());
insert into public.quotes (id, rfq_id, factory_org_id, status, unit_price_cents, production_quantity,
                           bulk_lead_time_days, deposit_pct, balance_pct, valid_until, submitted_at)
values ('ad150000-0000-0000-0000-000000000001', 'ad130000-0000-0000-0000-000000000003',
        'ad120000-0000-0000-0000-0000000000f1', 'submitted', 2000, 100, 28, 30, 70, current_date + 30, now());
set local request.jwt.claims = '{"sub":"ad110000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select public.award_quote('ad150000-0000-0000-0000-000000000001');
select public.agree_schedule((select id from public.production_orders where quote_id = 'ad150000-0000-0000-0000-000000000001'), 1);
reset role;

create temporary table admmail_paid as
  select p.id from public.order_payments p join public.production_orders o on o.id = p.order_id
   where o.quote_id = 'ad150000-0000-0000-0000-000000000001' order by p.created_at, p.id limit 1;
grant select on admmail_paid to public;
update public.order_payments set state = 'confirmed', confirmed_at = now(), charged_cents = 64200 where id = (select id from admmail_paid);
update public.production_orders set status = 'cancelled' where quote_id = 'ad150000-0000-0000-0000-000000000001';
select public.queue_admin_attention_emails();
select is((select count(*)::int from public.admin_email_events where kind = 'refund_failed' and subject_id = (select id from admmail_paid)),
  0, 'money on a cancelled order that is being refunded is not staff''s');
update public.order_payments set refund_failed_at = now() where id = (select id from admmail_paid);
select public.queue_admin_attention_emails();
update public.order_payments set refund_failed_at = now() + interval '1 day' where id = (select id from admmail_paid);
select public.queue_admin_attention_emails();
select is((select count(*)::int from public.admin_email_events where kind = 'refund_failed' and subject_id = (select id from admmail_paid)),
  1, 'a refused refund is one event, however often it is tried again');

-- A Stripe withdrawal that stopped half-way: staff's after 15 minutes, not before.
insert into public.stripe_withdrawals (id, org_id, stripe_account_id, request_key, request_id, amount_minor, currency, usd_cents, state, created_at) values
  ('ad160000-0000-0000-0000-000000000001', 'ad120000-0000-0000-0000-0000000000f1', 'acct_admmail', 'admmail-old', gen_random_uuid(), 48000, 'USD', 48000, 'claimed', now() - interval '20 minutes'),
  ('ad160000-0000-0000-0000-000000000002', 'ad120000-0000-0000-0000-0000000000f1', 'acct_admmail', 'admmail-new', gen_random_uuid(), 9000, 'USD', 9000, 'claimed', now() - interval '2 minutes');
select public.queue_admin_attention_emails();
select public.queue_admin_attention_emails();
select is((select count(*)::int from public.admin_email_events where kind = 'payout_failed' and subject_id = 'ad160000-0000-0000-0000-000000000001'),
  1, 'a Stripe withdrawal stopped for 20 minutes is one "payout not completed" event');
select is((select count(*)::int from public.admin_email_events where subject_id = 'ad160000-0000-0000-0000-000000000002'),
  0, 'one still running for 2 minutes is not staff''s yet');

-- ---------------------------------------------------------------------------
-- The sender: test companies are skipped, the rest claimed for the server
-- ---------------------------------------------------------------------------

-- An event about the demo-domain company, and one about a real one.
select public.enqueue_admin_email('rfq_published', 'admmail-test:demo', 'ad120000-0000-0000-0000-0000000000d1', null);
select public.enqueue_admin_email('rfq_published', 'admmail-test:real', 'ad120000-0000-0000-0000-0000000000b1', null);
select is(public.enqueue_admin_email('rfq_published', 'admmail-test:real', 'ad120000-0000-0000-0000-0000000000b1', null),
  null, 'the same key twice is one event');

select ok(public.admin_email_test_company('ad120000-0000-0000-0000-0000000000d1'), 'a company whose people all use a test domain is test data');
select ok(not public.admin_email_test_company('ad120000-0000-0000-0000-0000000000b1'), 'a real company is not');

-- Rows queued before this test (another suite, a populated stack) wait for
-- tomorrow, and the claim has no practical cap: what is claimed is only this
-- file's (every event here is created in this transaction, at now()).
update public.admin_email_outbox x set next_attempt_at = now() + interval '1 day'
  from public.admin_email_events e
 where e.id = x.event_id and x.status = 'pending' and e.created_at < now();
set local role service_role;
create temporary table admmail_claimed as select * from public.claim_admin_emails(100000);
reset role;

select is((select count(*)::int from public.admin_email_outbox x join public.admin_email_events e on e.id = x.event_id
            where e.dedupe_key = 'admmail-test:demo' and x.status = 'skipped' and x.last_error = 'demo or test company'),
  (select n from admmail_admins), 'the test company''s emails are skipped, with the reason');
select ok((select count(*) from admmail_claimed c where c.org_id = 'ad120000-0000-0000-0000-0000000000b1' and c.kind = 'rfq_published') > 0
          and not exists (select 1 from admmail_claimed c where c.org_id = 'ad120000-0000-0000-0000-0000000000d1'),
  'the real company''s are claimed for sending; the test company''s are not');
select is((select owner_email from admmail_claimed where org_id = (select id from admmail_new) limit 1),
  'admmail-newco@new-label.com', 'a new company''s email names who signed up');

-- A sender that died mid-send: the row is tried again until its fifth try,
-- then given up, never claimed forever.
create temporary table admmail_stuck as
  select x.id from public.admin_email_outbox x join public.admin_email_events e on e.id = x.event_id
   where e.dedupe_key = 'admmail-test:real' order by x.id limit 2;
update public.admin_email_outbox set status = 'sending', claimed_at = now() - interval '20 minutes', attempts = 5
 where id = (select min(id::text)::uuid from admmail_stuck);
update public.admin_email_outbox set status = 'sending', claimed_at = now() - interval '20 minutes', attempts = 2
 where id = (select max(id::text)::uuid from admmail_stuck);
set local role service_role;
create temporary table admmail_reclaimed as select * from public.claim_admin_emails(100000);
reset role;
select is((select status from public.admin_email_outbox where id = (select min(id::text)::uuid from admmail_stuck)),
  'failed', 'a row stuck sending on its fifth try is given up');
select ok(exists (select 1 from admmail_reclaimed where id = (select max(id::text)::uuid from admmail_stuck))
          and not exists (select 1 from admmail_reclaimed where id = (select min(id::text)::uuid from admmail_stuck)),
  'one stuck on its second try is claimed again; the given-up one is not');

-- The email is never worth the action: a queue that refuses still lets the
-- company be created.
alter table public.admin_email_events add constraint admmail_refuse_all check (false) not valid;
set local request.jwt.claims = '{"sub":"ad110000-0000-0000-0000-000000000007","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.create_org('Admmail Broken Queue', 'factory')$$, 'create_org succeeds while the staff queue refuses');
reset role;
select is((select count(*)::int from public.orgs where name = 'Admmail Broken Queue'), 1, 'the company is created');
select is((select count(*)::int from public.admin_email_events e join public.orgs o on o.id = e.org_id where o.name = 'Admmail Broken Queue'),
  0, 'and no staff event');
alter table public.admin_email_events drop constraint admmail_refuse_all;

select * from finish();
rollback;
