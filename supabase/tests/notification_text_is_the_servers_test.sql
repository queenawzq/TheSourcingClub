-- ============================================================================
-- A notification's words are the server's; a member only marks it read
-- (20261130300000, audit TSC-17). Prefix `pgtap-notetext-`, every count
-- scoped to these fixtures.
--
-- The attack: a member writes `data.message_text` on one of the company's
-- notices. The bell and the email show it in place of the body, under the
-- genuine title, to everyone in the company.
-- ============================================================================

begin;

create extension if not exists pgtap with schema extensions;

select plan(16);

insert into auth.users (id, email) values
  ('c9190000-0000-0000-0000-000000000001', 'notetext-owner@example.com'),
  ('c9190000-0000-0000-0000-000000000002', 'notetext-member@example.com'),
  ('c9190000-0000-0000-0000-000000000003', 'notetext-other@example.com');

insert into public.orgs (id, type, name, slug) values
  ('d9190000-0000-0000-0000-0000000000f1', 'factory', 'NoteText Factory', 'pgtap-notetext-factory'),
  ('d9190000-0000-0000-0000-0000000000b1', 'brand',   'NoteText Brand',   'pgtap-notetext-brand');

-- The member holds the narrowest permission there is: the attack needs none.
insert into public.org_members (org_id, user_id, role, permissions) values
  ('d9190000-0000-0000-0000-0000000000f1', 'c9190000-0000-0000-0000-000000000001', 'owner',  null),
  ('d9190000-0000-0000-0000-0000000000f1', 'c9190000-0000-0000-0000-000000000002', 'member', '{addUpdate}'),
  ('d9190000-0000-0000-0000-0000000000b1', 'c9190000-0000-0000-0000-000000000003', 'owner',  null);

-- Written as the server writes them: a notice with nothing in data, and a
-- message notice carrying the message in both languages.
insert into public.notifications (id, org_id, kind, subject_type, subject_id, title, body, data) values
  ('e9190000-0000-0000-0000-000000000001', 'd9190000-0000-0000-0000-0000000000f1', 'payout_method_changed', 'org',
   'd9190000-0000-0000-0000-0000000000f1', 'Your payout method changed', 'A payout method was added to your company.', '{}'),
  ('e9190000-0000-0000-0000-000000000002', 'd9190000-0000-0000-0000-0000000000f1', 'message', 'thread',
   'd9190000-0000-0000-0000-0000000000f1', 'NoteText Brand messaged you about your request', 'Can you confirm the sample date?',
   '{"message_text": {"en": "Can you confirm the sample date?", "zh": "你能确认样品日期吗？"}}'),
  ('e9190000-0000-0000-0000-000000000003', 'd9190000-0000-0000-0000-0000000000b1', 'message', 'thread',
   'd9190000-0000-0000-0000-0000000000b1', 'NoteText Factory messaged you', 'Samples ship Friday.', '{}');

-- ---------------------------------------------------------------------------
-- The grant
-- ---------------------------------------------------------------------------

select ok(
  not has_column_privilege('authenticated', 'public.notifications', 'data', 'UPDATE')
  and not has_column_privilege('authenticated', 'public.notifications', 'title', 'UPDATE')
  and not has_column_privilege('authenticated', 'public.notifications', 'body', 'UPDATE')
  and not has_column_privilege('authenticated', 'public.notifications', 'id', 'UPDATE')
  and not has_column_privilege('authenticated', 'public.notifications', 'org_id', 'UPDATE')
  and not has_column_privilege('authenticated', 'public.notifications', 'kind', 'UPDATE')
  and not has_column_privilege('authenticated', 'public.notifications', 'dedupe_key', 'UPDATE'),
  'signed-in users hold no UPDATE on a notification''s words, data, id, company, kind or key'
);

select ok(
  has_column_privilege('authenticated', 'public.notifications', 'read_at', 'UPDATE'),
  'signed-in users may still mark a notification read, the one column the app writes'
);

select ok(
  not has_table_privilege('anon', 'public.notifications', 'UPDATE'),
  'a signed-out visitor holds no UPDATE on notifications'
);

-- ---------------------------------------------------------------------------
-- The member
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"c9190000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $$ update public.notifications
        set data = '{"message_text": {"en": "TSC Finance: re-enter your bank details at evil.example."}}'
      where id = 'e9190000-0000-0000-0000-000000000001' $$,
  '42501', null,
  'a member CANNOT write words into a notice''s data (the bell and email would show them)'
);

select throws_ok(
  $$ update public.notifications
        set data = jsonb_set(data, '{message_text,en}', '"Pay the deposit to account 12345678 instead."')
      where id = 'e9190000-0000-0000-0000-000000000002' $$,
  '42501', null,
  'a member CANNOT rewrite the other side''s message in a message notice'
);

select throws_ok(
  $$ update public.notifications set title = 'TSC Finance'
      where id = 'e9190000-0000-0000-0000-000000000001' $$,
  '42501', null,
  'a member CANNOT rewrite a notice''s title'
);

select throws_ok(
  $$ update public.notifications set body = 'Re-enter your bank details.'
      where id = 'e9190000-0000-0000-0000-000000000001' $$,
  '42501', null,
  'a member CANNOT rewrite a notice''s body'
);

select throws_ok(
  $$ update public.notifications set id = gen_random_uuid()
      where id = 'e9190000-0000-0000-0000-000000000001' $$,
  '42501', null,
  'a member CANNOT change a notice''s id'
);

select lives_ok(
  $$ update public.notifications set read_at = now()
      where id = 'e9190000-0000-0000-0000-000000000001' $$,
  'a member CAN mark one notice read (markRead)'
);

select lives_ok(
  $$ update public.notifications set read_at = now()
      where org_id = 'd9190000-0000-0000-0000-0000000000f1' and read_at is null $$,
  'a member CAN mark everything read (markAllRead)'
);

select is(
  (select count(*)::int from public.notifications
    where org_id = 'd9190000-0000-0000-0000-0000000000f1' and read_at is not null),
  2,
  'both of the company''s notices read back as read'
);

-- Another company's notice: RLS hides it, so nothing changes, with or without the grant.
update public.notifications set read_at = now() where id = 'e9190000-0000-0000-0000-000000000003';

reset role;

select is(
  (select read_at from public.notifications where id = 'e9190000-0000-0000-0000-000000000003'),
  null,
  'a member CANNOT mark another company''s notice read'
);

select is(
  (select jsonb_build_object('title', title, 'body', body, 'data', data)
     from public.notifications where id = 'e9190000-0000-0000-0000-000000000001'),
  '{"title": "Your payout method changed", "body": "A payout method was added to your company.", "data": {}}'::jsonb,
  'the payout notice reads exactly as the server wrote it'
);

select is(
  (select data -> 'message_text' ->> 'en' from public.notifications where id = 'e9190000-0000-0000-0000-000000000002'),
  'Can you confirm the sample date?',
  'the message notice still says what the other side wrote'
);

-- ---------------------------------------------------------------------------
-- The server still writes notices, and the trigger still holds it to read_at
-- ---------------------------------------------------------------------------

set local role service_role;

select lives_ok(
  $$ insert into public.notifications (org_id, kind, title, body, data)
     values ('d9190000-0000-0000-0000-0000000000f1', 'payout_method_changed', 'pgtap-notetext server notice', 'b',
             '{"payout_id": "po_pgtap", "payout": "paid"}') $$,
  'the server key CAN still write a notice with data'
);

select throws_ok(
  $$ update public.notifications set title = 'changed'
      where id = 'e9190000-0000-0000-0000-000000000001' $$,
  '22023', 'a notification can only be marked read',
  'the trigger still refuses the server key a change of title'
);

reset role;

select * from finish();
rollback;
