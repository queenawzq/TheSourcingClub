-- A notification's words are the server's; a member only marks it read.
--
-- notifications_mark_read lets a member update its own company's
-- notifications, and authenticated held UPDATE on every column. The trigger
-- notifications_read_only_read_at refuses a change to the title, the body and
-- what the notice is about, but it was written before `data` existed
-- (20261015000200) and never learned it. The bell and every notification email
-- show `data.message_text` in place of the body (notificationBody, for a
-- message in the reader's language), and the email is built from the row when
-- it is sent, not when it is queued. So any member, whatever their
-- permissions, could put any sentence under a genuine title in the owner's
-- bell, and into TSC's own emails to the whole company that had not gone yet
-- (audit TSC-17).
--
-- Signed-in users may now update only read_at, the one column the app writes
-- (markRead, markAllRead, the hidden "matches you" notices). A new column on
-- notifications is not writable by signed-in users until it is added to this
-- grant. Notices are written only by security-definer functions, triggers and
-- the server key, none of which this touches; the trigger still guards the
-- other columns against them.

revoke update on public.notifications from anon, authenticated;
grant update (read_at) on public.notifications to authenticated;
