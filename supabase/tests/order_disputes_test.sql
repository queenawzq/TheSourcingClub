-- Order disputes (20261129300000): a case per order, only the disputed money held.
--
-- Fixtures: slugs pgtap-dsp-*, ids d5xx....; every count is scoped to them.
--   Brand B (01 owner, 02 member without Approve samples), Factory F (03 owner,
--   04 member with RFQ flow, 07 member without RFQ flow), Brand X (05, a
--   stranger), 06 staff.
--   O1: S1 paid step funded, not approved (P1); S2 deposit funded and approved,
--       in the balance (P2).
--   O2: S4 deposit funded and approved, in the balance (P4).
--   O3: S5 paid step funded, not approved (P5), for the old step "Dispute".
begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

set local session_replication_role = replica;

insert into auth.users (id, email)
select ('d5a00000-0000-0000-0000-0000000000' || k)::uuid, 'pgtap-dsp-' || k || '@example.com'
  from unnest(array['01','02','03','04','05','06','07']) k;
insert into public.platform_admins (user_id, note) values ('d5a00000-0000-0000-0000-000000000006', 'pgtap-dsp');
insert into public.orgs (id, type, name, slug) values
  ('d5b00000-0000-0000-0000-00000000000b', 'brand', 'DSP Brand', 'pgtap-dsp-brand'),
  ('d5b00000-0000-0000-0000-00000000000f', 'factory', 'DSP Factory', 'pgtap-dsp-factory'),
  ('d5b00000-0000-0000-0000-00000000000c', 'brand', 'DSP Stranger', 'pgtap-dsp-stranger');
insert into public.org_members (org_id, user_id, role, permissions) values
  ('d5b00000-0000-0000-0000-00000000000b', 'd5a00000-0000-0000-0000-000000000001', 'owner', '{}'),
  ('d5b00000-0000-0000-0000-00000000000b', 'd5a00000-0000-0000-0000-000000000002', 'member', '{rfqFlow}'),
  ('d5b00000-0000-0000-0000-00000000000f', 'd5a00000-0000-0000-0000-000000000003', 'owner', '{}'),
  ('d5b00000-0000-0000-0000-00000000000f', 'd5a00000-0000-0000-0000-000000000004', 'member', '{rfqFlow}'),
  ('d5b00000-0000-0000-0000-00000000000f', 'd5a00000-0000-0000-0000-000000000007', 'member', '{addUpdate}'),
  ('d5b00000-0000-0000-0000-00000000000c', 'd5a00000-0000-0000-0000-000000000005', 'owner', '{}');
insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total)
select ('d5c00000-0000-0000-0000-00000000000' || n)::uuid, 'd5b00000-0000-0000-0000-00000000000b', 'DSP request ' || n, 'awarded', 'invited_only', 100
  from generate_series(1, 3) n;
insert into public.quotes (id, rfq_id, factory_org_id, status, unit_price_cents, production_quantity, submitted_at)
select ('d5c10000-0000-0000-0000-00000000000' || n)::uuid, ('d5c00000-0000-0000-0000-00000000000' || n)::uuid,
       'd5b00000-0000-0000-0000-00000000000f', 'accepted', 100, 1, now() from generate_series(1, 3) n;
insert into public.production_orders
  (id, rfq_id, quote_id, brand_org_id, factory_org_id, unit_price_cents, status, schedule_brand_agreed_at, schedule_brand_agreed_by,
   production_quantity, bulk_subtotal_cents, sample_subtotal_cents, order_total_cents, deposit_pct, balance_pct, order_number)
select ('d5d00000-0000-0000-0000-00000000000' || n)::uuid, ('d5c00000-0000-0000-0000-00000000000' || n)::uuid,
       ('d5c10000-0000-0000-0000-00000000000' || n)::uuid, 'd5b00000-0000-0000-0000-00000000000b',
       'd5b00000-0000-0000-0000-00000000000f', 100000, 'active', now() - interval '60 days',
       'd5a00000-0000-0000-0000-000000000001', 1, 100000, 0, 100000, 50, 50, 'DSP-ORD-' || n
  from generate_series(1, 3) n;
insert into public.order_milestones (id, order_id, kind, title, amount_cents, state, sort, completed_at) values
  ('d5e00001-0000-0000-0000-000000000001', 'd5d00000-0000-0000-0000-000000000001', 'approval_and_payment', 'DSP bulk production', 10000, 'active', 20, null),
  ('d5e00002-0000-0000-0000-000000000001', 'd5d00000-0000-0000-0000-000000000001', 'payment_only', 'DSP deposit', 20000, 'complete', 10, now() - interval '9 days'),
  ('d5e00003-0000-0000-0000-000000000001', 'd5d00000-0000-0000-0000-000000000001', 'approval_only', 'DSP QC photos', null, 'pending', 30, null),
  ('d5e00004-0000-0000-0000-000000000002', 'd5d00000-0000-0000-0000-000000000002', 'payment_only', 'DSP deposit two', 30000, 'complete', 10, now() - interval '9 days'),
  ('d5e00005-0000-0000-0000-000000000003', 'd5d00000-0000-0000-0000-000000000003', 'approval_and_payment', 'DSP fit sample', 5000, 'active', 10, null);
insert into public.order_payments
  (id, order_id, milestone_id, amount_cents, charged_cents, currency, state, confirmed_at, release_requested_at,
   stripe_payment_intent_id, stripe_charge_id, funds_available_at) values
  ('d5f00001-0000-0000-0000-000000000001', 'd5d00000-0000-0000-0000-000000000001', 'd5e00001-0000-0000-0000-000000000001', 10000, 10700, 'USD', 'confirmed',
   now() - interval '20 days', null, 'pi_pgtap_dsp_1', 'ch_pgtap_dsp_1', now() - interval '15 days'),
  ('d5f00002-0000-0000-0000-000000000001', 'd5d00000-0000-0000-0000-000000000001', 'd5e00002-0000-0000-0000-000000000001', 20000, 21400, 'USD', 'confirmed',
   now() - interval '20 days', now() - interval '9 days', 'pi_pgtap_dsp_2', 'ch_pgtap_dsp_2', now() - interval '15 days'),
  ('d5f00004-0000-0000-0000-000000000002', 'd5d00000-0000-0000-0000-000000000002', 'd5e00004-0000-0000-0000-000000000002', 30000, 32100, 'USD', 'confirmed',
   now() - interval '20 days', now() - interval '9 days', 'pi_pgtap_dsp_4', 'ch_pgtap_dsp_4', now() - interval '15 days'),
  ('d5f00005-0000-0000-0000-000000000003', 'd5d00000-0000-0000-0000-000000000003', 'd5e00005-0000-0000-0000-000000000003', 5000, 5350, 'USD', 'confirmed',
   now() - interval '20 days', null, 'pi_pgtap_dsp_5', 'ch_pgtap_dsp_5', now() - interval '15 days');
-- A file the brand uploaded as evidence for O1, and one of the stranger's.
insert into public.documents (id, org_id, kind, bucket, storage_path, file_name, mime_type, size_bytes) values
  ('d5900000-0000-0000-0000-000000000001', 'd5b00000-0000-0000-0000-00000000000b', 'milestone_update', 'org-private',
   'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/a-collar.jpg', 'collar.jpg', 'image/jpeg', 10),
  ('d5900000-0000-0000-0000-000000000002', 'd5b00000-0000-0000-0000-00000000000b', 'milestone_update', 'org-private',
   'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/b-sample.pdf', 'sample.pdf', 'application/pdf', 10);
-- What storage recorded for each upload (dispute_attach reads it, not the row).
insert into storage.objects (bucket_id, name, metadata) values
  ('org-private', 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/a-collar.jpg', '{"mimetype":"image/jpeg","size":10}'),
  ('org-private', 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/b-sample.pdf', '{"mimetype":"application/pdf","size":10}');
set local session_replication_role = origin;

create function pg_temp.act_as(who text) returns void language sql as $f$
  select set_config('request.jwt.claims',
    json_build_object('sub', 'd5a00000-0000-0000-0000-' || lpad(who, 12, '0'), 'role', 'authenticated')::text, true);
$f$;
grant execute on function pg_temp.act_as(text) to authenticated;
create function pg_temp.o(n int) returns uuid language sql immutable as $f$
  select ('d5d00000-0000-0000-0000-00000000000' || n)::uuid; $f$;
create function pg_temp.pay(n int) returns public.order_payments language sql as $f$
  select * from public.order_payments where id = case n
    when 1 then 'd5f00001-0000-0000-0000-000000000001'::uuid when 2 then 'd5f00002-0000-0000-0000-000000000001'::uuid
    when 4 then 'd5f00004-0000-0000-0000-000000000002'::uuid else 'd5f00005-0000-0000-0000-000000000003'::uuid end; $f$;
grant execute on function pg_temp.o(int), pg_temp.pay(int) to authenticated;
create function pg_temp.case_of(n int) returns public.order_disputes language sql as $f$
  select * from public.order_disputes where order_id = pg_temp.o(n) order by created_at desc limit 1; $f$;
create function pg_temp.pending_proposal(n int) returns uuid language sql as $f$
  select p.id from public.order_dispute_proposals p join public.order_disputes d on d.id = p.dispute_id
   where d.order_id = pg_temp.o(n) and p.status = 'pending'; $f$;
grant execute on function pg_temp.case_of(int), pg_temp.pending_proposal(int) to authenticated;

\set B '''d5b00000-0000-0000-0000-00000000000b'''
\set F '''d5b00000-0000-0000-0000-00000000000f'''
\set X '''d5b00000-0000-0000-0000-00000000000c'''

-- ===========================================================================
-- Negatives first
-- ===========================================================================

-- Signed out: no grant at all.
set local role anon;
select throws_ok($$ select count(*) from public.order_disputes $$, '42501', null, 'anon cannot read cases');
select throws_ok($$ select public.open_order_dispute(pg_temp.o(1), 'd5b00000-0000-0000-0000-00000000000b', null, 'Other', 'x', 'Other') $$,
  '42501', null, 'anon cannot open a case');
reset role;

-- A stranger cannot open one on someone else's order, even naming a party.
select pg_temp.act_as('05');
set local role authenticated;
select throws_ok(format($$ select public.open_order_dispute(%L, %L, null, 'Other', 'Not mine', 'Other') $$, pg_temp.o(1), :X::uuid),
  '42501', null, 'a stranger cannot open a case on another order');
select throws_ok(format($$ select public.open_order_dispute(%L, %L, null, 'Other', 'Not mine', 'Other') $$, pg_temp.o(1), :B::uuid),
  '42501', null, 'a stranger cannot act for a company it is not in');
reset role;

-- The brand cannot act for the factory, and cannot write the tables directly.
select pg_temp.act_as('01');
set local role authenticated;
select throws_ok(format($$ select public.open_order_dispute(%L, %L, null, 'Other', 'As them', 'Other') $$, pg_temp.o(1), :F::uuid),
  '42501', null, 'a brand member cannot open as the factory');
select throws_ok(format($$ insert into public.order_disputes (order_id, opened_by_org_id, reason, details, desired)
                          values (%L, %L, 'Other', 'direct', 'Other') $$, pg_temp.o(1), :B::uuid),
  '42501', null, 'no direct insert into order_disputes');
select throws_ok(format($$ insert into public.order_dispute_events (dispute_id, kind) values (gen_random_uuid(), 'opened') $$),
  '42501', null, 'no direct insert into order_dispute_events');
select throws_ok($$ select public.open_order_dispute(pg_temp.o(1), 'd5b00000-0000-0000-0000-00000000000b', null, 'Other', '   ', 'Other') $$,
  '22023', 'Describe what happened.', 'a case needs details');
select throws_ok($$ select public.open_order_dispute(pg_temp.o(1), 'd5b00000-0000-0000-0000-00000000000b', null, 'Other', 'Too much', 'Other', 999999999) $$,
  '22023', null, 'the amount in question is capped at the order total');
select throws_ok($$ select public.admin_dispute_queue() $$, '42501', null, 'a company member cannot read the staff queue');
reset role;

-- ===========================================================================
-- Opening: the brand, on step S1 of O1, with evidence
-- ===========================================================================
select ok(public.payment_claimable(pg_temp.pay(2)), 'before any case: O1''s approved deposit is withdrawable');
select ok(public.payment_claimable(pg_temp.pay(4)), 'before any case: O2''s approved deposit is withdrawable');

select pg_temp.act_as('01');
set local role authenticated;
select lives_ok($$ select public.open_order_dispute(pg_temp.o(1), 'd5b00000-0000-0000-0000-00000000000b',
  'd5e00001-0000-0000-0000-000000000001', 'Quality or workmanship', 'Collar stitching is uneven on the bulk batch.',
  'Partial refund', 5000, array['d5900000-0000-0000-0000-000000000001'::uuid]) $$, 'the brand opens a case on a step');
select is((pg_temp.case_of(1)).status, 'awaiting_response', 'the case waits for the factory');
select is((pg_temp.case_of(1)).pending_org_ids, array[:F::uuid], 'the factory is the one to respond');
select is((pg_temp.case_of(1)).response_due_on, public.dispute_business_days_after(current_date, 2), 'reply by: two business days');
select matches((pg_temp.case_of(1)).case_number, '^DSP-[0-9]{5}$', 'a DSP case number');
select throws_ok($$ select public.open_order_dispute(pg_temp.o(1), 'd5b00000-0000-0000-0000-00000000000b', null, 'Other', 'Again', 'Other') $$,
  '22023', 'A dispute is already open on this order.', 'one open case per order');
select throws_ok($$ update public.order_disputes set status = 'resolved' where order_id = pg_temp.o(1) $$,
  '42501', null, 'no direct update of a case');
select throws_ok($$ update public.documents set dispute_event_id = null where id = 'd5900000-0000-0000-0000-000000000001' $$,
  '42501', null, 'a file cannot be moved off a case directly');
select throws_ok($$ update public.documents set dispute_event_id = (select id from public.order_dispute_events limit 1)
                     where id = 'd5900000-0000-0000-0000-000000000002' $$,
  '42501', null, 'a file cannot be put on a case directly');
reset role;

select is((select count(*)::int from public.milestone_updates where milestone_id = 'd5e00001-0000-0000-0000-000000000001' and kind = 'dispute'),
  1, 'the step keeps its dispute update');
select is((select count(*)::int from public.documents d join public.order_dispute_events e on e.id = d.dispute_event_id
            where e.dispute_id = (pg_temp.case_of(1)).id), 1, 'the evidence is on the opening event');
-- (The order number reads with its project name, as every notification does.)
select is((select title || ' | ' || body from public.notifications where org_id = :F::uuid and kind = 'dispute_opened'),
  format('DSP Brand opened a dispute on DSP request 1 (DSP-ORD-1) | Quality or workmanship · Respond by %s',
         to_char(public.dispute_business_days_after(current_date, 2), 'Mon FMDD')), 'the factory is told, in the short line');

-- Who reads it.
select pg_temp.act_as('05');
set local role authenticated;
select is((select count(*)::int from public.order_disputes where order_id = pg_temp.o(1)), 0, 'a stranger cannot read the case');
select is((select count(*)::int from public.documents where id = 'd5900000-0000-0000-0000-000000000001'), 0, 'a stranger cannot read the evidence');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/a-collar.jpg'), 0, 'a stranger cannot read the evidence file, even knowing its path');
select is((select count(*)::int from public.order_dispute_events where dispute_id = (select id from public.order_disputes where order_id = pg_temp.o(1) limit 1)), 0, 'a stranger reads none of the case history');
reset role;
select pg_temp.act_as('07');
set local role authenticated;
select is((select count(*)::int from public.order_disputes where order_id = pg_temp.o(1)), 1, 'any factory member reads the case');
select is((select count(*)::int from public.documents where id = 'd5900000-0000-0000-0000-000000000001'), 1, 'the factory reads the evidence');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/a-collar.jpg'), 1, 'the factory reads the evidence file');
select is((select count(*)::int from public.order_dispute_events e join public.documents d on d.dispute_event_id = e.id
            where d.id = 'd5900000-0000-0000-0000-000000000001'), 1, 'the factory reads the evidence through its case event (the screen''s embed)');
reset role;
select pg_temp.act_as('02');
set local role authenticated;
select is((select count(*)::int from public.documents where id = 'd5900000-0000-0000-0000-000000000001'), 1, 'any brand member reads the evidence its company sent');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/a-collar.jpg'), 1, 'and its file');
reset role;

-- Evidence is frozen once sent: no rename, repoint or delete, and its file stays.
select pg_temp.act_as('01');
set local role authenticated;
select throws_ok($$ update public.documents set file_name = 'other.jpg' where id = 'd5900000-0000-0000-0000-000000000001' $$,
  '42501', 'dispute evidence cannot be changed once it is sent', 'evidence cannot be renamed');
select throws_ok($$ update public.documents set storage_path = storage_path || '-x' where id = 'd5900000-0000-0000-0000-000000000001' $$,
  '42501', 'dispute evidence cannot be changed once it is sent', 'evidence cannot be repointed');
select throws_ok($$ delete from public.documents where id = 'd5900000-0000-0000-0000-000000000001' $$,
  '42501', 'dispute evidence cannot be changed once it is sent', 'evidence cannot be deleted');
update storage.objects set metadata = '{"mimetype":"image/jpeg","size":99}'
 where bucket_id = 'org-private' and name like 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/%';
reset role;
select is((select count(*)::int from public.documents where id = 'd5900000-0000-0000-0000-000000000001'), 1, 'the evidence row is still there');
select is((select metadata ->> 'size' from storage.objects where bucket_id = 'org-private'
            and name = 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/a-collar.jpg'),
  '10', 'the evidence file cannot be replaced');
select is((select metadata ->> 'size' from storage.objects where bucket_id = 'org-private'
            and name = 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/b-sample.pdf'),
  '99', 'a file not sent as evidence is still the company''s to change');
update storage.objects set metadata = '{"mimetype":"application/pdf","size":10}'
 where bucket_id = 'org-private' and name = 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000001/b-sample.pdf';
select ok((pg_temp.case_of(1)).refunded_at_open ? (pg_temp.pay(1)).id::text, 'the case keeps each payment''s refunded total at opening');

-- ===========================================================================
-- Money: only the disputed step
-- ===========================================================================
select ok(public.payment_case_held(pg_temp.pay(1)), 'the disputed step''s money is held');
select ok(not public.payment_case_held(pg_temp.pay(2)), 'the deposit on the same order is not held');
select ok(public.payment_claimable(pg_temp.pay(2)), 'the deposit on the same order is still withdrawable');
select ok(public.payment_claimable(pg_temp.pay(4)), 'another order is untouched');

select pg_temp.act_as('01');
set local role authenticated;
select throws_ok($$ select public.approve_milestone('d5e00001-0000-0000-0000-000000000001') $$,
  '22023', 'This step is on hold while the dispute is open.', 'the disputed step cannot be approved while open');
reset role;

-- The factory opens a whole-order case on O2: every payment with TSC on O2 is held, nothing else.
select pg_temp.act_as('04');
set local role authenticated;
select lives_ok($$ select public.open_order_dispute(pg_temp.o(2), 'd5b00000-0000-0000-0000-00000000000f', null,
  'Payment or release issue', 'The brand has not approved for three weeks.', 'Payment review') $$, 'the factory opens a whole-order case');
reset role;
select ok(not public.payment_claimable(pg_temp.pay(4)), 'a whole-order case holds that order''s money in the balance');
select ok(public.payment_claimable(pg_temp.pay(2)), 'and nothing on another order');
select throws_ok($$ select public.per_step_payout_check(pg_temp.pay(4), 'd5b00000-0000-0000-0000-00000000000f') $$,
  '22023', 'A dispute is open on this payment.', 'staff cannot pay a held step out');
select pg_temp.act_as('03');
set local role authenticated;
select is((public.factory_balance(:F::uuid) -> 'parts' ->> 'disputed_cents')::bigint, 30000::bigint,
  'the factory''s balance shows the held amount on hold');
reset role;
-- A withdrawal the factory asked for before the case opened waits too.
set local session_replication_role = replica;
insert into public.factory_withdrawals (id, org_id, provider, amount_cents, paid_to) values
  ('d5c00000-0000-0000-0000-0000000000a1', 'd5b00000-0000-0000-0000-00000000000f', 'paypal', 1000, 'dsp@example.com'),
  ('d5c00000-0000-0000-0000-0000000000a2', 'd5b00000-0000-0000-0000-00000000000f', 'paypal', 1000, 'dsp@example.com');
insert into public.payment_takes (payment_id, org_id, road, amount_cents, factory_withdrawal_id) values
  ((pg_temp.pay(4)).id, 'd5b00000-0000-0000-0000-00000000000f', 'pool', 1000, 'd5c00000-0000-0000-0000-0000000000a1'),
  ((pg_temp.pay(2)).id, 'd5b00000-0000-0000-0000-00000000000f', 'pool', 1000, 'd5c00000-0000-0000-0000-0000000000a2');
set local session_replication_role = origin;
select throws_ok($$ select public.check_withdrawal_can_go(w) from public.factory_withdrawals w where id = 'd5c00000-0000-0000-0000-0000000000a1' $$,
  '22023', 'A dispute is open on this payment.', 'staff cannot pay a waiting withdrawal of held money');
select lives_ok($$ select public.check_withdrawal_can_go(w) from public.factory_withdrawals w where id = 'd5c00000-0000-0000-0000-0000000000a2' $$,
  'a waiting withdrawal on another order can go');
select is((select public.withdrawal_blocker(w) from public.factory_withdrawals w where id = 'd5c00000-0000-0000-0000-0000000000a1'),
  'withdrawal_dispute_open', 'the waiting withdrawal of held money reads as on hold, not payable');
select ok(not (select public.withdrawal_covered(w) from public.factory_withdrawals w where id = 'd5c00000-0000-0000-0000-0000000000a1'),
  'and staff do not see it as covered');
select is((select public.withdrawal_on_hold_cents(w) from public.factory_withdrawals w where id = 'd5c00000-0000-0000-0000-0000000000a1'),
  1000::bigint, 'its held part is counted on hold');
select is((select public.withdrawal_blocker(w) from public.factory_withdrawals w where id = 'd5c00000-0000-0000-0000-0000000000a2'),
  null, 'the other withdrawal has no blocker');

-- A Stripe withdrawal claimed before the case opened: its retry is refused before any transfer.
set local session_replication_role = replica;
insert into public.stripe_withdrawals (id, org_id, stripe_account_id, request_key, request_id, amount_minor, currency) values
  ('d5c20000-0000-0000-0000-0000000000c1', 'd5b00000-0000-0000-0000-00000000000f', 'acct_pgtap_dsp', 'pgtap-dsp-key',
   'd5c20000-0000-0000-0000-0000000000c2', 1000, 'USD');
insert into public.payment_takes (id, payment_id, org_id, road, amount_cents, stripe_withdrawal_id) values
  ('d5c20000-0000-0000-0000-0000000000b1', (pg_temp.pay(4)).id, 'd5b00000-0000-0000-0000-00000000000f', 'stripe', 500, 'd5c20000-0000-0000-0000-0000000000c1'),
  ('d5c20000-0000-0000-0000-0000000000b2', (pg_temp.pay(2)).id, 'd5b00000-0000-0000-0000-00000000000f', 'stripe', 500, 'd5c20000-0000-0000-0000-0000000000c1');
set local session_replication_role = origin;
select ok(public.payment_held_by_case((pg_temp.pay(4)).id), 'the server sees the claimed step is held by a case');
select ok(not public.payment_held_by_case((pg_temp.pay(2)).id), 'and the other step is not');
select throws_ok($$ select public.mark_take_attempted('d5c20000-0000-0000-0000-0000000000b1') $$,
  '22023', 'A dispute is open on this payment.', 'a retried transfer of held money is refused');
select is((select attempted_at from public.payment_takes where id = 'd5c20000-0000-0000-0000-0000000000b1'), null,
  'so the part is never marked as sent to Stripe, and goes back');
select isnt((select public.mark_take_attempted('d5c20000-0000-0000-0000-0000000000b2')), null, 'a part of money not held is marked as usual');

-- A whole-order case holds approval of every step, approval-only included.
select ok((select public.milestone_case_blocks_approval(jsonb_populate_record(null::public.order_milestones,
             to_jsonb(m) || jsonb_build_object('order_id', pg_temp.o(2))))
             from public.order_milestones m where m.id = 'd5e00003-0000-0000-0000-000000000001'),
  'a whole-order case holds an approval-only step too');

-- ===========================================================================
-- Solutions on O1
-- ===========================================================================
select pg_temp.act_as('01');
set local role authenticated;
select throws_ok($$ select public.propose_dispute_solution((pg_temp.case_of(1)).id, 'd5b00000-0000-0000-0000-00000000000b', '', 'x') $$,
  '22023', 'Select a solution and describe the proposed actions.', 'a proposal needs a solution and actions');
select lives_ok($$ select public.propose_dispute_solution((pg_temp.case_of(1)).id, 'd5b00000-0000-0000-0000-00000000000b',
  'Partial refund', 'Refund $40 for the affected shirts.', 4000) $$, 'the brand proposes');
select is((pg_temp.case_of(1)).status, 'awaiting_solution_response', 'the case waits for an answer');
select is((pg_temp.case_of(1)).pending_org_ids, array[:F::uuid], 'proposing does not clear the factory''s pending response');
select throws_ok($$ select public.answer_dispute_solution(pg_temp.pending_proposal(1), 'd5b00000-0000-0000-0000-00000000000b', 'accepted') $$,
  '42501', 'Only the other party can respond to this proposal.', 'the proposer cannot accept its own proposal');
select throws_ok($$ select public.propose_dispute_solution((pg_temp.case_of(1)).id, 'd5b00000-0000-0000-0000-00000000000b',
  'Full refund', 'Again') $$, '22023', 'Wait for the other party to respond to your proposal.', 'only the addressee counters while pending');
reset role;

select pg_temp.act_as('07');
set local role authenticated;
select throws_ok($$ select public.answer_dispute_solution(pg_temp.pending_proposal(1), 'd5b00000-0000-0000-0000-00000000000f', 'accepted') $$,
  '42501', null, 'a factory member without RFQ flow cannot accept');
reset role;

select pg_temp.act_as('04');
set local role authenticated;
select lives_ok($$ select public.propose_dispute_solution((pg_temp.case_of(1)).id, 'd5b00000-0000-0000-0000-00000000000f',
  'Rework or replacement', 'We replace the collars before shipping.', null, current_date + 9) $$, 'the factory counters');
select is((select count(*)::int from public.order_dispute_proposals p where p.dispute_id = (pg_temp.case_of(1)).id and p.status = 'superseded'),
  1, 'the first proposal is superseded');
select is((pg_temp.case_of(1)).pending_org_ids, '{}'::uuid[], 'the factory''s counter answers its own pending response');
reset role;

select pg_temp.act_as('01');
set local role authenticated;
select throws_ok($$ select public.answer_dispute_solution(pg_temp.pending_proposal(1), 'd5b00000-0000-0000-0000-00000000000b', 'declined', ' ') $$,
  '22023', 'Explain why this solution does not work for you.', 'declining needs a reason');
select lives_ok($$ select public.answer_dispute_solution(pg_temp.pending_proposal(1), 'd5b00000-0000-0000-0000-00000000000b', 'declined',
  'Rework misses our launch.') $$, 'the brand declines');
select is((pg_temp.case_of(1)).status, 'ready_for_review', 'declined with nobody pending: ready for TSC review');
reset role;
select is((select title from public.notifications where org_id = :F::uuid and kind = 'dispute_solution_declined'),
  'DSP Brand declined the solution on DSP request 1 (DSP-ORD-1)', 'the factory is told of the decline');

select pg_temp.act_as('04');
set local role authenticated;
select lives_ok($$ select public.propose_dispute_solution((pg_temp.case_of(1)).id, 'd5b00000-0000-0000-0000-00000000000f',
  'Payment release', 'Release after the collars are replaced.') $$, 'the factory proposes a release');
reset role;
select pg_temp.act_as('02');
set local role authenticated;
select throws_ok($$ select public.answer_dispute_solution(pg_temp.pending_proposal(1), 'd5b00000-0000-0000-0000-00000000000b', 'accepted') $$,
  '42501', null, 'a brand member without Approve samples cannot accept');
reset role;
select pg_temp.act_as('01');
set local role authenticated;
select lives_ok($$ select public.answer_dispute_solution(pg_temp.pending_proposal(1), 'd5b00000-0000-0000-0000-00000000000b', 'accepted') $$,
  'the brand owner accepts');
select is((pg_temp.case_of(1)).status, 'awaiting_completion', 'agreed: awaiting completion');
select is((pg_temp.case_of(1)).resolution, 'Payment release', 'the agreement is the resolution');
reset role;
select is((select title from public.notifications where org_id = :B::uuid and kind = 'dispute_solution_proposed'
            and subject_id = pg_temp.o(1) order by created_at desc, title limit 1),
  'DSP Factory proposed a solution on DSP request 1 (DSP-ORD-1)', 'the brand is told the factory proposed a solution');
select is((select string_agg(title || ' | ' || body, ',') from public.notifications where org_id in (:B::uuid, :F::uuid)
            and kind = 'dispute_solution_accepted' and subject_id = pg_temp.o(1)),
  'DSP Brand accepted the solution on DSP request 1 (DSP-ORD-1) | Payment release',
  'only the other side is told who accepted, with the outcome');
select is((select count(*)::int from public.notifications where org_id = :B::uuid
            and kind = 'dispute_solution_accepted' and subject_id = pg_temp.o(1)), 0, 'the brand is not told of its own acceptance');
select pg_temp.act_as('01');
set local role authenticated;
select throws_ok($$ select public.propose_dispute_solution((pg_temp.case_of(1)).id, 'd5b00000-0000-0000-0000-00000000000b',
  'Full refund', 'Changed my mind') $$, '22023', 'This case already has an agreed solution.', 'no proposals after an agreement, said as an agreement');
-- Agreed: the brand approves as usual; the money stays held until resolved.
select lives_ok($$ select public.approve_milestone('d5e00001-0000-0000-0000-000000000001') $$,
  'after an agreement the brand approves the step');
reset role;
select ok((pg_temp.pay(1)).release_requested_at is not null, 'the step is approved');
select ok(not public.payment_claimable(pg_temp.pay(1)), 'its money stays held until the case is resolved');

-- Staff.
select pg_temp.act_as('01');
set local role authenticated;
select throws_ok($$ select public.admin_complete_dispute((pg_temp.case_of(1)).id, 'done') $$, '42501', null, 'a brand cannot resolve a case');
select throws_ok($$ select public.admin_record_dispute_resolution((pg_temp.case_of(2)).id, 'No action required', 'Twenty characters at least.') $$,
  '42501', null, 'a brand cannot record a resolution');
reset role;
select pg_temp.act_as('06');
set local role authenticated;
select is((select count(*)::int from public.admin_dispute_queue() q where q.order_number like 'DSP-ORD-%'), 2, 'staff see both cases in the queue');
select is((select string_agg(kind, ',' order by at) from public.admin_dispute_payment_actions((pg_temp.case_of(1)).id)),
  'released', 'payment handling lists the release recorded since the case opened');
select throws_ok($$ select public.admin_complete_dispute((pg_temp.case_of(1)).id, ' ') $$, '22023', null, 'completion needs a note');
select lives_ok($$ select public.admin_complete_dispute((pg_temp.case_of(1)).id, 'Collars replaced, photos checked.') $$, 'staff mark it resolved');
select is((pg_temp.case_of(1)).status, 'resolved', 'resolved');
select lives_ok($$ select public.admin_complete_dispute((pg_temp.case_of(1)).id, 'again') $$, 'pressing again changes nothing');
reset role;
select ok(public.payment_claimable(pg_temp.pay(1)), 'resolved: the step''s money is withdrawable');
-- A partial refund Stripe reports (it stamps refund_amount_at only) is listed too.
update public.order_payments set refunded_cents = 1000, refund_amount_at = now() where id = (pg_temp.pay(1)).id;
select pg_temp.act_as('06');
set local role authenticated;
select is((select string_agg(kind, ',' order by kind) from public.admin_dispute_payment_actions((pg_temp.case_of(1)).id)),
  'refund_recorded,released', 'payment handling lists a partial refund recorded since the case opened');
reset role;
select is((select count(*)::int from public.notifications where org_id in (:B::uuid, :F::uuid) and kind = 'dispute_resolved'
            and subject_id = pg_temp.o(1)), 2, 'both sides are told it is resolved');

select pg_temp.act_as('03');
set local role authenticated;
select throws_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(1)).id, 'd5b00000-0000-0000-0000-00000000000f',
  'Twenty characters or more here.') $$, '22023', 'This case is resolved.', 'no responses after resolved');
select throws_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(2)).id, 'd5b00000-0000-0000-0000-00000000000f', '   ') $$,
  '22023', 'Write your response.', 'an empty response is refused');
select throws_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(2)).id, 'd5b00000-0000-0000-0000-00000000000f', repeat('x', 4001)) $$,
  '22023', 'Keep your response under 4,000 characters.', 'a response over 4,000 characters names the response');
select lives_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(2)).id, 'd5b00000-0000-0000-0000-00000000000f', 'OK.') $$,
  'a short response is any length');
reset role;

-- ===========================================================================
-- O2: staff ask, then decide over a pending proposal
-- ===========================================================================
select pg_temp.act_as('06');
set local role authenticated;
select throws_ok($$ select public.admin_dispute_request_response((pg_temp.case_of(2)).id, 'both', 3, '  ') $$,
  '22023', 'Describe what you need.', 'a request cannot be empty');
select lives_ok($$ select public.admin_dispute_request_response((pg_temp.case_of(2)).id, 'both', 3, 'Please send the approval photos.') $$,
  'staff ask both sides');
select is(cardinality((pg_temp.case_of(2)).pending_org_ids), 2, 'both sides pending');
select is((pg_temp.case_of(2)).response_due_on, public.dispute_business_days_after(current_date, 3), 'reply by: three business days');
reset role;
select pg_temp.act_as('04');
set local role authenticated;
select lives_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(2)).id, 'd5b00000-0000-0000-0000-00000000000f',
  'Photos attached to the order last week.') $$, 'the factory replies');
select is((pg_temp.case_of(2)).pending_org_ids, array[:B::uuid], 'the brand is still pending');
select is((pg_temp.case_of(2)).status, 'awaiting_response', 'still awaiting the brand');
select lives_ok($$ select public.propose_dispute_solution((pg_temp.case_of(2)).id, 'd5b00000-0000-0000-0000-00000000000f',
  'Payment release', 'Approve the deposit.') $$, 'the factory proposes');
reset role;
select pg_temp.act_as('06');
set local role authenticated;
select throws_ok($$ select public.admin_record_dispute_resolution((pg_temp.case_of(2)).id, 'No action required', ' ') $$,
  '22023', 'Add the resolution details.', 'resolution details cannot be empty');
select lives_ok($$ select public.admin_record_dispute_resolution((pg_temp.case_of(2)).id, 'No action required',
  'The deposit was approved before the case; nothing to change.') $$, 'staff record a resolution');
select is((pg_temp.case_of(2)).status, 'awaiting_completion', 'awaiting completion');
select throws_ok($$ select public.admin_dispute_request_response((pg_temp.case_of(2)).id, 'both', 2, 'One more photo.') $$,
  '22023', 'This case already has a recorded resolution.', 'no request for a response once a resolution is recorded');
select is((pg_temp.case_of(2)).status, 'awaiting_completion', 'and the case stays awaiting completion');
reset role;
select is((select count(*)::int from public.notifications where org_id in (:B::uuid, :F::uuid) and kind = 'dispute_resolution_recorded'
            and subject_id = pg_temp.o(2) and title like 'Our team recorded a resolution on %DSP-ORD-2%' and body = 'No action required'),
  2, 'both sides are told our team recorded a resolution, with the outcome');
select is((select status from public.order_dispute_proposals p where p.dispute_id = (pg_temp.case_of(2)).id order by seq desc limit 1),
  'closed_by_tsc', 'the pending proposal is closed by TSC');
select pg_temp.act_as('01');
set local role authenticated;
select throws_ok(format($$ select public.answer_dispute_solution(%L, 'd5b00000-0000-0000-0000-00000000000b', 'accepted') $$,
  (select id from public.order_dispute_proposals p where p.dispute_id = (pg_temp.case_of(2)).id order by seq desc limit 1)),
  '22023', null, 'a closed proposal cannot be accepted');
reset role;
select ok(not public.payment_claimable(pg_temp.pay(4)), 'still held until resolved');

-- ===========================================================================
-- O3: the brand's existing step "Dispute" opens a case
-- ===========================================================================
select pg_temp.act_as('01');
set local role authenticated;
select lives_ok($$ select public.initiate_milestone_dispute('d5e00005-0000-0000-0000-000000000003', 'The fit sample is the wrong size.') $$,
  'the step Dispute still works');
reset role;
select is((pg_temp.case_of(3)).milestone_id, 'd5e00005-0000-0000-0000-000000000003'::uuid, 'it opened a case on that step');
select ok(public.payment_case_held(pg_temp.pay(5)), 'and holds that step''s money');
select pg_temp.act_as('04');
set local role authenticated;
select throws_ok($$ select public.initiate_milestone_dispute('d5e00005-0000-0000-0000-000000000003', 'Factory cannot use the brand path.') $$,
  '42501', null, 'the step Dispute stays the brand''s');
reset role;

-- A new case may be opened on O1 now that the last one is resolved.
select pg_temp.act_as('03');
set local role authenticated;
select lives_ok($$ select public.open_order_dispute(pg_temp.o(1), 'd5b00000-0000-0000-0000-00000000000f', null,
  'Delivery delay', 'Shipping documents are late.', 'Revised delivery date') $$, 'a new case after a resolved one');
reset role;

-- ===========================================================================
-- Files: videos are dispute evidence only; a message still refuses them
-- ===========================================================================
set local session_replication_role = replica;
insert into public.documents (id, org_id, kind, bucket, storage_path, file_name, mime_type, size_bytes) values
  ('d5900000-0000-0000-0000-000000000003', 'd5b00000-0000-0000-0000-00000000000b', 'message_attachment', 'org-private',
   'd5b00000-0000-0000-0000-00000000000b/message_attachment/d5d00000-0000-0000-0000-000000000001/c-clip.mp4', 'clip.mp4', 'video/mp4', 10),
  ('d5900000-0000-0000-0000-000000000004', 'd5b00000-0000-0000-0000-00000000000b', 'milestone_update', 'org-private',
   'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000003/d-clip.mov', 'clip.mov', 'video/quicktime', 10),
  ('d5900000-0000-0000-0000-000000000005', 'd5b00000-0000-0000-0000-00000000000b', 'milestone_update', 'org-private',
   'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000003/e-sheet.zip', 'sheet.zip', 'application/zip', 10),
  -- Says JPG, but storage holds a ZIP; and one never uploaded.
  ('d5900000-0000-0000-0000-000000000006', 'd5b00000-0000-0000-0000-00000000000b', 'milestone_update', 'org-private',
   'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000003/f-photo.jpg', 'photo.jpg', 'image/jpeg', 10),
  ('d5900000-0000-0000-0000-000000000007', 'd5b00000-0000-0000-0000-00000000000b', 'milestone_update', 'org-private',
   'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000003/g-missing.pdf', 'missing.pdf', 'application/pdf', 10),
  -- A message file whose row says PDF, while storage holds an MP4.
  ('d5900000-0000-0000-0000-000000000008', 'd5b00000-0000-0000-0000-00000000000b', 'message_attachment', 'org-private',
   'd5b00000-0000-0000-0000-00000000000b/message_attachment/d5d00000-0000-0000-0000-000000000001/h-clip.pdf', 'clip.pdf', 'application/pdf', 10);
insert into storage.objects (bucket_id, name, metadata) values
  ('org-private', 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000003/d-clip.mov', '{"mimetype":"video/quicktime","size":10}'),
  ('org-private', 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000003/e-sheet.zip', '{"mimetype":"application/zip","size":10}'),
  ('org-private', 'd5b00000-0000-0000-0000-00000000000b/milestone_update/d5d00000-0000-0000-0000-000000000003/f-photo.jpg', '{"mimetype":"application/zip","size":10}'),
  ('org-private', 'd5b00000-0000-0000-0000-00000000000b/message_attachment/d5d00000-0000-0000-0000-000000000001/h-clip.pdf', '{"mimetype":"video/mp4","size":10}');
set local session_replication_role = origin;
-- As the server (no signed-in user), so the message guard of its own is what refuses.
select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
select throws_ok($$ update public.documents set message_id = gen_random_uuid() where id = 'd5900000-0000-0000-0000-000000000003' $$,
  '22023', 'a message cannot carry this kind of file', 'a message refuses an MP4');
select throws_ok($$ insert into public.documents (org_id, kind, bucket, storage_path, file_name, mime_type, size_bytes, message_id)
  values ('d5b00000-0000-0000-0000-00000000000b', 'message_attachment', 'org-private', 'x/message_attachment/y/z.mov', 'z.mov', 'video/quicktime', 10, gen_random_uuid()) $$,
  '22023', 'a message cannot carry this kind of file', 'a message refuses a MOV');
select throws_ok($$ update public.documents set message_id = gen_random_uuid() where id = 'd5900000-0000-0000-0000-000000000008' $$,
  '22023', 'a message cannot carry this kind of file', 'a message refuses a video whose row says PDF');
select pg_temp.act_as('01');
set local role authenticated;
select lives_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(3)).id, 'd5b00000-0000-0000-0000-00000000000b',
  'A short clip of the fit on the model.', array['d5900000-0000-0000-0000-000000000004'::uuid]) $$, 'a MOV is accepted as dispute evidence');
select throws_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(3)).id, 'd5b00000-0000-0000-0000-00000000000b',
  'The measurements are in this archive.', array['d5900000-0000-0000-0000-000000000005'::uuid]) $$,
  '22023', 'Use PDF, JPG, PNG, WebP, MP4 or MOV files, up to 20 MB each.', 'evidence outside her list is refused');
select throws_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(3)).id, 'd5b00000-0000-0000-0000-00000000000b',
  'This photo shows the uneven collar.', array['d5900000-0000-0000-0000-000000000006'::uuid]) $$,
  '22023', 'Use PDF, JPG, PNG, WebP, MP4 or MOV files, up to 20 MB each.', 'evidence is judged by what storage holds, not the row');
select throws_ok($$ select public.respond_to_order_dispute((pg_temp.case_of(3)).id, 'd5b00000-0000-0000-0000-00000000000b',
  'The spec sheet is attached here.', array['d5900000-0000-0000-0000-000000000007'::uuid]) $$,
  '22023', 'That file has not finished uploading.', 'a file storage does not hold is refused');
reset role;

-- ===========================================================================
-- Emails: every dispute notice is under "Payment and approval requests"
-- ===========================================================================
select is(
  (select string_agg(k || '=' || coalesce(public.notification_email_category(k), 'none'), ',' order by k)
     from unnest(array['dispute_opened', 'dispute_response', 'dispute_solution_proposed', 'dispute_solution_accepted',
                       'dispute_solution_declined', 'dispute_response_requested', 'dispute_resolution_recorded',
                       'dispute_resolved']) k),
  'dispute_opened=payments,dispute_resolution_recorded=payments,dispute_resolved=payments,dispute_response=payments,'
  || 'dispute_response_requested=payments,dispute_solution_accepted=payments,dispute_solution_declined=payments,'
  || 'dispute_solution_proposed=payments', 'every dispute email follows the payments switch');
select is((select count(*)::int from public.notifications n
            where n.org_id in (:B::uuid, :F::uuid) and n.kind like 'dispute_%'
              and public.notification_email_category(n.kind) is distinct from 'payments'), 0,
  'no dispute notice written here goes without an email category');

select * from finish();
rollback;
