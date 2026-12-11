-- ============================================================================
-- Admin team: permissions, invitations, email switches (20261211100000/100100)
-- ----------------------------------------------------------------------------
-- Prefix `pgtap-admteam-`, ids `a7ea…`; every count is scoped to these
-- fixtures (other suites leave admins, invitations and staff emails behind).
--
-- Mostly negative: nobody outside the team reads or changes it; an admin
-- without a permission is refused every write in its area; nobody edits
-- their own permissions; an invitation works only with its token, before it
-- expires, unrevoked, for the address it was sent to. Then the email
-- switches and permissions decide who gets each staff email.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(136);

insert into auth.users (id, email) values
  ('a7ea0000-0000-0000-0000-000000000001', 'admteam-lead@tsc-staff.com'),
  ('a7ea0000-0000-0000-0000-000000000002', 'admteam-reviewer@tsc-staff.com'),
  ('a7ea0000-0000-0000-0000-000000000003', 'admteam-money@tsc-staff.com'),
  ('a7ea0000-0000-0000-0000-000000000004', 'admteam-nothing@tsc-staff.com'),
  ('a7ea0000-0000-0000-0000-000000000005', 'admteam-brand@acme-team.com'),
  ('a7ea0000-0000-0000-0000-000000000006', 'admteam-new@tsc-staff.com'),
  ('a7ea0000-0000-0000-0000-000000000007', 'admteam-other@tsc-staff.com'),
  ('a7ea0000-0000-0000-0000-000000000008', 'admteam-late@tsc-staff.com'),
  ('a7ea0000-0000-0000-0000-000000000009', 'admteam-later@tsc-staff.com');

-- A row inserted without permissions gets all three (the seed, the other suites).
insert into public.platform_admins (user_id) values ('a7ea0000-0000-0000-0000-000000000001');
insert into public.platform_admins (user_id, permissions) values
  ('a7ea0000-0000-0000-0000-000000000002', array['reviews']),
  ('a7ea0000-0000-0000-0000-000000000003', array['payments']),
  ('a7ea0000-0000-0000-0000-000000000004', '{}');

insert into public.orgs (id, type, name, slug) values
  ('a7ea1000-0000-0000-0000-0000000000b1', 'brand', 'Admteam Brand', 'pgtap-admteam-brand');
insert into public.org_members (org_id, user_id, role) values
  ('a7ea1000-0000-0000-0000-0000000000b1', 'a7ea0000-0000-0000-0000-000000000005', 'owner');

create temporary table admteam_tokens (label text primary key, token text, id uuid);
grant select, insert, update on admteam_tokens to public;

select is((select permissions from public.platform_admins where user_id = 'a7ea0000-0000-0000-0000-000000000001'),
  array['reviews', 'payments', 'admins'], 'an admin added without permissions gets all three');
select throws_ok($$insert into public.platform_admins (user_id, permissions) values ('a7ea0000-0000-0000-0000-000000000007', array['everything'])$$,
  '23514', null, 'an unknown permission cannot be stored');

-- ---------------------------------------------------------------------------
-- Nobody in a browser reads the tables
-- ---------------------------------------------------------------------------

set local role anon;
select throws_ok($$select count(*) from public.admin_invitations$$, '42501', null, 'anon cannot read invitations');
select throws_ok($$select count(*) from public.admin_email_preferences$$, '42501', null, 'anon cannot read email switches');
select throws_ok($$select count(*) from public.admin_team_events$$, '42501', null, 'anon cannot read the team record');
select throws_ok($$select public.admin_team()$$, '42501', null, 'anon cannot list the team');
reset role;

set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select count(*) from public.admin_invitations$$, '42501', null, 'even staff read invitations only through the functions');
select throws_ok($$select count(*) from public.admin_email_preferences$$, '42501', null, 'and email switches');
select throws_ok($$update public.platform_admins set permissions = '{}' where user_id = 'a7ea0000-0000-0000-0000-000000000002'$$,
  '42501', null, 'staff cannot write platform_admins directly');
select throws_ok($$select * from public.admin_invitation_preview('x')$$, '42501', null, 'the link preview is the server''s');
reset role;

select ok(not has_function_privilege('authenticated', p.oid, 'execute'), 'a signed-in account cannot run ' || p.proname)
  from pg_proc p
 where p.pronamespace = 'public'::regnamespace
   and p.proname in ('admin_wants_email', 'skip_unwanted_admin_emails', 'admin_invitation_preview', 'admin_invitation_token')
 order by p.proname;

-- ---------------------------------------------------------------------------
-- A company member is refused everything
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000005","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.admin_team()$$, '42501', null, 'a company member cannot list the admins');
select throws_ok($$select * from public.invite_admin('someone@acme-team.com', array['reviews'])$$, '42501', null, 'nor invite an admin');
select throws_ok($$select public.set_admin_permissions('a7ea0000-0000-0000-0000-000000000002', array['admins'])$$, '42501', null, 'nor change permissions');
select throws_ok($$select public.remove_admin('a7ea0000-0000-0000-0000-000000000002')$$, '42501', null, 'nor remove an admin');
select throws_ok($$select public.revoke_admin_invitation(gen_random_uuid())$$, '42501', null, 'nor withdraw an invitation');
select throws_ok($$select * from public.resend_admin_invitation(gen_random_uuid())$$, '42501', null, 'nor resend one');
select throws_ok($$select public.my_admin_email_preferences()$$, '42501', null, 'nor read admin email switches');
select throws_ok($$select public.set_admin_email_preference('money', false)$$, '42501', null, 'nor set one');
select throws_ok($$select public.require_admin_permission('reviews')$$, '42501', null, 'holds no admin permission');
select throws_ok($$select public.accept_admin_invitation('not-a-token')$$, 'P0002', null, 'a made-up token is refused');
reset role;

-- ---------------------------------------------------------------------------
-- Every admin write checks its area's permission, right after the staff check
-- ---------------------------------------------------------------------------

select ok(position('require_admin_permission(''' || x.area || ''')' in p.prosrc) > 0
          and position('require_admin_permission' in p.prosrc) > position('is_platform_admin()' in p.prosrc),
          p.proname || ' checks ' || x.area)
  from (values
    ('reviews', 'admin_review_decision'), ('reviews', 'admin_review_decision_with_tier'), ('reviews', 'review_document'),
    ('reviews', 'admin_adjust_credits'), ('reviews', 'admin_claim_review'), ('reviews', 'admin_save_registry_check'),
    ('reviews', 'admin_update_company_profile'), ('reviews', 'review_matching_evidence'),
    ('payments', 'confirm_payment_received'), ('payments', 'release_payment_to_factory'), ('payments', 'record_refund_outside_stripe'),
    ('payments', 'claim_withdrawal'), ('payments', 'decline_withdrawal'), ('payments', 'mark_withdrawal_paid_by_bank'),
    ('payments', 'claim_provider_payout'), ('payments', 'set_payout_provider'), ('payments', 'admin_record_dispute_resolution'),
    ('reviews', 'release_held_message'), ('reviews', 'reject_held_message')
  ) as x(area, fn)
  join pg_proc p on p.proname = x.fn and p.pronamespace = 'public'::regnamespace
 order by x.fn;

-- The reviewer (reviews only) is refused money and the team.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.confirm_payment_received(gen_random_uuid())$$, '42501',
  'You don''t have permission to manage payments. An admin who manages admins can add it.', 'a reviewer cannot confirm a payment, and is told why');
select throws_ok($$select public.release_payment_to_factory(gen_random_uuid())$$, '42501', null, 'nor release a payout');
select throws_ok($$select public.decline_withdrawal(gen_random_uuid(), 'no')$$, '42501', null, 'nor decline a withdrawal');
select throws_ok($$select public.set_payout_provider('paypal', 'china', true)$$, '42501', null, 'nor switch a payment provider');
select throws_ok($$select public.release_held_message(gen_random_uuid())$$, 'P0002', null,
  'held messages are guarded by reviews: a reviewer gets past the permission check');
select throws_ok($$select * from public.invite_admin('someone@tsc-staff.com', array['reviews'])$$, '42501',
  'You don''t have permission to manage admins. An admin who manages admins can add it.', 'nor invite an admin');
select throws_ok($$select public.set_admin_permissions('a7ea0000-0000-0000-0000-000000000003', array['payments', 'reviews'])$$, '42501', null, 'nor change another admin''s permissions');
select lives_ok($$select public.require_admin_permission('reviews')$$, 'a reviewer holds reviews');
-- Reading stays open to every admin.
select lives_ok($$select public.admin_team()$$, 'a reviewer reads the team');
reset role;

-- The payments admin is refused reviews.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.admin_review_decision('a7ea1000-0000-0000-0000-0000000000b1', 'approved')$$, '42501',
  'You don''t have permission to review companies. An admin who manages admins can add it.', 'a payments admin cannot decide a review');
select throws_ok($$select public.reject_held_message(gen_random_uuid(), 'x')$$, '42501',
  'You don''t have permission to review companies. An admin who manages admins can add it.', 'nor reject a held message');
select throws_ok($$select public.admin_adjust_credits('a7ea1000-0000-0000-0000-0000000000b1', 10, 'x')$$, '42501', null, 'nor adjust credits');
select throws_ok($$select public.review_document(gen_random_uuid(), 'verified')$$, '42501', null, 'nor review a document');
select lives_ok($$select public.require_admin_permission('payments')$$, 'a payments admin holds payments');
reset role;

-- An admin with nothing reads everything and changes nothing.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000004","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select count(*) from public.admin_verification_queue()$$, 'an admin with no permissions still reads the queue');
select lives_ok($$select count(*) from public.admin_payment_board()$$, 'and the payments board');
select throws_ok($$select public.reject_held_message(gen_random_uuid(), 'no')$$, '42501', null, 'but rejects no message');
select throws_ok($$select public.claim_withdrawal(gen_random_uuid())$$, '42501', null, 'and pays no withdrawal');
select is((public.admin_team() -> 'me' -> 'permissions'), '[]'::jsonb, 'their own permissions read as none');
reset role;

-- ---------------------------------------------------------------------------
-- Nobody changes their own permissions or removes themselves
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.set_admin_permissions('a7ea0000-0000-0000-0000-000000000001', array['reviews'])$$, '42501',
  'You can''t change your own permissions. Ask another admin who manages admins.', 'an admin cannot change their own permissions');
select throws_ok($$select public.remove_admin('a7ea0000-0000-0000-0000-000000000001')$$, '42501', null, 'nor remove themselves');
select throws_ok($$select public.set_admin_permissions('a7ea0000-0000-0000-0000-000000000002', array['everything'])$$, '22023', null, 'an unknown permission is refused');
select throws_ok($$select public.set_admin_permissions('a7ea0000-0000-0000-0000-000000000005', array['reviews'])$$, 'P0002', null, 'someone who is not an admin has no permissions to change');
select throws_ok($$select public.set_admin_permissions('a7ea0000-0000-0000-0000-000000000002', array['messages'])$$, '22023',
  'unknown permission', 'the removed messages permission is refused');
select throws_ok($$select * from public.invite_admin('admteam-messages@tsc-staff.com', array['reviews', 'messages'])$$, '22023',
  'unknown permission', 'and cannot be given by invitation');
select is(public.set_admin_permissions('a7ea0000-0000-0000-0000-000000000003', array['admins', 'payments']),
  array['payments', 'admins'], 'permissions are saved, in the usual order');
reset role;

select is((select count(*)::int from public.admin_team_events
            where kind = 'permissions_changed' and actor = 'a7ea0000-0000-0000-0000-000000000001'
              and subject_user = 'a7ea0000-0000-0000-0000-000000000003'
              and previous = array['payments'] and permissions = array['payments', 'admins']), 1,
  'the change is recorded with who made it and what it was before');

-- ---------------------------------------------------------------------------
-- Invitations
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
insert into admteam_tokens select 'new', token, id from public.invite_admin(' AdmTeam-New@tsc-staff.com ', array['reviews']);
insert into admteam_tokens select 'other', token, id from public.invite_admin('admteam-other@tsc-staff.com', array['payments']);
insert into admteam_tokens select 'late', token, id from public.invite_admin('admteam-late@tsc-staff.com', array['payments']);
select throws_ok($$select * from public.invite_admin('admteam-new@tsc-staff.com', array['reviews'])$$, '23505', null, 'an address with an open invitation is not invited twice');
select throws_ok($$select * from public.invite_admin('admteam-reviewer@tsc-staff.com', array['reviews'])$$, '23505',
  'This person is already an admin.', 'an admin is not invited');
select throws_ok($$select * from public.invite_admin('not an address', array['reviews'])$$, '22023', null, 'a malformed address is refused');
select throws_ok($$select * from public.invite_admin('x@tsc-staff.com', array['root'])$$, '22023', null, 'an unknown permission is refused');
select is((select count(*)::int from jsonb_array_elements(public.admin_team() -> 'invitations') x where x ->> 'email' like 'admteam-%'), 3,
  'open invitations are listed');
reset role;

select is((select email from public.admin_invitations where id = (select id from admteam_tokens where label = 'new')),
  'admteam-new@tsc-staff.com', 'the address is stored trimmed and lowercased');
select isnt((select token_hash from public.admin_invitations where id = (select id from admteam_tokens where label = 'new')),
  (select token from admteam_tokens where label = 'new'), 'the token itself is not stored');
select is((select state from public.admin_invitation_preview((select token from admteam_tokens where label = 'new'))), 'open',
  'the server reads an open invitation by its token');

-- The wrong person, with the right link.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000007","role":"authenticated"}';
set local role authenticated;
select throws_ok(format('select public.accept_admin_invitation(%L)', (select token from admteam_tokens where label = 'new')), '42501',
  'This invitation is for admteam-new@tsc-staff.com. You''re signed in as admteam-other@tsc-staff.com.', 'another account cannot accept it');
reset role;
select ok(not exists (select 1 from public.platform_admins where user_id = 'a7ea0000-0000-0000-0000-000000000007'), 'and is not made an admin');

-- Withdrawn.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok(format('select public.revoke_admin_invitation(%L)', (select id from admteam_tokens where label = 'other')), 'an invitation is withdrawn');
select throws_ok(format('select public.revoke_admin_invitation(%L)', (select id from admteam_tokens where label = 'other')), 'P0002', null, 'once');
reset role;
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000007","role":"authenticated"}';
set local role authenticated;
select throws_ok(format('select public.accept_admin_invitation(%L)', (select token from admteam_tokens where label = 'other')), '42501',
  'This invitation was withdrawn. Ask an admin to invite you again.', 'a withdrawn invitation cannot be accepted');
reset role;

-- Expired.
update public.admin_invitations set expires_at = now() - interval '1 minute', sent_at = now() - interval '8 days'
 where id = (select id from admteam_tokens where label = 'late');
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000008","role":"authenticated"}';
set local role authenticated;
select throws_ok(format('select public.accept_admin_invitation(%L)', (select token from admteam_tokens where label = 'late')), '42501',
  'This invitation has expired. Ask an admin to send it again.', 'an expired invitation cannot be accepted');
reset role;

-- Resent: a new token and seven more days; the old link stops working.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
update admteam_tokens set token = (select token from public.resend_admin_invitation((select id from admteam_tokens where label = 'late')))
 where label = 'late';
select throws_ok(format('select * from public.resend_admin_invitation(%L)', (select id from admteam_tokens where label = 'late')), '54000', null,
  'not twice in a minute');
reset role;
select ok((select expires_at > now() + interval '6 days' from public.admin_invitations where id = (select id from admteam_tokens where label = 'late')),
  'resending gives seven more days');
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000008","role":"authenticated"}';
set local role authenticated;
select lives_ok(format('select public.accept_admin_invitation(%L)', (select token from admteam_tokens where label = 'late')), 'the resent link works');
reset role;
select is((select permissions from public.platform_admins where user_id = 'a7ea0000-0000-0000-0000-000000000008'), array['payments'],
  'with exactly the permissions ticked');

-- The invitee accepts.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000006","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.accept_admin_invitation('0000')$$, 'P0002', null, 'a wrong token is refused');
select is(public.accept_admin_invitation((select token from admteam_tokens where label = 'new')) -> 'permissions', '["reviews"]'::jsonb,
  'the invited person accepts');
select ok(public.is_platform_admin(), 'and is now an admin');
select throws_ok(format('select public.accept_admin_invitation(%L)', (select token from admteam_tokens where label = 'new')), '42501',
  'This invitation has already been used.', 'an invitation is used once');
select throws_ok($$select public.confirm_payment_received(gen_random_uuid())$$, '42501', null, 'the new admin cannot do what was not ticked');
reset role;
select is((select added_by from public.platform_admins where user_id = 'a7ea0000-0000-0000-0000-000000000006'),
  'a7ea0000-0000-0000-0000-000000000001'::uuid, 'who added them is kept');
select is((select count(*)::int from public.admin_team_events where invitation_id in (select id from admteam_tokens)), 7,
  'every invitation step is recorded: 3 invited, 1 withdrawn, 1 resent, 2 accepted');

-- ---------------------------------------------------------------------------
-- Removing an admin
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.remove_admin('a7ea0000-0000-0000-0000-000000000004')$$, '42501', null, 'an admin without admins cannot remove anyone');
reset role;
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.remove_admin('a7ea0000-0000-0000-0000-000000000004')$$, 'an admin with admins removes another');
reset role;
select ok(not exists (select 1 from public.platform_admins where user_id = 'a7ea0000-0000-0000-0000-000000000004'), 'who is no longer an admin');
select ok(exists (select 1 from auth.users where id = 'a7ea0000-0000-0000-0000-000000000004'), 'and keeps their account');

-- ---------------------------------------------------------------------------
-- Email switches and permissions choose the recipients
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select is(public.my_admin_email_preferences() - 'permissions',
  '{"signups": true, "reviews": true, "rfqs": true, "money": true}'::jsonb, 'every switch starts on');
select throws_ok($$select public.set_admin_email_preference('everything', false)$$, '22023', null, 'an unknown group is refused');
reset role;

set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select is(public.set_admin_email_preference('rfqs', false) ->> 'rfqs', 'false', 'an admin turns New RFQs off');
reset role;

select public.enqueue_admin_email('rfq_published', 'pgtap-admteam-rfq', 'a7ea1000-0000-0000-0000-0000000000b1', null);
select public.enqueue_admin_email('payout_failed', 'pgtap-admteam-payout', 'a7ea1000-0000-0000-0000-0000000000b1', null);
select public.enqueue_admin_email('profile_submitted', 'pgtap-admteam-profile', 'a7ea1000-0000-0000-0000-0000000000b1', null);
select public.enqueue_admin_email('company_created', 'pgtap-admteam-signup', 'a7ea1000-0000-0000-0000-0000000000b1', null);

create temporary view admteam_sent as
  select e.dedupe_key, o.recipient_user_id, o.status
    from public.admin_email_outbox o join public.admin_email_events e on e.id = o.event_id
   where e.dedupe_key like 'pgtap-admteam-%';

select ok(not exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-rfq' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000001'),
  'the switch off: no new-RFQ email for that admin');
select ok(exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-rfq' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'another admin still gets it');
select ok(not exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-payout' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'no money email to an admin without payments');
select ok(exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-payout' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000003'),
  'one to the admin with payments');
select ok(not exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-profile' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000003'),
  'no profile email to an admin without reviews');
select ok(exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-profile' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'one to the admin with reviews');
select ok(not exists (select 1 from admteam_sent where recipient_user_id = 'a7ea0000-0000-0000-0000-000000000004'),
  'nothing to a removed admin');

-- Sign-ups follow "Profiles to review" (20261211100400).
select ok(not exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-signup' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000003'),
  'no sign-up email to an admin without reviews');
select ok(exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-signup' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'one to the admin with reviews');

-- The old Sign-ups switch is still accepted and decides nothing.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select public.set_admin_email_preference('signups', false)$$, 'the old sign-ups switch is still accepted');
reset role;
select is((select status from admteam_sent where dedupe_key = 'pgtap-admteam-signup' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'pending', 'and does not skip a sign-up email');

-- Turning a switch off skips what is still waiting in that group.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select public.set_admin_email_preference('reviews', false);
reset role;
select is((select status from admteam_sent where dedupe_key = 'pgtap-admteam-signup' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'skipped', 'a waiting sign-up email is skipped when Profiles to review goes off');
select is((select status from admteam_sent where dedupe_key = 'pgtap-admteam-profile' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'skipped', 'so is a waiting profile email');
select is((select status from admteam_sent where dedupe_key = 'pgtap-admteam-rfq' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'pending', 'other groups are untouched');
select public.enqueue_admin_email('company_created', 'pgtap-admteam-signup-2', 'a7ea1000-0000-0000-0000-0000000000b1', null);
select ok(not exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-signup-2' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000002'),
  'with Profiles to review off, no new sign-up email');
select ok(exists (select 1 from admteam_sent where dedupe_key = 'pgtap-admteam-signup-2' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000001'),
  'an admin with it on still gets one');

-- Taking payments away skips the money email still waiting for them.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select public.set_admin_permissions('a7ea0000-0000-0000-0000-000000000003', array['admins']);
reset role;
select is((select status from admteam_sent where dedupe_key = 'pgtap-admteam-payout' and recipient_user_id = 'a7ea0000-0000-0000-0000-000000000003'),
  'skipped', 'a money email waiting for someone who lost payments is skipped');

-- An expired invitation is closed when the address is invited again.
update public.admin_invitations set expires_at = now() - interval '1 minute'
 where email = 'admteam-other@tsc-staff.com' and revoked_at is null and accepted_at is null;
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
select lives_ok($$select * from public.invite_admin('admteam-other@tsc-staff.com', array['reviews'])$$, 'a withdrawn address can be invited again');
reset role;


-- ---------------------------------------------------------------------------
-- Review round (20261211100200)
-- ---------------------------------------------------------------------------

select ok(position('require_admin_permission(''' || x.area || ''')' in p.prosrc) > position('is_platform_admin()' in p.prosrc),
          p.proname || ' checks ' || x.area)
  from (values ('payments', 'admin_close_order'), ('reviews', 'admin_delete_brand'), ('reviews', 'admin_delete_factory')) as x(area, fn)
  join pg_proc p on p.proname = x.fn and p.pronamespace = 'public'::regnamespace
 order by x.fn;
select ok(not has_function_privilege('anon', 'public.admin_permission_keys()', 'execute'), 'anon cannot run admin_permission_keys');

-- The messages permission is gone (20261211100300).
select is(public.admin_permission_keys(), array['reviews', 'payments', 'admins'], 'three permissions are known');
select ok(not exists (select 1 from public.platform_admins where 'messages' = any (permissions))
          and not exists (select 1 from public.admin_invitations where 'messages' = any (permissions)),
  'no admin or invitation holds messages');
select throws_ok($$insert into public.platform_admins (user_id, permissions) values ('a7ea0000-0000-0000-0000-000000000007', array['messages'])$$,
  '23514', null, 'messages cannot be stored on an admin');
select throws_ok($$insert into public.admin_invitations (email, permissions, token_hash) values ('admteam-x@tsc-staff.com', array['messages'], 'x')$$,
  '23514', null, 'nor on an invitation');
select ok(not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and prosrc like '%require_admin_permission(''messages'')%'),
  'no function asks for messages');

-- An admin with Admins only cannot delete a company or close an order.
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;
select throws_ok($$select public.admin_delete_brand('a7ea1000-0000-0000-0000-0000000000b1', 'Admteam Brand')$$, '42501',
  'You don''t have permission to review companies. An admin who manages admins can add it.', 'deleting a company needs reviews');
select throws_ok($$select public.admin_close_order(gen_random_uuid(), 'x')$$, '42501',
  'You don''t have permission to manage payments. An admin who manages admins can add it.', 'closing an order needs payments');
reset role;

set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
-- A company member's address is not invited.
select throws_ok($$select * from public.invite_admin('AdmTeam-Brand@acme-team.com', array['reviews'])$$, '22023',
  'This address belongs to a company account. Invite a separate staff address.', 'a company account''s address is refused');
insert into admteam_tokens select 'later', token, id from public.invite_admin('admteam-later@tsc-staff.com', array['reviews']);
reset role;

-- Resent: the old link says a newer one was sent.
update public.admin_invitations set sent_at = now() - interval '2 minutes' where id = (select id from admteam_tokens where label = 'later');
insert into admteam_tokens (label, token) select 'later-old', token from admteam_tokens where label = 'later';
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;
update admteam_tokens set token = (select token from public.resend_admin_invitation((select id from admteam_tokens where label = 'later'))) where label = 'later';
reset role;
select is((select state from public.admin_invitation_preview((select token from admteam_tokens where label = 'later-old'))), 'replaced',
  'the old link previews as replaced');
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000009","role":"authenticated"}';
set local role authenticated;
select throws_ok(format('select public.accept_admin_invitation(%L)', (select token from admteam_tokens where label = 'later-old')), '42501',
  'A newer invitation was sent to this address. Use the latest email.', 'and cannot be accepted');
reset role;

-- The address became a company account after the invitation: refused at accept.
insert into public.org_members (org_id, user_id, role) values
  ('a7ea1000-0000-0000-0000-0000000000b1', 'a7ea0000-0000-0000-0000-000000000009', 'member');
set local request.jwt.claims = '{"sub":"a7ea0000-0000-0000-0000-000000000009","role":"authenticated"}';
set local role authenticated;
select throws_ok(format('select public.accept_admin_invitation(%L)', (select token from admteam_tokens where label = 'later')), '42501',
  'This address belongs to a company account. Ask for an invitation to a separate staff address.', 'a company member cannot accept');
reset role;
select ok(not exists (select 1 from public.platform_admins where user_id = 'a7ea0000-0000-0000-0000-000000000009'), 'and is not made an admin');

select * from finish();
rollback;
