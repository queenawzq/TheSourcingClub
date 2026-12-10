-- ============================================================================
-- Held messages
-- ----------------------------------------------------------------------------
-- `pgtap15-` prefixed, every count scoped to its own fixtures.
--
-- A held message exists to stop contact details reaching the other side, so
-- the assertions that matter are negative: while a message is held the
-- recipient must not see it in any form (the row, the thread preview, the
-- counts, a notification, the thread jumping up their list, its attachment),
-- the sender must not be able to deliver it themselves, and nobody but staff
-- may decide it. A positive test that a release delivers passes just as
-- happily when the hiding is broken.
--
-- Timestamps: everything in one transaction shares one now(), so the fixtures
-- move created_at and last_read_at back by hand where order matters.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(67);

insert into auth.users (id, email) values
  ('b1000000-0000-0000-0000-000000000001', 'p15-brand@example.com'),
  ('b1000000-0000-0000-0000-000000000002', 'p15-brand-colleague@example.com'),
  ('b1000000-0000-0000-0000-000000000003', 'p15-factory@example.com'),
  ('b1000000-0000-0000-0000-000000000004', 'p15-outsider@example.com'),
  ('b1000000-0000-0000-0000-000000000005', 'p15-admin@example.com');

insert into public.platform_admins (user_id, note)
values ('b1000000-0000-0000-0000-000000000005', 'pgtap15 fixture');

insert into public.orgs (id, type, name, slug) values
  ('b2000000-0000-0000-0000-00000000000b', 'brand',   'P15 Brand',    'pgtap15-brand'),
  ('b2000000-0000-0000-0000-0000000000f1', 'factory', 'P15 Factory',  'pgtap15-factory'),
  ('b2000000-0000-0000-0000-00000000000c', 'brand',   'P15 Outsider', 'pgtap15-outsider');

insert into public.org_members (org_id, user_id, role) values
  ('b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001', 'owner'),
  ('b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000002', 'member'),
  ('b2000000-0000-0000-0000-0000000000f1', 'b1000000-0000-0000-0000-000000000003', 'owner'),
  ('b2000000-0000-0000-0000-00000000000c', 'b1000000-0000-0000-0000-000000000004', 'owner');

insert into public.brand_profiles (org_id, hq_location) values
  ('b2000000-0000-0000-0000-00000000000b', 'London, UK'),
  ('b2000000-0000-0000-0000-00000000000c', 'Berlin, DE');

-- These brands act as signed-in people, so TSC has approved them (20261130400000).
insert into public.brand_profiles (org_id, verification_status) values
  ('b2000000-0000-0000-0000-00000000000b', 'verified'),
  ('b2000000-0000-0000-0000-00000000000c', 'verified')
on conflict (org_id) do update set verification_status = 'verified';

insert into public.factory_profiles (org_id, country_code, moq, published_at, verification_status) values
  ('b2000000-0000-0000-0000-0000000000f1', 'CN', 100, now(), 'verified');

insert into public.rfqs (id, brand_org_id, title, status, visibility, quantity_total) values
  ('b3000000-0000-0000-0000-000000000001', 'b2000000-0000-0000-0000-00000000000b', 'P15 plain',    'open', 'open_to_all', 100),
  ('b3000000-0000-0000-0000-000000000002', 'b2000000-0000-0000-0000-00000000000b', 'P15 held',     'open', 'open_to_all', 100),
  ('b3000000-0000-0000-0000-000000000003', 'b2000000-0000-0000-0000-00000000000b', 'P15 rejected', 'open', 'open_to_all', 100);

-- T1 holds an ordinary message, T2 one that gets held and released, T3 one
-- that gets rejected (and two still being checked).
insert into public.message_threads (id, rfq_id, brand_org_id, factory_org_id) values
  ('b4000000-0000-0000-0000-000000000001', 'b3000000-0000-0000-0000-000000000001',
   'b2000000-0000-0000-0000-00000000000b', 'b2000000-0000-0000-0000-0000000000f1'),
  ('b4000000-0000-0000-0000-000000000002', 'b3000000-0000-0000-0000-000000000002',
   'b2000000-0000-0000-0000-00000000000b', 'b2000000-0000-0000-0000-0000000000f1'),
  ('b4000000-0000-0000-0000-000000000003', 'b3000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b2000000-0000-0000-0000-0000000000f1');

-- ---------------------------------------------------------------------------
-- Sending
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000001","email":"p15-brand@example.com","role":"authenticated"}';
set local role authenticated;

select lives_ok(
  $$insert into public.messages (id, thread_id, sender_org_id, sender_user_id, body)
    values ('b5000000-0000-0000-0000-000000000002', 'b4000000-0000-0000-0000-000000000001',
            'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001',
            'Hello, can you do 300 pieces?')$$,
  'an ordinary send still works: a send is never refused'
);

select is(
  (select delivery || ':' || (delivered_at is not null)::text
     from public.messages where id = 'b5000000-0000-0000-0000-000000000002'),
  'checking:false',
  'but it is saved to be checked first, with no delivery time: only the screen delivers it'
);

select lives_ok(
  $$insert into public.messages (id, thread_id, sender_org_id, sender_user_id, body, delivery,
                                 delivered_at, review_note)
    values ('b5000000-0000-0000-0000-000000000001', 'b4000000-0000-0000-0000-000000000002',
            'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001',
            'Easier by email: buyer@p15-brand.example', 'checking', now(), 'self-approved')$$,
  'a sender may ask for its message to be checked first'
);

select is(
  (select (delivered_at is null and review_note is null)
     from public.messages where id = 'b5000000-0000-0000-0000-000000000001'),
  true,
  'a sender CANNOT write its own delivery time or review note (both are cleared)'
);

-- The rest of the fixtures: the message on T3 to be rejected, one stuck at
-- checking, and one just sent.
insert into public.messages (id, thread_id, sender_org_id, sender_user_id, body, delivery) values
  ('b5000000-0000-0000-0000-000000000003', 'b4000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001',
   'Add me on WeChat: p15brand', 'checking'),
  ('b5000000-0000-0000-0000-000000000004', 'b4000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001',
   'Stuck while being checked', 'checking'),
  ('b5000000-0000-0000-0000-000000000005', 'b4000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001',
   'Just sent', 'checking');

reset role;

-- Attachments: one on the ordinary message, one on the message to be held.
insert into public.documents (id, org_id, kind, bucket, storage_path, file_name, message_id) values
  ('b6000000-0000-0000-0000-000000000002', 'b2000000-0000-0000-0000-00000000000b', 'message_attachment',
   'org-private', 'b2000000-0000-0000-0000-00000000000b/message_attachment/b4000000-0000-0000-0000-000000000001/plain.pdf',
   'plain.pdf', 'b5000000-0000-0000-0000-000000000002'),
  ('b6000000-0000-0000-0000-000000000001', 'b2000000-0000-0000-0000-00000000000b', 'message_attachment',
   'org-private', 'b2000000-0000-0000-0000-00000000000b/message_attachment/b4000000-0000-0000-0000-000000000002/card.pdf',
   'card.pdf', 'b5000000-0000-0000-0000-000000000001');

-- The ordinary message passes the screen, as the server records it.
do $$ begin
  perform public.record_message_screening('b5000000-0000-0000-0000-000000000002', 'delivered', 'pattern_only');
end $$;

insert into storage.objects (bucket_id, name) values
  ('org-private', 'b2000000-0000-0000-0000-00000000000b/message_attachment/b4000000-0000-0000-0000-000000000001/plain.pdf'),
  ('org-private', 'b2000000-0000-0000-0000-00000000000b/message_attachment/b4000000-0000-0000-0000-000000000002/card.pdf');

-- Order in time: the held message was written an hour ago, the ordinary one
-- 45 minutes ago, and the factory last opened both threads 30 minutes ago.
-- One message was stuck at checking ten minutes ago.
update public.messages set created_at = now() - interval '1 hour'
 where id = 'b5000000-0000-0000-0000-000000000001';
update public.messages set created_at = now() - interval '45 minutes',
                           delivered_at = now() - interval '45 minutes'
 where id = 'b5000000-0000-0000-0000-000000000002';
-- Eleven and ten minutes, not both ten: the queue is read oldest first, and
-- a tie came back in either order.
update public.messages set created_at = now() - interval '11 minutes'
 where id = 'b5000000-0000-0000-0000-000000000003';
update public.messages set created_at = now() - interval '10 minutes'
 where id = 'b5000000-0000-0000-0000-000000000004';

insert into public.message_reads (thread_id, user_id, last_read_at) values
  ('b4000000-0000-0000-0000-000000000001', 'b1000000-0000-0000-0000-000000000003', now() - interval '50 minutes'),
  ('b4000000-0000-0000-0000-000000000002', 'b1000000-0000-0000-0000-000000000003', now() - interval '30 minutes');

-- ---------------------------------------------------------------------------
-- The screen's verdict is the server's alone
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000001","email":"p15-brand@example.com","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$select public.record_message_screening('b5000000-0000-0000-0000-000000000001', 'delivered', 'ai')$$,
  '42501',
  null,
  'a sender CANNOT deliver its own message by recording a verdict'
);

select throws_ok(
  $$select public.announce_message('b5000000-0000-0000-0000-000000000001')$$,
  '42501',
  null,
  'or by announcing it'
);

do $$
begin
  update public.messages set delivery = 'delivered', delivered_at = now()
   where id = 'b5000000-0000-0000-0000-000000000001';
exception when insufficient_privilege then null;
end $$;

reset role;

select is(
  (select delivery from public.messages where id = 'b5000000-0000-0000-0000-000000000001'),
  'checking',
  'a sender CANNOT update its message out of checking'
);

set local role service_role;

select lives_ok(
  $$select public.record_message_screening('b5000000-0000-0000-0000-000000000001', 'held',
                                           'pattern', 'email address', null, 'contact_details')$$,
  'the server records the verdict'
);

select lives_ok(
  $$select public.record_message_screening('b5000000-0000-0000-0000-000000000003', 'held',
                                           'ai', 'asks to move to WeChat', 'test-model', 'outside_platform')$$,
  'for each message it checks'
);

select throws_ok(
  $$select public.record_message_screening('b5000000-0000-0000-0000-000000000004', 'held',
                                           'ai', 'x', null, 'looks odd')$$,
  '22023',
  null,
  'a hold names one of the two kinds a sender can be told, or none'
);

reset role;

-- Since 20261108100000 a flagged message on a thread with no contract is
-- blocked, never held (message_block_test.sql). Staff's release, reject and
-- queue stay deployed for the site that is live while that migration runs,
-- so this file puts its two messages back into `held` by hand and goes on
-- testing that those functions still refuse everyone but staff.
select is(
  (select string_agg(delivery, ',' order by id) from public.messages
    where id in ('b5000000-0000-0000-0000-000000000001', 'b5000000-0000-0000-0000-000000000003')),
  'blocked,blocked',
  'a flagged message with no contract behind it is blocked, not held'
);

update public.messages set delivery = 'held', held_for = 'contact_details'
 where id = 'b5000000-0000-0000-0000-000000000001';
update public.messages set delivery = 'held', held_for = 'outside_platform'
 where id = 'b5000000-0000-0000-0000-000000000003';

select is(
  (select delivery from public.messages where id = 'b5000000-0000-0000-0000-000000000001'),
  'held',
  'and the message is held'
);

-- Why, for the sender: the kind the screen found, so a message held for
-- proposing to go elsewhere is not told it "shares contact details".
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;

select is(
  (select string_agg(held_for, ',' order by id) from public.messages
    where id in ('b5000000-0000-0000-0000-000000000001', 'b5000000-0000-0000-0000-000000000003')),
  'contact_details,outside_platform',
  'the sender reads what each held message was held for'
);

reset role;

update public.messages set held_for = 'contact_details' where id = 'b5000000-0000-0000-0000-000000000002';

select is(
  (select held_for from public.messages where id = 'b5000000-0000-0000-0000-000000000002'),
  null,
  'a message that is not held has no reason to be held, whoever writes one'
);

-- ---------------------------------------------------------------------------
-- While it is held, the recipient sees nothing of it
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000003","email":"p15-factory@example.com","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$select public.record_message_screening('b5000000-0000-0000-0000-000000000001', 'delivered', 'ai')$$,
  '42501',
  null,
  'the recipient CANNOT record a verdict either'
);

select is(
  (select count(*)::int from public.messages
    where id in ('b5000000-0000-0000-0000-000000000001', 'b5000000-0000-0000-0000-000000000003',
                 'b5000000-0000-0000-0000-000000000004', 'b5000000-0000-0000-0000-000000000005')),
  0,
  'the recipient CANNOT read a held message, or one still being checked'
);

select is(
  (select count(*)::int from public.messages where id = 'b5000000-0000-0000-0000-000000000002'),
  1,
  'while it reads the ordinary one'
);

select is(
  (select coalesce(last_body, '(none)') || '|' || message_count || '|' || unread_count
     from public.message_thread_summary where id = 'b4000000-0000-0000-0000-000000000002'),
  '(none)|0|0',
  'the held thread shows the recipient no preview, no messages and nothing unread'
);

select is(
  (select last_body || '|' || message_count || '|' || unread_count
     from public.message_thread_summary where id = 'b4000000-0000-0000-0000-000000000001'),
  'Hello, can you do 300 pieces?|1|1',
  'while the ordinary thread shows its message, counted and unread'
);

select is(
  (select count(*)::int from public.notifications
    where org_id = 'b2000000-0000-0000-0000-0000000000f1'
      and subject_id in ('b4000000-0000-0000-0000-000000000002', 'b4000000-0000-0000-0000-000000000003')),
  0,
  'the recipient is NOT notified of a held message'
);

select is(
  (select count(*)::int from public.notifications
    where org_id = 'b2000000-0000-0000-0000-0000000000f1'
      and subject_id = 'b4000000-0000-0000-0000-000000000001' and kind = 'message'),
  1,
  'while the ordinary message notified it as before'
);

select is(
  (select last_message_at from public.message_threads where id = 'b4000000-0000-0000-0000-000000000002'),
  null,
  'a held message does NOT move the thread up the recipient''s list'
);

select is(
  (select count(*)::int from public.documents where id = 'b6000000-0000-0000-0000-000000000001'),
  0,
  'the recipient CANNOT see a held message''s attachment'
);

select is(
  (select count(*)::int from storage.objects
    where name = 'b2000000-0000-0000-0000-00000000000b/message_attachment/b4000000-0000-0000-0000-000000000002/card.pdf'),
  0,
  'or read the file itself from storage'
);

select is(
  (select count(*)::int from storage.objects
    where name = 'b2000000-0000-0000-0000-00000000000b/message_attachment/b4000000-0000-0000-0000-000000000001/plain.pdf'),
  1,
  'while the ordinary message''s file is readable as before'
);

select throws_ok(
  $$select count(*) from public.message_screenings$$,
  '42501',
  null,
  'nobody outside staff can read what the screen found'
);

-- ---------------------------------------------------------------------------
-- The sender's company sees its own
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000001","email":"p15-brand@example.com","role":"authenticated"}';
set local role authenticated;

select is(
  (select delivery from public.messages where id = 'b5000000-0000-0000-0000-000000000001'),
  'held',
  'the sender sees its message, and that it is held'
);

select is(
  (select coalesce(last_body, '(none)') from public.message_thread_summary where id = 'b4000000-0000-0000-0000-000000000002'),
  '(none)',
  'but a message that was not sent is not the conversation''s preview'
);

select throws_ok(
  $$select count(*) from public.message_screenings$$,
  '42501',
  null,
  'but not what the screen found'
);

reset role;
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000002","email":"p15-brand-colleague@example.com","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::int from public.messages
    where id in ('b5000000-0000-0000-0000-000000000001', 'b5000000-0000-0000-0000-000000000003')),
  2,
  'a colleague at the sender sees the held messages too'
);

select is(
  (select unread_count from public.message_thread_summary where id = 'b4000000-0000-0000-0000-000000000002'),
  0,
  'without them counting as unread'
);

reset role;
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000004","email":"p15-outsider@example.com","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::int from public.messages
    where id in ('b5000000-0000-0000-0000-000000000001', 'b5000000-0000-0000-0000-000000000002')),
  0,
  'an outsider sees neither'
);

-- ---------------------------------------------------------------------------
-- Only staff decide
-- ---------------------------------------------------------------------------

select throws_ok(
  $$select public.admin_message_queue()$$,
  '42501',
  null,
  'an outsider CANNOT open the queue'
);

reset role;
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000001","email":"p15-brand@example.com","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$select public.release_held_message('b5000000-0000-0000-0000-000000000001')$$,
  '42501',
  null,
  'the sender CANNOT release its own held message'
);

select throws_ok(
  $$select public.admin_message_queue()$$,
  '42501',
  null,
  'or open the queue'
);

reset role;
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000003","email":"p15-factory@example.com","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$select public.release_held_message('b5000000-0000-0000-0000-000000000001')$$,
  '42501',
  null,
  'the recipient CANNOT release it to itself'
);

select throws_ok(
  $$select public.reject_held_message('b5000000-0000-0000-0000-000000000001', 'no')$$,
  '42501',
  null,
  'or reject it'
);

select throws_ok(
  $$select public.release_held_message('b5000000-0000-0000-0000-0000000000ff')$$,
  '42501',
  null,
  'and a made-up id is refused the same way (no hint that it does not exist)'
);

-- ---------------------------------------------------------------------------
-- Staff
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000005","email":"p15-admin@example.com","role":"authenticated"}';
set local role authenticated;

select is(
  (select array_agg(message_id order by sent_at)::text from public.admin_message_queue()
    where message_id::text like 'b5000000-%'),
  '{b5000000-0000-0000-0000-000000000001,b5000000-0000-0000-0000-000000000003,b5000000-0000-0000-0000-000000000004}',
  'the queue holds the held messages and the one stuck at checking, oldest first; not the ordinary one, or one just sent'
);

select is(
  (select sender_side || '|' || sender_name || '|' || subject_title || '|' || method || '|' || reason || '|' || file_names::text
     from public.admin_message_queue() where message_id = 'b5000000-0000-0000-0000-000000000001'),
  'brand|P15 Brand|P15 held|pattern|email address|{card.pdf}',
  'and says who sent it, about what, why it was held, and which files travel with it'
);

select is(
  (select delivery || '|' || coalesce(method, '(not checked)')
     from public.admin_message_queue() where message_id = 'b5000000-0000-0000-0000-000000000004'),
  'checking|(not checked)',
  'a message stuck at checking shows as not checked'
);

select throws_ok(
  $$select public.reject_held_message('b5000000-0000-0000-0000-000000000003', '  ')$$,
  '22023',
  null,
  'a reject needs a reason, because the sender sees it'
);

select throws_ok(
  $$select public.release_held_message('b5000000-0000-0000-0000-000000000002')$$,
  '22023',
  null,
  'an ordinary, delivered message cannot be "released"'
);

select throws_ok(
  $$select public.release_held_message('b5000000-0000-0000-0000-000000000005')$$,
  '22023',
  null,
  'nor one the screen is still checking'
);

select lives_ok(
  $$select public.release_held_message('b5000000-0000-0000-0000-000000000001', 'supplier email shared by mistake, fine')$$,
  'staff release a held message'
);

select lives_ok(
  $$select public.reject_held_message('b5000000-0000-0000-0000-000000000003', 'Please keep contact details on the platform.')$$,
  'and reject another'
);

select lives_ok(
  $$select public.release_held_message('b5000000-0000-0000-0000-000000000004')$$,
  'and can release one stuck at checking'
);

select throws_ok(
  $$select public.reject_held_message('b5000000-0000-0000-0000-000000000003', 'again')$$,
  '22023',
  null,
  'a decided message cannot be decided again'
);

-- ---------------------------------------------------------------------------
-- After a release, the recipient has it as a new message
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000003","email":"p15-factory@example.com","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::int from public.messages where id = 'b5000000-0000-0000-0000-000000000001'),
  1,
  'the recipient now reads the released message'
);

select is(
  (select held_for from public.messages where id = 'b5000000-0000-0000-0000-000000000001'),
  null,
  'and NOT why it was held: the reason goes with the hold'
);

select is(
  (select unread_count from public.message_thread_summary where id = 'b4000000-0000-0000-0000-000000000002'),
  1,
  'as unread, although it was written before the recipient last opened the thread'
);

select is(
  (select count(*)::int from public.notifications
    where org_id = 'b2000000-0000-0000-0000-0000000000f1'
      and subject_id = 'b4000000-0000-0000-0000-000000000002' and kind = 'message'),
  1,
  'and is notified of it, as for any message'
);

select is(
  (select count(*)::int from storage.objects
    where name = 'b2000000-0000-0000-0000-00000000000b/message_attachment/b4000000-0000-0000-0000-000000000002/card.pdf'),
  1,
  'its file is released with it'
);

select isnt(
  (select last_message_at from public.message_threads where id = 'b4000000-0000-0000-0000-000000000002'),
  null,
  'and the thread moves up the recipient''s list'
);

select is(
  (select count(*)::int from public.messages where id = 'b5000000-0000-0000-0000-000000000003'),
  0,
  'a rejected message is never shown to the recipient'
);

select is(
  (select count(*)::int from public.notifications
    where org_id = 'b2000000-0000-0000-0000-0000000000f1'
      and subject_id = 'b4000000-0000-0000-0000-000000000003' and kind = 'message'),
  1,
  'which was notified of the stuck message staff released, and of nothing else on that thread'
);

-- ---------------------------------------------------------------------------
-- And the sender is told about a reject, not about a release
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000001","email":"p15-brand@example.com","role":"authenticated"}';
set local role authenticated;

select is(
  (select delivery || '|' || review_note from public.messages where id = 'b5000000-0000-0000-0000-000000000003'),
  'rejected|Please keep contact details on the platform.',
  'the sender sees its rejected message with the reason'
);

select is(
  (select held_for from public.messages where id = 'b5000000-0000-0000-0000-000000000003'),
  null,
  'a rejected message keeps only the staff reason, not the screen kind'
);

insert into public.messages (id, thread_id, sender_org_id, sender_user_id, body, held_for) values
  ('b5000000-0000-0000-0000-00000000000a', 'b4000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001',
   'Sizes confirmed', 'outside_platform');

select is(
  (select coalesce(held_for, 'none') from public.messages where id = 'b5000000-0000-0000-0000-00000000000a'),
  'none',
  'a sender CANNOT write a hold reason on its own message'
);

select is(
  (select title || '|' || body from public.notifications
    where org_id = 'b2000000-0000-0000-0000-00000000000b' and kind = 'message_rejected'
      and subject_id = 'b4000000-0000-0000-0000-000000000003'),
  'Your message to P15 Factory about P15 rejected was not delivered|Please keep contact details on the platform.',
  'and its company is notified, with the reason'
);

select is(
  (select count(*)::int from public.notifications
    where org_id = 'b2000000-0000-0000-0000-00000000000b'
      and subject_id = 'b4000000-0000-0000-0000-000000000002'),
  0,
  'a release sends the sender nothing'
);

reset role;
set local role service_role;

select is(
  (select delivery from public.record_message_screening('b5000000-0000-0000-0000-000000000003', 'delivered', 'ai')),
  'rejected',
  'a late or repeated verdict changes nothing once staff have decided'
);

reset role;

select is(
  (select decision || '|' || (decided_by = 'b1000000-0000-0000-0000-000000000005')::text || '|' || method
     from public.message_screenings where message_id = 'b5000000-0000-0000-0000-000000000003'),
  'rejected|true|ai',
  'the decision is recorded beside the verdict, with who made it'
);

-- ---------------------------------------------------------------------------
-- Whatever a sender asks for, its message is checked first (20261013000500)
-- ---------------------------------------------------------------------------
-- Last, on the rejected thread, so nothing above counts these rows.

set local request.jwt.claims = '{"sub":"b1000000-0000-0000-0000-000000000001","email":"p15-brand@example.com","role":"authenticated"}';
set local role authenticated;

insert into public.messages (id, thread_id, sender_org_id, sender_user_id, body, delivery) values
  ('b5000000-0000-0000-0000-000000000006', 'b4000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001', 'Asks for delivered', 'delivered'),
  ('b5000000-0000-0000-0000-000000000007', 'b4000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001', 'Asks for held', 'held'),
  ('b5000000-0000-0000-0000-000000000008', 'b4000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001', 'Asks for rejected', 'rejected');

select is(
  (select string_agg(delivery || ':' || (delivered_at is null)::text, ',' order by id)
     from public.messages
    where id in ('b5000000-0000-0000-0000-000000000006', 'b5000000-0000-0000-0000-000000000007',
                 'b5000000-0000-0000-0000-000000000008')),
  'checking:true,checking:true,checking:true',
  'a sender CANNOT deliver its own message, nor write it straight into held or rejected: all three are saved as checking'
);

reset role;
set local role service_role;

insert into public.messages (id, thread_id, sender_org_id, sender_user_id, body) values
  ('b5000000-0000-0000-0000-000000000009', 'b4000000-0000-0000-0000-000000000003',
   'b2000000-0000-0000-0000-00000000000b', 'b1000000-0000-0000-0000-000000000001', 'Written by the server');

select is(
  (select delivery || ':' || (delivered_at is not null)::text
     from public.messages where id = 'b5000000-0000-0000-0000-000000000009'),
  'delivered:true',
  'a message the server writes with the secret key keeps the default: delivered'
);

reset role;

-- Conversations are live (20261013000600). Realtime sends a browser only the
-- rows its read policy lets it see, so a held message still reaches nobody
-- but its sender; that is the read rule tested above.
select ok(
  exists (select 1 from pg_publication_tables
           where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'messages'),
  'messages are published to Realtime, so a conversation updates without a refresh'
);

select has_column('public', 'message_thread_summary', 'last_body_translated',
  'the conversation list carries the last message''s translation, so it previews in the reader''s language');

select * from finish();
rollback;
