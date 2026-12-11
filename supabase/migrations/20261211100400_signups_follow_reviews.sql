-- Sign-up emails follow the "Profiles to review" switch.
--
-- Settings shows one switch for sign-ups and profiles sent for review. A
-- company_created email now goes to an admin exactly as a profile-review
-- email does: their `reviews` switch is on and they hold the reviews
-- permission.
--
-- The choice is made in admin_email_group(), which both enqueue_admin_email()
-- (who gets a new email) and skip_unwanted_admin_emails() (what still waiting
-- is skipped) read, so the two cannot disagree. Only the company_created line
-- changes. The `signups` column stays, unused, and set_admin_email_preference
-- still accepts 'signups' so a page still open on the old switch keeps working.

create or replace function public.admin_email_group(event_kind text)
returns text
language sql
immutable
as $$
  select case
    when event_kind in ('company_created', 'profile_submitted', 'profile_resubmitted') then 'reviews'
    when event_kind = 'rfq_published' then 'rfqs'
    when event_kind in ('withdrawal_requested', 'payout_failed', 'refund_failed') then 'money'
  end;
$$;
