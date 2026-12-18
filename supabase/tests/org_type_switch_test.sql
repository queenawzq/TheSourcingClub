-- Staff switch a company between brand and factory before approval
-- (20261129100100). Fixtures prefixed pgtap-ts-; every count filters on ids.
begin;
create extension if not exists pgtap with schema extensions;
select plan(43);

insert into auth.users (id, email) values
  ('c2911291-0000-0000-0000-000000000001', 'pgtap-ts-admin@example.com'),
  ('c2911291-0000-0000-0000-000000000002', 'pgtap-ts-owner@example.com'),
  ('c2911291-0000-0000-0000-000000000003', 'pgtap-ts-other@example.com');
insert into public.platform_admins (user_id) values ('c2911291-0000-0000-0000-000000000001');
insert into public.orgs (id, type, name, slug, is_demo) values
  ('d2911291-0000-0000-0000-0000000000f1', 'factory', 'TS Mill', 'pgtap-ts-mill', false),
  ('d2911291-0000-0000-0000-0000000000f2', 'factory', 'TS Approved Mill', 'pgtap-ts-approved', false),
  ('d2911291-0000-0000-0000-0000000000f3', 'factory', 'TS Busy Mill', 'pgtap-ts-busy', false),
  ('d2911291-0000-0000-0000-0000000000f4', 'factory', 'TS Verified Mill', 'pgtap-ts-verified', false),
  ('d2911291-0000-0000-0000-0000000000f5', 'factory', 'TS Credited Mill', 'pgtap-ts-credited', false),
  ('d2911291-0000-0000-0000-0000000000f6', 'factory', 'TS Reopened Mill', 'pgtap-ts-reopened', false),
  ('d2911291-0000-0000-0000-0000000000f7', 'factory', 'TS Quoting Mill', 'pgtap-ts-quoting', false),
  ('d2911291-0000-0000-0000-0000000000f8', 'factory', 'TS Decided Mill', 'pgtap-ts-decided', false),
  ('d2911291-0000-0000-0000-0000000000b3', 'brand', 'TS Plain Brand', 'pgtap-ts-plainbrand', false),
  ('d2911291-0000-0000-0000-0000000000b1', 'brand', 'TS Brand', 'pgtap-ts-brand', false),
  ('d2911291-0000-0000-0000-0000000000b2', 'brand', 'TS Busy Brand', 'pgtap-ts-busybrand', false);
insert into public.org_members (org_id, user_id, role) values
  ('d2911291-0000-0000-0000-0000000000f1', 'c2911291-0000-0000-0000-000000000002', 'owner'),
  ('d2911291-0000-0000-0000-0000000000b1', 'c2911291-0000-0000-0000-000000000003', 'owner');
insert into public.factory_profiles (org_id, legal_name, location, country_code, intro, moq, onboarding_completed_at, published_at) values
  ('d2911291-0000-0000-0000-0000000000f1', 'TS Mill Lda', 'Barcelos, Portugal', 'PT', 'We sew shirts', 300, now(), now()),
  ('d2911291-0000-0000-0000-0000000000f2', 'TS Approved', 'Porto', 'PT', null, null, null, null),
  ('d2911291-0000-0000-0000-0000000000f3', 'TS Busy', 'Porto', 'PT', null, null, null, null),
  ('d2911291-0000-0000-0000-0000000000f5', 'TS Credited', 'Porto', 'PT', null, null, null, null),
  ('d2911291-0000-0000-0000-0000000000f6', 'TS Reopened', 'Porto', 'PT', null, null, null, null),
  ('d2911291-0000-0000-0000-0000000000f7', 'TS Quoting', 'Porto', 'PT', null, null, null, null);
insert into public.factory_profiles (org_id, legal_name, location, country_code, verification_status) values
  ('d2911291-0000-0000-0000-0000000000f4', 'TS Verified', 'Porto', 'PT', 'verified');
insert into public.credit_ledger (org_id, delta, reason) values ('d2911291-0000-0000-0000-0000000000f5', 500, 'onboarding_grant');
insert into public.org_review_changes (org_id, kind, details) values ('d2911291-0000-0000-0000-0000000000f8', 'decision', '{"state":"approved"}');
insert into public.verification_reopenings (org_id, field, old_value, new_value) values ('d2911291-0000-0000-0000-0000000000f6', 'legal_name', 'a', 'b');
insert into public.brand_profiles (org_id, legal_name, hq_location, intro) values
  ('d2911291-0000-0000-0000-0000000000b3', 'TS Plain Brand Inc', 'Lisbon', null),
  ('d2911291-0000-0000-0000-0000000000b1', 'TS Brand Inc', 'Lisbon', 'Basics'),
  ('d2911291-0000-0000-0000-0000000000b2', 'TS Busy Brand', 'Lisbon', null);
set local tsc.skip_registry_guard = 'on';
insert into public.org_reviews (org_id, state) values ('d2911291-0000-0000-0000-0000000000f2', 'approved'),
  ('d2911291-0000-0000-0000-0000000000f1', 'needs_information');
insert into public.documents (org_id, kind, bucket, storage_path, file_name, mime_type) values
  ('d2911291-0000-0000-0000-0000000000f1', 'business_registration', 'org-private', 'd2911291/reg.pdf', 'reg.pdf', 'application/pdf');
insert into public.factory_capacity (org_id, input_mode, monthly_units) values ('d2911291-0000-0000-0000-0000000000f1', 'units', 5000);
insert into public.rfqs (id, brand_org_id, title, status) values
  ('e2911291-0000-0000-0000-000000000001', 'd2911291-0000-0000-0000-0000000000b2', 'TS rfq', 'draft');
insert into public.rfq_invitations (rfq_id, factory_org_id) values
  ('e2911291-0000-0000-0000-000000000001', 'd2911291-0000-0000-0000-0000000000f3');
insert into public.quotes (rfq_id, factory_org_id) values ('e2911291-0000-0000-0000-000000000001', 'd2911291-0000-0000-0000-0000000000f7');

-- Negatives first ---------------------------------------------------------------
set local request.jwt.claims = '{"sub":"c2911291-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f1', 'brand')$$,
  '42501', null, 'the company''s own owner cannot switch its type');
select throws_ok($$update public.orgs set type = 'brand' where id = 'd2911291-0000-0000-0000-0000000000f1'$$,
  '42501', null, 'nor write orgs directly (20261127100000 still holds)');
select is((select count(*)::int from public.org_type_changes), 0, 'nobody but staff reads the audit rows');
reset role;
set local request.jwt.claims = '{"sub":"c2911291-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000b1', 'factory')$$,
  '42501', null, 'a brand owner cannot switch its type either');
reset role;

set local request.jwt.claims = '{"sub":"c2911291-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f2', 'brand')$$,
  '%after approval%', 'refused after approval');
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f1', 'factory')$$,
  '%already a factory%', 'refused when it is already that type');
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000b2', 'factory')$$,
  '%requests, quotes or orders%', 'a brand with a request is refused');
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f3', 'brand')$$,
  '%requests, quotes or orders%', 'a factory invited to quote is refused');
select throws_ok($$select public.admin_set_org_type('d2911291-0000-0000-0000-00000000dead', 'brand')$$,
  'P0002', null, 'an unknown company is refused');
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f4', 'brand')$$,
  '%after approval%', 'a company verified with no approved review row is refused');
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f5', 'brand')$$,
  '%after approval%', 'a company that was given the onboarding credits is refused');
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f6', 'brand')$$,
  '%after approval%', 'a company whose verification was reopened is refused');
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f8', 'brand')$$,
  '%after approval%', 'a company with a recorded approval decision (no notice, no review row) is refused');
select throws_like($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f7', 'brand')$$,
  '%requests, quotes or orders%', 'a factory with a quote is refused');
reset role;
select is((select type::text from public.orgs where id = 'd2911291-0000-0000-0000-0000000000f2'), 'factory', 'the refused company is unchanged');
select is((select count(*)::int from public.orgs where id in ('d2911291-0000-0000-0000-0000000000f4','d2911291-0000-0000-0000-0000000000f5','d2911291-0000-0000-0000-0000000000f6','d2911291-0000-0000-0000-0000000000f7') and type = 'factory'), 4, 'and so are the other refused companies');
-- The wrong type of company cannot start a request, invitation or quote
select throws_like($$insert into public.rfqs (brand_org_id, title) values ('d2911291-0000-0000-0000-0000000000f1', 'x')$$,
  '%not a brand%', 'a factory cannot make a request');
select throws_like($$insert into public.rfq_invitations (rfq_id, factory_org_id) values ('e2911291-0000-0000-0000-000000000001', 'd2911291-0000-0000-0000-0000000000b1')$$,
  '%not a factory%', 'a brand cannot be invited to quote');
select throws_like($$insert into public.quotes (rfq_id, factory_org_id) values ('e2911291-0000-0000-0000-000000000001', 'd2911291-0000-0000-0000-0000000000b1')$$,
  '%not a factory%', 'a brand cannot quote');
select throws_like($$insert into public.production_orders (rfq_id, quote_id, brand_org_id, factory_org_id, unit_price_cents, production_quantity, bulk_subtotal_cents, sample_subtotal_cents, order_total_cents, deposit_pct, balance_pct)
  select 'e2911291-0000-0000-0000-000000000001', q.id, 'd2911291-0000-0000-0000-0000000000f1', 'd2911291-0000-0000-0000-0000000000b1', 100, 10, 1000, 0, 1000, 30, 70
    from public.quotes q where q.factory_org_id = 'd2911291-0000-0000-0000-0000000000f7'$$,
  '%not a brand%', 'a factory cannot be the brand of an order');
select throws_like($$insert into public.production_orders (rfq_id, quote_id, brand_org_id, factory_org_id, unit_price_cents, production_quantity, bulk_subtotal_cents, sample_subtotal_cents, order_total_cents, deposit_pct, balance_pct)
  select 'e2911291-0000-0000-0000-000000000001', q.id, 'd2911291-0000-0000-0000-0000000000b2', 'd2911291-0000-0000-0000-0000000000b1', 100, 10, 1000, 0, 1000, 30, 70
    from public.quotes q where q.factory_org_id = 'd2911291-0000-0000-0000-0000000000f7'$$,
  '%not a factory%', 'and a brand cannot be the factory of an order');
select is((select count(*)::int from public.org_type_changes where org_id::text like 'd2911291-%'), 0, 'refusals wrote no audit row');

-- A factory becomes a brand ---------------------------------------------------------
update public.onboarding_submission_email_outbox set status = 'failed' where org_id = 'd2911291-0000-0000-0000-0000000000f1';
select is((select count(*)::int from public.onboarding_submission_email_outbox where org_id = 'd2911291-0000-0000-0000-0000000000f1' and status = 'failed'), 1, 'a failed "profile submitted" email is waiting to be retried');
set local request.jwt.claims = '{"sub":"c2911291-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f1', 'brand')$$, 'staff switch an unapproved factory to brand');
select throws_like($$select public.admin_review_decision_with_tier('d2911291-0000-0000-0000-0000000000f1', 'approved', null, null, null, 'factory')$$,
  '%type changed%', 'approval from a page that still shows factory is refused');
select throws_like($$select public.admin_review_decision('d2911291-0000-0000-0000-0000000000f1', 'declined', 'x', null, 'factory')$$,
  '%type changed%', 'so is any decision from it');
select is((select count(*)::int from public.org_type_changes where org_id = 'd2911291-0000-0000-0000-0000000000f1' and from_type = 'factory' and to_type = 'brand'), 1, 'staff read the audit row');
reset role;
select is((select count(*)::int from public.org_reviews where org_id = 'd2911291-0000-0000-0000-0000000000f1' and state in ('approved', 'declined')), 0, 'the refused decisions left no review');
select is((select count(*)::int from public.onboarding_submission_email_outbox where org_id = 'd2911291-0000-0000-0000-0000000000f1' and status <> 'sent'), 0, 'no unsent "profile submitted" email is left, whatever its state');
set local request.jwt.claims = '{"sub":"c2911291-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select is((select count(*)::int from public.org_type_changes), 0, 'after a switch, a company member still reads no audit rows');
reset role;
select is((select type::text from public.orgs where id = 'd2911291-0000-0000-0000-0000000000f1'), 'brand', 'the type is brand');
select is((select count(*)::int from public.factory_profiles where org_id = 'd2911291-0000-0000-0000-0000000000f1'), 0, 'the factory profile is gone');
select is((select count(*)::int from public.factory_capacity where org_id = 'd2911291-0000-0000-0000-0000000000f1'), 0, 'its capacity is gone');
select is((select legal_name || '/' || hq_location || '/' || intro from public.brand_profiles where org_id = 'd2911291-0000-0000-0000-0000000000f1'),
  'TS Mill Lda/Barcelos, Portugal/We sew shirts', 'answers both sides have travelled');
select is((select onboarding_completed_at is null from public.brand_profiles where org_id = 'd2911291-0000-0000-0000-0000000000f1'), true, 'the brand side starts unfinished');
select is((select count(*)::int from public.org_reviews where org_id = 'd2911291-0000-0000-0000-0000000000f1'), 0, 'the old review request is gone');
select is((select prior_review_state::text from public.org_type_changes where org_id = 'd2911291-0000-0000-0000-0000000000f1'), 'needs_information', 'the audit row keeps it');
select is((select count(*)::int from public.documents where org_id = 'd2911291-0000-0000-0000-0000000000f1') + (select count(*)::int from public.org_members where org_id = 'd2911291-0000-0000-0000-0000000000f1'),
  2, 'its registration file and its people are kept');

-- And back ---------------------------------------------------------------------------
set local request.jwt.claims = '{"sub":"c2911291-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000f1', 'factory')$$, 'and back to factory');
reset role;
select is((select count(*)::int from public.brand_profiles where org_id = 'd2911291-0000-0000-0000-0000000000f1'), 0, 'the brand profile is gone');

-- A switched company stays in the queue (under "Signup not finished"), listed as its new type
set local request.jwt.claims = '{"sub":"c2911291-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is((select q.org_type::text || '/' || q.signup_finished::text from public.admin_verification_queue_all() q where q.org_id = 'd2911291-0000-0000-0000-0000000000b3'), 'brand/false', 'a brand with no document and no finished signup is listed, as not finished');
select lives_ok($$select public.admin_set_org_type('d2911291-0000-0000-0000-0000000000b3', 'factory')$$, 'staff switch it to factory');
select is((select q.org_type::text || '/' || q.signup_finished::text from public.admin_verification_queue_all() q where q.org_id = 'd2911291-0000-0000-0000-0000000000b3'), 'factory/false', 'and it is listed, as a factory whose signup is not finished');
reset role;

select * from finish();
rollback;
