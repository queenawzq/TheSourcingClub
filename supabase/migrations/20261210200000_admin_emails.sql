-- ============================================================================
-- Emails to platform staff
-- ----------------------------------------------------------------------------
-- Staff have no org, and notifications.org_id is not null references orgs,
-- so nothing in the bell or the company outbox can reach them. This is their
-- own queue: one event per real thing that happened, and one email per
-- platform admin (platform_admins, at the address they sign in with). No
-- preferences: every admin gets every one.
--
--   company_created      a brand or vendor created its company (create_org)
--   profile_submitted    a company finished signup: its profile is in the
--                        verification queue (onboarding_completed_at set)
--   profile_resubmitted  a company sent its profile back for review
--                        (a row in review_resubmission_email_outbox)
--   rfq_published        a brand published a request (published_at set)
--   withdrawal_requested a factory asked to withdraw; staff approve it
--   payout_failed        a payout that did not go: a Wise / PayPal attempt
--                        that failed, a Stripe release or withdrawal that
--                        stopped half-way, a Stripe withdrawal TSC could not fund
--   refund_failed        money TSC still holds because a refund failed: on a
--                        cancelled order, or a refund recorded as full that
--                        Stripe later failed
--
-- The first four are triggers, in the transaction that made the change, and
-- each is keyed so it fires once per real event (a company is created once, a
-- request is published once; a resubmission is keyed by its own time). The
-- trigger swallows its own errors: an email is never worth failing the action.
--
-- The money ones are what staff must act on, read the way the payments board
-- and the overview read them, when the sender runs (queue_admin_attention_emails,
-- called by claim_admin_emails). Some are only staff's after 15 minutes (a
-- Stripe step that never finished), which no trigger can see. Each item is
-- keyed by its own id, so it is emailed once however often it is read.
-- What is already waiting when this is applied is recorded as seen, not sent.
--
-- Messages are not here: since 20261108100000 nothing is held for staff (a
-- flagged message is blocked or delivered at once).
--
-- Companies that are demo or test data (every member on a reserved test
-- domain: example.com, .test, …) are skipped when sent, with the reason.
--
-- Nothing here is readable or writable from a browser. Safe with the live
-- site while applied: new tables, new functions, new triggers.
-- ============================================================================

create table public.admin_email_events (
  id          uuid primary key default gen_random_uuid(),
  kind        text not null check (kind in (
                'company_created', 'profile_submitted', 'profile_resubmitted', 'rfq_published',
                'withdrawal_requested', 'payout_failed', 'refund_failed')),
  -- What makes it one event: a second write of the same key does nothing.
  dedupe_key  text not null unique,
  org_id      uuid references public.orgs (id) on delete cascade,
  subject_id  uuid,
  data        jsonb not null default '{}'::jsonb,
  -- false: recorded as already waiting when this was applied; never emailed.
  notified    boolean not null default true,
  created_at  timestamptz not null default now()
);

alter table public.admin_email_events enable row level security;
revoke all on public.admin_email_events from public, anon, authenticated;
grant select, insert, update, delete on public.admin_email_events to service_role;

create table public.admin_email_outbox (
  id                 uuid primary key default gen_random_uuid(),
  event_id           uuid not null references public.admin_email_events (id) on delete cascade,
  recipient_user_id  uuid not null references auth.users (id) on delete cascade,
  recipient_email    text not null,
  status             text not null default 'pending'
                     check (status in ('pending', 'sending', 'sent', 'failed', 'skipped')),
  attempts           integer not null default 0 check (attempts >= 0),
  next_attempt_at    timestamptz not null default now(),
  claimed_at         timestamptz,
  last_error         text,
  provider_id        text,
  sent_at            timestamptz,
  created_at         timestamptz not null default now(),
  unique (event_id, recipient_user_id)
);

create index admin_email_outbox_due_idx
  on public.admin_email_outbox (next_attempt_at)
  where status in ('pending', 'sending');

alter table public.admin_email_outbox enable row level security;
revoke all on public.admin_email_outbox from public, anon, authenticated;
grant select, insert, update, delete on public.admin_email_outbox to service_role;

-- ---------------------------------------------------------------------------
-- enqueue_admin_email: one event, one row per admin
-- ---------------------------------------------------------------------------
create or replace function public.enqueue_admin_email(
  event_kind text,
  event_key  text,
  target_org uuid,
  subject    uuid,
  details    jsonb default '{}'::jsonb,
  notify     boolean default true
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  event_id uuid;
begin
  insert into public.admin_email_events (kind, dedupe_key, org_id, subject_id, data, notified)
  values (event_kind, event_key, target_org, subject, coalesce(details, '{}'::jsonb), notify)
  on conflict (dedupe_key) do nothing
  returning id into event_id;

  if event_id is null or not notify then
    return event_id;
  end if;

  insert into public.admin_email_outbox (event_id, recipient_user_id, recipient_email)
  select event_id, a.user_id, x.email
    from public.platform_admins a
    join auth.users u on u.id = a.user_id
    left join public.user_profiles p on p.id = a.user_id
   cross join lateral (select coalesce(nullif(btrim(p.email), ''), nullif(btrim(u.email::text), '')) as email) x
   where x.email is not null
  on conflict do nothing;

  return event_id;
end;
$$;

revoke all on function public.enqueue_admin_email(text, text, uuid, uuid, jsonb, boolean) from public, anon, authenticated;
grant execute on function public.enqueue_admin_email(text, text, uuid, uuid, jsonb, boolean) to service_role;

-- ---------------------------------------------------------------------------
-- Triggers: the four events that are a write
-- ---------------------------------------------------------------------------

-- A company was created (create_org; staff cannot create one).
create or replace function public.admin_email_company_created()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.is_demo then
    return new;
  end if;
  begin
    perform public.enqueue_admin_email('company_created', 'company_created:' || new.id, new.id, new.id);
  exception when others then
    raise warning 'admin email for company % was not queued: %', new.id, sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function public.admin_email_company_created() from public, anon, authenticated;

create trigger orgs_admin_email_created
  after insert on public.orgs
  for each row execute function public.admin_email_company_created();

-- A company finished signup: onboarding_completed_at went from empty to set.
-- Not when staff set it by approving an unfinished signup (20261129100000):
-- then nobody sent anything for review.
create or replace function public.admin_email_profile_submitted()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.onboarding_completed_at is null
     or (tg_op = 'UPDATE' and old.onboarding_completed_at is not null)
     or coalesce(current_setting('tsc.staff_approval', true), '') = 'on'
     or public.is_platform_admin() then
    return new;
  end if;
  begin
    perform public.enqueue_admin_email('profile_submitted', 'profile_submitted:' || new.org_id, new.org_id, new.org_id);
  exception when others then
    raise warning 'admin email for profile % was not queued: %', new.org_id, sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function public.admin_email_profile_submitted() from public, anon, authenticated;

create trigger brand_profiles_admin_email_submitted
  after insert or update of onboarding_completed_at on public.brand_profiles
  for each row execute function public.admin_email_profile_submitted();

create trigger factory_profiles_admin_email_submitted
  after insert or update of onboarding_completed_at on public.factory_profiles
  for each row execute function public.admin_email_profile_submitted();

-- A company sent its profile back (resubmit_for_review writes this row; the
-- verification queue reads its time as the submission's).
create or replace function public.admin_email_profile_resubmitted()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  begin
    perform public.enqueue_admin_email(
      'profile_resubmitted',
      'profile_resubmitted:' || new.org_id || ':' || extract(epoch from new.resubmitted_at)::text,
      new.org_id, new.org_id);
  exception when others then
    raise warning 'admin email for resubmission % was not queued: %', new.org_id, sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function public.admin_email_profile_resubmitted() from public, anon, authenticated;

create trigger review_resubmission_admin_email
  after insert on public.review_resubmission_email_outbox
  for each row execute function public.admin_email_profile_resubmitted();

-- A request was published: published_at went from empty to set. It is never
-- cleared again (20261201960000); stamping it again when more vendors are
-- invited is not a new request.
create or replace function public.admin_email_rfq_published()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.published_at is null
     or (tg_op = 'UPDATE' and old.published_at is not null) then
    return new;
  end if;
  begin
    perform public.enqueue_admin_email('rfq_published', 'rfq_published:' || new.id, new.brand_org_id, new.id);
  exception when others then
    raise warning 'admin email for request % was not queued: %', new.id, sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function public.admin_email_rfq_published() from public, anon, authenticated;

create trigger rfqs_admin_email_published
  after insert or update of published_at on public.rfqs
  for each row execute function public.admin_email_rfq_published();

-- ---------------------------------------------------------------------------
-- queue_admin_attention_emails: what is waiting on staff for money
-- ---------------------------------------------------------------------------
-- The payments board's own rules (admin_payment_board, boardSections,
-- admin_overview_metrics, admin_balance_attention), narrowed to what needs a
-- person: a Wise / PayPal attempt that is under way is not a failure, and a
-- Stripe step is staff's only once it has stood unfinished for 15 minutes.
create or replace function public.queue_admin_attention_emails(notify boolean default true)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  item record;
  queued integer := 0;
begin
  for item in
    -- A factory asked to withdraw: staff approve or decline it.
    select 'withdrawal_requested' as kind, 'withdrawal:' || w.id as key, w.org_id as org_id, w.id as subject,
           jsonb_build_object('amount_cents', w.amount_cents, 'currency', w.currency, 'provider', w.provider) as data
      from public.factory_withdrawals w
     where w.status = 'requested'

    union all
    -- A step's payout that did not go: its latest Wise / PayPal attempt
    -- failed, or a Stripe release started and never finished.
    select 'payout_failed', 'payout:' || p.id || ':' || extract(epoch from p.release_requested_at)::text,
           o.factory_org_id, p.id,
           jsonb_build_object('amount_cents', public.payment_factory_cents(p), 'currency', p.currency,
                              'order_number', o.order_number, 'tab', case when attempt.status = 'failed' then 'failed' else 'payout' end)
      from public.order_payments p
      join public.production_orders o on o.id = p.order_id
      left join lateral (
        select x.status from public.provider_payouts x where x.payment_id = p.id
         order by x.created_at desc limit 1
      ) attempt on true
     where p.state = 'confirmed' and p.release_requested_at is not null
       and not exists (select 1 from public.payment_takes t where t.payment_id = p.id and t.status in ('held', 'sent'))
       and (attempt.status = 'failed'
            or (p.stripe_release_started and attempt.status is distinct from 'processing'
                and p.release_requested_at < now() - interval '15 minutes'))

    union all
    -- A Stripe withdrawal that stopped half-way, that TSC's Stripe balance
    -- could not fund, or whose money could not be taken back after Stripe
    -- refused the payout.
    select 'payout_failed', 'stripe-withdrawal:' || s.id, s.org_id, s.id,
           jsonb_build_object('amount_cents', s.usd_cents, 'currency', 'USD', 'tab', 'attention')
      from public.stripe_withdrawals s
     where s.usd_cents is not null
       and ((s.state in ('claimed', 'fee_taken') and s.created_at < now() - interval '15 minutes')
            or (s.state = 'refused' and s.refusal_cause = 'platform_short' and s.created_at > now() - interval '7 days')
            or (s.refusal_cause = 'reversal_failed'
                and exists (select 1 from public.payment_takes t where t.stripe_withdrawal_id = s.id and t.status = 'sent')))

    union all
    -- Money held on a cancelled order whose refund Stripe refused.
    select 'refund_failed', 'refund:' || p.id, o.brand_org_id, p.id,
           jsonb_build_object('amount_cents', p.charged_cents, 'currency', p.currency,
                              'order_number', o.order_number, 'cause', 'cancelled', 'tab', 'failed')
      from public.order_payments p
      join public.production_orders o on o.id = p.order_id
     where p.state in ('confirmed', 'processing') and o.status = 'cancelled' and p.refund_failed_at is not null

    union all
    -- A refund recorded as full that Stripe later failed: TSC still holds
    -- the money. Opened again on a second failure, so keyed by its time.
    select 'refund_failed', 'refund-failure:' || r.id || ':' || extract(epoch from r.failed_at)::text,
           o.brand_org_id, p.id,
           jsonb_build_object('amount_cents', r.amount_cents, 'currency', r.currency,
                              'order_number', o.order_number, 'cause', r.cause, 'tab', 'attention')
      from public.payment_refund_failures r
      join public.order_payments p on p.id = r.payment_id
      join public.production_orders o on o.id = p.order_id
     where r.resolved_at is null
  loop
    if not exists (select 1 from public.admin_email_events e where e.dedupe_key = item.key) then
      perform public.enqueue_admin_email(item.kind, item.key, item.org_id, item.subject, item.data, notify);
      queued := queued + 1;
    end if;
  end loop;
  return queued;
end;
$$;

revoke all on function public.queue_admin_attention_emails(boolean) from public, anon, authenticated;
grant execute on function public.queue_admin_attention_emails(boolean) to service_role;

-- What is already waiting today is not news: recorded, not sent.
select public.queue_admin_attention_emails(false);

-- ---------------------------------------------------------------------------
-- admin_email_test_company: demo and test companies are not emailed about
-- ---------------------------------------------------------------------------
-- A demo company, or one whose every member signs in on a reserved test
-- domain (RFC 2606/6761, the sender's own rule): the seed's companies and the
-- e2e and smoke runs. A company with no members yet is not one.
create or replace function public.admin_email_test_company(target_org uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce((select o.is_demo from public.orgs o where o.id = target_org), false)
      or (exists (select 1 from public.org_members m where m.org_id = target_org)
          and not exists (
            select 1
              from public.org_members m
              join auth.users u on u.id = m.user_id
             where m.org_id = target_org
               and coalesce(u.email::text, '') !~* '@([^@]+\.)?(example\.(com|net|org)|[^@]+\.(test|example|invalid|localhost))$'));
$$;

revoke all on function public.admin_email_test_company(uuid) from public, anon, authenticated;
grant execute on function public.admin_email_test_company(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- claim_admin_emails (service role)
-- ---------------------------------------------------------------------------
-- Reads what is newly waiting on staff for money, skips demo and test
-- companies, then hands the sender up to `max_rows` due emails, marked
-- `sending`, with what it needs to write them. A row stuck in `sending` for
-- 10 minutes is due again; the provider's idempotency key stops a double send.
create or replace function public.claim_admin_emails(max_rows integer default 25)
returns table (
  id               uuid,
  attempts         integer,
  recipient_email  text,
  recipient_name   text,
  kind             text,
  org_id           uuid,
  org_name         text,
  org_type         text,
  vendor_kind      text,
  subject_id       uuid,
  data             jsonb,
  owner_name       text,
  owner_email      text,
  rfq_title        text,
  created_at       timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
#variable_conflict use_column
begin
  begin
    perform public.queue_admin_attention_emails(true);
  exception when others then
    raise warning 'staff payment alerts were not read: %', sqlerrm;
  end;

  update public.admin_email_outbox o
     set status = 'skipped', last_error = 'demo or test company', claimed_at = null
    from public.admin_email_events e
   where e.id = o.event_id
     and o.status = 'pending'
     and o.next_attempt_at <= now()
     and e.org_id is not null
     and public.admin_email_test_company(e.org_id);

  -- A sender that died on its fifth try leaves the row in `sending`: that
  -- is the last try, not one more.
  update public.admin_email_outbox o
     set status = 'failed', claimed_at = null,
         last_error = coalesce(o.last_error, 'the sender stopped while sending')
   where o.status = 'sending'
     and o.claimed_at < now() - interval '10 minutes'
     and o.attempts >= 5;

  return query
  with due as (
    select o.id
      from public.admin_email_outbox o
     where (o.status = 'pending' and o.next_attempt_at <= now())
        or (o.status = 'sending' and o.claimed_at < now() - interval '10 minutes' and o.attempts < 5)
     order by o.next_attempt_at
     limit greatest(1, least(coalesce(max_rows, 25), 100))
     for update skip locked
  ), claimed as (
    update public.admin_email_outbox o
       set status = 'sending', attempts = o.attempts + 1, claimed_at = now()
      from due
     where o.id = due.id
    returning o.*
  )
  select c.id, c.attempts, c.recipient_email, profile.full_name,
         e.kind, e.org_id, org.name, org.type::text, fp.vendor_kind::text,
         e.subject_id, e.data, owner.full_name, owner.email,
         case when e.kind = 'rfq_published' then r.title end,
         e.created_at
    from claimed c
    join public.admin_email_events e on e.id = c.event_id
    left join public.orgs org on org.id = e.org_id
    left join public.factory_profiles fp on fp.org_id = e.org_id
    left join public.rfqs r on e.kind = 'rfq_published' and r.id = e.subject_id
    left join public.user_profiles profile on profile.id = c.recipient_user_id
    left join lateral (
      select coalesce(up.full_name, '') as full_name, u.email::text as email
        from public.org_members om
        join auth.users u on u.id = om.user_id
        left join public.user_profiles up on up.id = om.user_id
       where om.org_id = e.org_id
       order by (om.role = 'owner') desc, om.created_at
       limit 1
    ) owner on e.kind = 'company_created';
end;
$$;

revoke all on function public.claim_admin_emails(integer) from public, anon, authenticated;
grant execute on function public.claim_admin_emails(integer) to service_role;

-- ---------------------------------------------------------------------------
-- finish_admin_email / skip_admin_email (service role)
-- ---------------------------------------------------------------------------
-- A failure waits 5, 10, 20, 40 minutes and gives up after the fifth try,
-- as the company emails do.
create or replace function public.finish_admin_email(
  outbox_id   uuid,
  delivered   boolean,
  provider    text default null,
  error_text  text default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  update public.admin_email_outbox o
     set status = case
                    when delivered then 'sent'
                    when o.attempts >= 5 then 'failed'
                    else 'pending'
                  end,
         sent_at = case when delivered then now() else o.sent_at end,
         provider_id = coalesce(provider, o.provider_id),
         last_error = case when delivered then null else left(error_text, 500) end,
         next_attempt_at = case
                             when delivered then o.next_attempt_at
                             else now() + interval '5 minutes' * power(2, greatest(o.attempts - 1, 0))
                           end,
         claimed_at = null
   where o.id = outbox_id
     and o.status = 'sending';
end;
$$;

revoke all on function public.finish_admin_email(uuid, boolean, text, text) from public, anon, authenticated;
grant execute on function public.finish_admin_email(uuid, boolean, text, text) to service_role;

create or replace function public.skip_admin_email(outbox_id uuid, reason text)
returns void
language sql
security definer
set search_path = public, pg_temp
as $$
  update public.admin_email_outbox
     set status = 'skipped', last_error = left(reason, 500), claimed_at = null
   where id = outbox_id
     and status = 'sending';
$$;

revoke all on function public.skip_admin_email(uuid, text) from public, anon, authenticated;
grant execute on function public.skip_admin_email(uuid, text) to service_role;
