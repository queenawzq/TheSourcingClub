-- ============================================================================
-- Order disputes: a case per order, on top of the step dispute
-- ----------------------------------------------------------------------------
-- Queena's dispute flow (Nov 27 call; Youssef's decisions, Nov 29). Either
-- side opens one case per order from the order's menu, the other side answers,
-- either side proposes a solution and the other accepts, counters or declines;
-- staff ask for a response, record a resolution and confirm completion.
--
-- One dispute system: the step dispute of 20261011000100 (a milestone update
-- of kind 'dispute') is now the opening statement of a case that names a step,
-- and initiate_milestone_dispute() opens a case.
--
-- Money: only the disputed money is held (John, Nov 27). A case holds the
-- money of the step it names (or, for "Whole order", of every step on that
-- order) while it is still with TSC: funded and not approved, or approved and
-- still in the factory's balance. Money a withdrawal already took, or that was
-- paid out, is not held. Nothing on any other order, no account is paused, the
-- brand is not restricted. The hold ends when staff mark the case resolved.
-- Bank chargebacks (order_payments.disputed_at) are untouched and separate.
--
-- Every write goes through a security definer function that checks the
-- caller first. The tables are read-only for signed-in users; RLS lets the
-- two companies on the order and staff read them.
--
-- Safe with the live site while applied: new tables, a new nullable column on
-- documents, replaced functions with unchanged signatures.
-- ============================================================================

create sequence if not exists public.order_dispute_number_seq start 1;

create table public.order_disputes (
  id uuid primary key default gen_random_uuid(),
  case_number text not null unique
    default ('DSP-' || lpad(nextval('public.order_dispute_number_seq')::text, 5, '0')),
  order_id uuid not null references public.production_orders(id) on delete cascade,
  -- null: "Whole order".
  milestone_id uuid references public.order_milestones(id) on delete set null,
  opened_by_org_id uuid not null references public.orgs(id) on delete cascade,
  opened_by_user_id uuid references auth.users(id) on delete set null,
  reason text not null check (reason in (
    'Quality or workmanship', 'Delivery delay', 'Items missing or incorrect',
    'Payment or release issue', 'Requirements or scope changed',
    'Communication breakdown', 'Other')),
  details text not null check (char_length(btrim(details)) between 1 and 4000),
  desired text not null check (desired in (
    'Rework or replacement', 'Revised delivery date', 'Partial refund', 'Full refund',
    'Payment review', 'Help reaching an agreement', 'Other')),
  -- "Amount in question": shown, never used to split the hold.
  amount_cents bigint check (amount_cents is null or amount_cents > 0),
  currency text not null default 'USD',
  status text not null default 'awaiting_response' check (status in (
    'awaiting_response', 'awaiting_solution_response', 'ready_for_review',
    'awaiting_completion', 'resolved')),
  pending_org_ids uuid[] not null default '{}',
  response_due_on date,
  resolution text,
  decision text,
  decision_amount_cents bigint,
  agreed_due_on date,
  agreement_proposal_id uuid,
  completion_note text,
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id) on delete set null,
  opening_update_id uuid references public.milestone_updates(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
comment on table public.order_disputes is
  'A dispute case on a production order (Queena''s flow, Nov 27). Written only by the dispute functions; read by both companies on the order and staff.';

-- One case not resolved per order.
create unique index order_disputes_one_open
  on public.order_disputes (order_id) where status <> 'resolved';
create index order_disputes_status on public.order_disputes (status, updated_at desc);

create table public.order_dispute_proposals (
  id uuid primary key default gen_random_uuid(),
  dispute_id uuid not null references public.order_disputes(id) on delete cascade,
  seq int not null,
  by_org_id uuid not null references public.orgs(id) on delete cascade,
  to_org_id uuid not null references public.orgs(id) on delete cascade,
  by_user_id uuid references auth.users(id) on delete set null,
  outcome text not null check (outcome in (
    'Rework or replacement', 'Revised delivery date', 'Partial refund', 'Full refund',
    'Payment release', 'Cancel order by agreement', 'Other')),
  details text not null check (char_length(btrim(details)) between 1 and 4000),
  amount_cents bigint check (amount_cents is null or amount_cents > 0),
  due_on date,
  status text not null default 'pending' check (status in (
    'pending', 'superseded', 'accepted', 'declined', 'closed_by_tsc')),
  response_note text,
  responded_by_org_id uuid references public.orgs(id) on delete set null,
  responded_by_user_id uuid references auth.users(id) on delete set null,
  responded_at timestamptz,
  created_at timestamptz not null default now(),
  unique (dispute_id, seq)
);
create unique index order_dispute_proposals_one_pending
  on public.order_dispute_proposals (dispute_id) where status = 'pending';

alter table public.order_disputes
  add constraint order_disputes_agreement_fk
  foreign key (agreement_proposal_id) references public.order_dispute_proposals(id) on delete set null;

create table public.order_dispute_events (
  id uuid primary key default gen_random_uuid(),
  dispute_id uuid not null references public.order_disputes(id) on delete cascade,
  kind text not null check (kind in (
    'opened', 'response', 'request', 'proposal', 'counter', 'accepted', 'declined',
    'resolution', 'completed')),
  -- null: TSC (staff).
  actor_org_id uuid references public.orgs(id) on delete set null,
  actor_user_id uuid references auth.users(id) on delete set null,
  body text,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index order_dispute_events_dispute on public.order_dispute_events (dispute_id, created_at);

-- Evidence is an ordinary private document (kind 'milestone_update', stored
-- under the order like a step photo, so the order parties' storage policy
-- already serves it), linked to the case event it was sent with.
alter table public.documents
  add column if not exists dispute_event_id uuid references public.order_dispute_events(id) on delete set null;
create index if not exists documents_dispute_event on public.documents (dispute_event_id) where dispute_event_id is not null;

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

create or replace function public.can_see_dispute(target_dispute uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.order_disputes d
     where d.id = target_dispute
       and (public.is_order_party(d.order_id) or public.is_platform_admin()));
$$;
revoke all on function public.can_see_dispute(uuid) from public, anon;
grant execute on function public.can_see_dispute(uuid) to authenticated;

alter table public.order_disputes enable row level security;
alter table public.order_dispute_proposals enable row level security;
alter table public.order_dispute_events enable row level security;

create policy order_disputes_read on public.order_disputes
  for select to authenticated
  using (public.is_order_party(order_id) or public.is_platform_admin());
create policy order_dispute_proposals_read on public.order_dispute_proposals
  for select to authenticated
  using (public.can_see_dispute(dispute_id));
create policy order_dispute_events_read on public.order_dispute_events
  for select to authenticated
  using (public.can_see_dispute(dispute_id));

-- Read only: the functions own every write (the 066 lesson: the stack's
-- default privileges grant writes on a new table, so they are revoked).
revoke all on public.order_disputes, public.order_dispute_proposals, public.order_dispute_events
  from public, anon, authenticated;
grant select on public.order_disputes, public.order_dispute_proposals, public.order_dispute_events
  to authenticated;
revoke all on sequence public.order_dispute_number_seq from public, anon, authenticated;

create policy documents_dispute_read on public.documents
  for select to authenticated
  using (dispute_event_id is not null and exists (
    select 1 from public.order_dispute_events e
     where e.id = documents.dispute_event_id and public.can_see_dispute(e.dispute_id)));

alter publication supabase_realtime add table public.order_disputes;
alter publication supabase_realtime add table public.order_dispute_proposals;
alter publication supabase_realtime add table public.order_dispute_events;

-- A file joins a case only through the dispute functions.
create or replace function public.documents_dispute_link_guard()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if (case when tg_op = 'INSERT' then new.dispute_event_id is not null
           else new.dispute_event_id is distinct from old.dispute_event_id end)
     and coalesce(current_setting('tsc.dispute_link', true), '') <> 'on' then
    raise exception 'a file can only be added to a dispute as it is sent' using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function public.documents_dispute_link_guard() from public, anon, authenticated;
create trigger documents_dispute_link_guard
  before insert or update of dispute_event_id on public.documents
  for each row execute function public.documents_dispute_link_guard();

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- n business days (Mon–Fri) after a day: the preview's responseDeadline().
create or replace function public.dispute_business_days_after(start_day date, n int)
returns date
language plpgsql
immutable
set search_path = public, pg_temp
as $$
declare
  d date := start_day;
  left_days int := n;
begin
  while left_days > 0 loop
    d := d + 1;
    if extract(isodow from d) < 6 then
      left_days := left_days - 1;
    end if;
  end loop;
  return d;
end;
$$;

-- The money of this payment is held by an open case: one on its step, or on
-- the whole order. Only money still with TSC is affected, because every
-- caller asks about money it is about to approve, release or withdraw.
create or replace function public.payment_case_held(p public.order_payments)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.order_disputes d
     where d.order_id = p.order_id and d.status <> 'resolved'
       and (d.milestone_id is null or d.milestone_id = p.milestone_id));
$$;
revoke all on function public.payment_case_held(public.order_payments) from public, anon, authenticated;

-- Approving this step would release disputed money (or settle the step the
-- case is about) before the two sides agree or staff decide. Once a solution
-- is agreed or recorded (Awaiting completion) the brand approves as usual;
-- the money still waits in the balance until the case is resolved.
create or replace function public.milestone_case_blocks_approval(m public.order_milestones)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.order_disputes d
     where d.order_id = m.order_id
       and d.status not in ('awaiting_completion', 'resolved')
       and (d.milestone_id = m.id or (d.milestone_id is null and m.kind = 'approval_and_payment')));
$$;
revoke all on function public.milestone_case_blocks_approval(public.order_milestones) from public, anon, authenticated;

-- "Partial refund · $300.00": the outcome line in notifications.
create or replace function public.dispute_outcome_line(outcome text, amount bigint, currency text)
returns text
language sql
immutable
set search_path = public, pg_temp
as $$
  select outcome || coalesce(' · ' || public.format_money(amount, coalesce(currency, 'USD')), '');
$$;
revoke all on function public.dispute_outcome_line(text, bigint, text) from public, anon, authenticated;

create or replace function public.dispute_notify(
  target_org uuid, kind text, d public.order_disputes, title text, body text, extra jsonb default '{}'::jsonb)
returns void
language sql
security definer
set search_path = public, pg_temp
as $$
  insert into public.notifications (org_id, kind, subject_type, subject_id, order_id, title, body, data)
  values (target_org, kind, 'order', d.order_id, d.order_id, title, nullif(btrim(coalesce(body, '')), ''),
          jsonb_build_object('dispute_id', d.id, 'case_number', d.case_number) || coalesce(extra, '{}'::jsonb));
$$;
revoke all on function public.dispute_notify(uuid, text, public.order_disputes, text, text, jsonb) from public, anon, authenticated;

-- Links the caller's own uploaded evidence to a case event.
create or replace function public.dispute_attach(ev public.order_dispute_events, acting_org uuid, document_ids uuid[])
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  doc public.documents;
  d uuid;
  n int := 0;
  o_id uuid;
  real_type text;
  real_size bigint;
begin
  select order_id into o_id from public.order_disputes where id = ev.dispute_id;
  foreach d in array coalesce(document_ids, '{}') loop
    n := n + 1;
    if n > 8 then
      raise exception 'Add up to 8 supporting files.' using errcode = '22023', hint = 'dispute_files';
    end if;
    select * into doc from public.documents where id = d for update;
    if not found then
      raise exception 'one of those files does not exist' using errcode = 'P0002';
    end if;
    if doc.org_id <> acting_org then
      raise exception 'you can only attach your own files' using errcode = '42501';
    end if;
    if doc.kind <> 'milestone_update' or doc.bucket <> 'org-private'
       or split_part(doc.storage_path, '/', 3) <> o_id::text then
      raise exception 'that file was not uploaded as evidence for this order' using errcode = '22023';
    end if;
    -- Her list: PDF, JPG, PNG, WebP, MP4, MOV, 20 MB each. Read from what
    -- storage itself recorded for the upload, never the documents row alone
    -- (its type and size are the browser's words).
    select coalesce(s.metadata ->> 'mimetype', ''), coalesce((s.metadata ->> 'size')::bigint, 0)
      into real_type, real_size
      from storage.objects s where s.bucket_id = doc.bucket and s.name = doc.storage_path;
    if not found then
      raise exception 'that file has not finished uploading' using errcode = '22023', hint = 'dispute_files';
    end if;
    if real_type not in ('application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime')
       or coalesce(doc.mime_type, '') <> real_type
       or real_size <= 0 or real_size > 20 * 1024 * 1024 then
      raise exception 'Use non-empty PDF, JPG, PNG, WebP, MP4 or MOV files, up to 20 MB each.'
        using errcode = '22023', hint = 'dispute_files';
    end if;
    if doc.milestone_update_id is not null or doc.dispute_event_id is not null
       or doc.message_id is not null then
      raise exception 'that file is already attached' using errcode = '22023';
    end if;
    perform set_config('tsc.dispute_link', 'on', true);
    update public.documents set dispute_event_id = ev.id where id = d;
    perform set_config('tsc.dispute_link', 'off', true);
  end loop;
end;
$$;
revoke all on function public.dispute_attach(public.order_dispute_events, uuid, uuid[]) from public, anon, authenticated;

-- The caller acts for one of the order's two companies. A person in both
-- (the demo switcher) names which one.
create or replace function public.dispute_side(o public.production_orders, acting_org uuid)
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if acting_org is null or not public.is_org_member(acting_org)
     or acting_org not in (o.brand_org_id, o.factory_org_id) then
    raise exception 'only the brand or the factory on this order can do this'
      using errcode = '42501', hint = 'dispute_not_party';
  end if;
  return case when acting_org = o.brand_org_id then 'brand' else 'factory' end;
end;
$$;
revoke all on function public.dispute_side(public.production_orders, uuid) from public, anon, authenticated;

-- Her receiveResponse() status rule, with G17: only the side that answers
-- leaves the pending list.
create or replace function public.dispute_settled_status(d public.order_disputes)
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select case
    when d.status = 'resolved' then 'resolved'
    when exists (select 1 from public.order_dispute_proposals p
                  where p.dispute_id = d.id and p.status = 'pending') then 'awaiting_solution_response'
    when cardinality(d.pending_org_ids) > 0 then 'awaiting_response'
    when d.resolution is not null then 'awaiting_completion'
    else 'ready_for_review'
  end;
$$;
revoke all on function public.dispute_settled_status(public.order_disputes) from public, anon, authenticated;

create or replace function public.dispute_money_outcome(outcome text)
returns boolean
language sql
immutable
as $$
  select outcome in ('Partial refund', 'Full refund', 'Payment release', 'Cancel order by agreement');
$$;
revoke all on function public.dispute_money_outcome(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- The two companies
-- ---------------------------------------------------------------------------

create or replace function public.open_order_dispute(
  target_order uuid,
  acting_org uuid,
  target_milestone uuid,
  reason text,
  details text,
  desired text,
  amount_cents bigint default null,
  document_ids uuid[] default '{}'
)
returns public.order_disputes
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  o public.production_orders;
  m public.order_milestones;
  d public.order_disputes;
  ev public.order_dispute_events;
  u public.milestone_updates;
  side text;
  other_org uuid;
  opener_name text;
  total bigint;
begin
  select * into o from public.production_orders where id = target_order for update;
  if not found or not public.is_order_party(o.id) then
    raise exception 'only the brand or the factory on this order can do this'
      using errcode = '42501', hint = 'dispute_not_party';
  end if;
  side := public.dispute_side(o, acting_org);
  other_org := case when side = 'brand' then o.factory_org_id else o.brand_org_id end;

  if o.status <> 'active' then
    raise exception 'this order is %, so a dispute cannot be opened', o.status
      using errcode = '22023', hint = 'dispute_state';
  end if;
  if exists (select 1 from public.order_disputes x where x.order_id = o.id and x.status <> 'resolved') then
    raise exception 'A dispute is already open on this order.' using errcode = '22023', hint = 'dispute_open_exists';
  end if;
  if target_milestone is not null then
    select * into m from public.order_milestones where id = target_milestone;
    if not found or m.order_id <> o.id then
      raise exception 'that step is not on this order' using errcode = '22023', hint = 'dispute_state';
    end if;
    if m.state = 'cancelled' then
      raise exception 'that step is cancelled' using errcode = '22023', hint = 'dispute_state';
    end if;
  end if;
  if coalesce(reason, '') = '' then
    raise exception 'Select a reason for the dispute.' using errcode = '22023', hint = 'dispute_reason';
  end if;
  if char_length(btrim(coalesce(details, ''))) = 0 then
    raise exception 'Describe what happened.' using errcode = '22023', hint = 'dispute_details';
  end if;
  if char_length(btrim(details)) > 4000 then
    raise exception 'Keep the description under 4,000 characters.' using errcode = '22023', hint = 'dispute_details';
  end if;
  if coalesce(desired, '') = '' then
    raise exception 'Select your preferred outcome.' using errcode = '22023', hint = 'dispute_desired';
  end if;
  select s.total_cents into total from public.production_order_summary s where s.id = o.id;
  if amount_cents is not null and (amount_cents <= 0 or amount_cents > coalesce(total, 0)) then
    raise exception 'Enter an amount between $0.01 and %, with up to 2 decimal places.',
      public.format_money(coalesce(total, 0), o.currency) using errcode = '22023', hint = 'dispute_amount';
  end if;

  insert into public.order_disputes
    (order_id, milestone_id, opened_by_org_id, opened_by_user_id, reason, details, desired,
     amount_cents, currency, status, pending_org_ids, response_due_on)
  values
    (o.id, target_milestone, acting_org, auth.uid(), reason, btrim(details), desired,
     amount_cents, o.currency, 'awaiting_response', array[other_org],
     public.dispute_business_days_after(current_date, 2))
  returning * into d;

  -- The step's own record keeps saying a dispute was opened on it.
  if target_milestone is not null then
    insert into public.milestone_updates (milestone_id, author_org_id, kind, body, created_by)
    values (m.id, acting_org, 'dispute', btrim(details), auth.uid())
    returning * into u;
    update public.order_disputes set opening_update_id = u.id where id = d.id returning * into d;
  end if;

  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body, data)
  values (d.id, 'opened', acting_org, auth.uid(), null,
          jsonb_build_object('reason', reason, 'step', coalesce(m.title, 'Whole order')))
  returning * into ev;
  perform public.dispute_attach(ev, acting_org, document_ids);

  select name into opener_name from public.orgs where id = acting_org;
  perform public.dispute_notify(other_org, 'dispute_opened', d,
    format('%s opened a dispute on %s', opener_name, o.order_number),
    format('%s · Respond by %s', reason, to_char(d.response_due_on, 'Mon FMDD')),
    jsonb_build_object('due_on', d.response_due_on));
  return d;
end;
$$;
revoke all on function public.open_order_dispute(uuid, uuid, uuid, text, text, text, bigint, uuid[]) from public, anon;
grant execute on function public.open_order_dispute(uuid, uuid, uuid, text, text, text, bigint, uuid[]) to authenticated;

-- The brand's existing step "Dispute" opens a case on that step.
create or replace function public.initiate_milestone_dispute(
  target_milestone uuid,
  reason text,
  document_ids uuid[] default '{}'
)
returns public.milestone_updates
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  m public.order_milestones;
  o public.production_orders;
  d public.order_disputes;
  u public.milestone_updates;
begin
  select * into m from public.order_milestones where id = target_milestone;
  if not found then
    raise exception 'milestone not found' using errcode = 'P0002';
  end if;
  select * into o from public.production_orders where id = m.order_id;
  if not public.is_org_member(o.brand_org_id) then
    raise exception 'only the brand on this order can initiate a dispute' using errcode = '42501';
  end if;
  -- Disputing a step from the step itself stays Approve samples (20261104100000).
  perform public.require_org_permission(o.brand_org_id, 'approve');
  if length(btrim(coalesce(reason, ''))) = 0 then
    raise exception 'a dispute needs a reason' using errcode = '22023';
  end if;
  d := public.open_order_dispute(o.id, o.brand_org_id, m.id, 'Other', reason,
                                 'Help reaching an agreement', null, document_ids);
  select * into u from public.milestone_updates where id = d.opening_update_id;
  return u;
end;
$$;
revoke all on function public.initiate_milestone_dispute(uuid, text, uuid[]) from public, anon;
grant execute on function public.initiate_milestone_dispute(uuid, text, uuid[]) to authenticated;

create or replace function public.respond_to_order_dispute(
  target_dispute uuid,
  acting_org uuid,
  body text,
  document_ids uuid[] default '{}'
)
returns public.order_disputes
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  d public.order_disputes;
  o public.production_orders;
  ev public.order_dispute_events;
  side text;
  other_org uuid;
  who text;
begin
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found or not public.is_order_party(d.order_id) then
    raise exception 'only the brand or the factory on this order can do this'
      using errcode = '42501', hint = 'dispute_not_party';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  side := public.dispute_side(o, acting_org);
  other_org := case when side = 'brand' then o.factory_org_id else o.brand_org_id end;
  if d.status = 'resolved' then
    raise exception 'This case is resolved.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(body, ''))) < 20 then
    raise exception 'Write at least 20 characters.' using errcode = '22023', hint = 'dispute_short';
  end if;
  if char_length(btrim(body)) > 4000 then
    raise exception 'Keep the description under 4,000 characters.' using errcode = '22023', hint = 'dispute_details';
  end if;

  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body)
  values (d.id, 'response', acting_org, auth.uid(), btrim(body))
  returning * into ev;
  perform public.dispute_attach(ev, acting_org, document_ids);

  -- Only the side that answers leaves the pending list.
  d.pending_org_ids := array_remove(d.pending_org_ids, acting_org);
  update public.order_disputes
     set pending_org_ids = d.pending_org_ids,
         response_due_on = case when cardinality(d.pending_org_ids) > 0 then d.response_due_on end,
         status = public.dispute_settled_status(d),
         updated_at = now()
   where id = d.id
  returning * into d;

  select name into who from public.orgs where id = acting_org;
  perform public.dispute_notify(other_org, 'dispute_response', d,
    format('%s replied on %s', who, o.order_number), null);
  return d;
end;
$$;
revoke all on function public.respond_to_order_dispute(uuid, uuid, text, uuid[]) from public, anon;
grant execute on function public.respond_to_order_dispute(uuid, uuid, text, uuid[]) to authenticated;

create or replace function public.propose_dispute_solution(
  target_dispute uuid,
  acting_org uuid,
  outcome text,
  details text,
  amount_cents bigint default null,
  due_on date default null
)
returns public.order_dispute_proposals
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  d public.order_disputes;
  o public.production_orders;
  pend public.order_dispute_proposals;
  p public.order_dispute_proposals;
  side text;
  other_org uuid;
  who text;
  total bigint;
  next_seq int;
begin
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found or not public.is_order_party(d.order_id) then
    raise exception 'only the brand or the factory on this order can do this'
      using errcode = '42501', hint = 'dispute_not_party';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  side := public.dispute_side(o, acting_org);
  other_org := case when side = 'brand' then o.factory_org_id else o.brand_org_id end;
  if d.status = 'resolved' or d.resolution is not null then
    raise exception 'This case already has a recorded resolution.' using errcode = '22023', hint = 'dispute_state';
  end if;
  select * into pend from public.order_dispute_proposals
   where dispute_id = d.id and status = 'pending' for update;
  if found and pend.to_org_id <> acting_org then
    raise exception 'Wait for the other party to respond to your proposal.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if coalesce(outcome, '') = '' or char_length(btrim(coalesce(details, ''))) = 0 then
    raise exception 'Select a solution and describe the proposed actions.' using errcode = '22023', hint = 'dispute_details';
  end if;
  select s.total_cents into total from public.production_order_summary s where s.id = o.id;
  if amount_cents is not null and (amount_cents <= 0 or amount_cents > coalesce(total, 0)) then
    raise exception 'Enter an amount between $0.01 and %.', public.format_money(coalesce(total, 0), o.currency)
      using errcode = '22023', hint = 'dispute_amount';
  end if;

  if pend.id is not null then
    update public.order_dispute_proposals set status = 'superseded' where id = pend.id;
  end if;
  select coalesce(max(seq), 0) + 1 into next_seq from public.order_dispute_proposals where dispute_id = d.id;
  insert into public.order_dispute_proposals
    (dispute_id, seq, by_org_id, to_org_id, by_user_id, outcome, details, amount_cents, due_on)
  values (d.id, next_seq, acting_org, other_org, auth.uid(), outcome, btrim(details), amount_cents, due_on)
  returning * into p;

  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body, data)
  values (d.id, case when pend.id is not null then 'counter' else 'proposal' end, acting_org, auth.uid(),
          btrim(details),
          jsonb_strip_nulls(jsonb_build_object('proposal_id', p.id, 'outcome', outcome,
            'amount_cents', amount_cents, 'due_on', due_on)));

  -- A proposal answers the proposer's own pending request, never the other side's.
  d.pending_org_ids := array_remove(d.pending_org_ids, acting_org);
  update public.order_disputes
     set pending_org_ids = d.pending_org_ids,
         response_due_on = case when cardinality(d.pending_org_ids) > 0 then d.response_due_on end,
         status = 'awaiting_solution_response',
         updated_at = now()
   where id = d.id
  returning * into d;

  select name into who from public.orgs where id = acting_org;
  perform public.dispute_notify(other_org, 'dispute_solution_proposed', d,
    format('%s made an offer on %s', who, o.order_number),
    public.dispute_outcome_line(outcome, amount_cents, o.currency),
    jsonb_build_object('proposal_id', p.id));
  return p;
end;
$$;
revoke all on function public.propose_dispute_solution(uuid, uuid, text, text, bigint, date) from public, anon;
grant execute on function public.propose_dispute_solution(uuid, uuid, text, text, bigint, date) to authenticated;

create or replace function public.answer_dispute_solution(
  target_proposal uuid,
  acting_org uuid,
  answer text,
  reason text default null
)
returns public.order_disputes
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  p public.order_dispute_proposals;
  d public.order_disputes;
  o public.production_orders;
  side text;
  who text;
  line text;
begin
  select * into p from public.order_dispute_proposals where id = target_proposal;
  if not found or not public.can_see_dispute(p.dispute_id) then
    raise exception 'only the brand or the factory on this order can do this'
      using errcode = '42501', hint = 'dispute_not_party';
  end if;
  -- The case first, then the proposal: the same order as staff's resolution,
  -- so an acceptance and a resolution never both land.
  select * into d from public.order_disputes where id = p.dispute_id for update;
  select * into p from public.order_dispute_proposals where id = target_proposal for update;
  select * into o from public.production_orders where id = d.order_id;
  side := public.dispute_side(o, acting_org);
  if d.status = 'resolved' or d.resolution is not null then
    raise exception 'This case already has a recorded resolution.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if p.status <> 'pending' then
    raise exception 'This proposal is no longer awaiting a response.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if p.to_org_id <> acting_org then
    raise exception 'Only the other party can respond to this proposal.' using errcode = '42501', hint = 'dispute_not_party';
  end if;
  if answer not in ('accepted', 'declined') then
    raise exception 'Select an answer.' using errcode = '22023', hint = 'dispute_state';
  end if;
  select name into who from public.orgs where id = acting_org;

  if answer = 'declined' then
    if char_length(btrim(coalesce(reason, ''))) = 0 then
      raise exception 'Explain why this solution does not work for you.' using errcode = '22023', hint = 'dispute_reason';
    end if;
    update public.order_dispute_proposals
       set status = 'declined', response_note = btrim(reason), responded_by_org_id = acting_org,
           responded_by_user_id = auth.uid(), responded_at = now()
     where id = p.id;
    insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body, data)
    values (d.id, 'declined', acting_org, auth.uid(), btrim(reason), jsonb_build_object('proposal_id', p.id));
    update public.order_disputes
       set status = case when cardinality(pending_org_ids) > 0 then 'awaiting_response' else 'ready_for_review' end,
           updated_at = now()
     where id = d.id
    returning * into d;
    perform public.dispute_notify(p.by_org_id, 'dispute_solution_declined', d,
      format('%s declined the offer on %s', who, o.order_number), left(btrim(reason), 160),
      jsonb_build_object('proposal_id', p.id));
    return d;
  end if;

  -- Accepting commits the company: existing permissions only.
  if side = 'brand' then
    perform public.require_org_permission(acting_org, 'approve');
    if public.dispute_money_outcome(p.outcome) then
      perform public.require_org_permission(acting_org, 'releaseFunds');
    end if;
  else
    perform public.require_org_permission(acting_org, 'rfqFlow');
  end if;

  update public.order_dispute_proposals
     set status = 'accepted', responded_by_org_id = acting_org, responded_by_user_id = auth.uid(),
         responded_at = now()
   where id = p.id;
  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body, data)
  values (d.id, 'accepted', acting_org, auth.uid(), null,
          jsonb_build_object('proposal_id', p.id, 'outcome', p.outcome));
  update public.order_disputes
     set status = 'awaiting_completion', resolution = p.outcome, decision = p.details,
         decision_amount_cents = p.amount_cents, agreed_due_on = p.due_on,
         agreement_proposal_id = p.id, pending_org_ids = '{}', response_due_on = null,
         updated_at = now()
   where id = d.id
  returning * into d;

  line := public.dispute_outcome_line(p.outcome, p.amount_cents, o.currency);
  perform public.dispute_notify(o.brand_org_id, 'dispute_solution_accepted', d,
    format('%s dispute: %s', o.order_number, line), 'Awaiting completion');
  perform public.dispute_notify(o.factory_org_id, 'dispute_solution_accepted', d,
    format('%s dispute: %s', o.order_number, line), 'Awaiting completion');
  return d;
end;
$$;
revoke all on function public.answer_dispute_solution(uuid, uuid, text, text) from public, anon;
grant execute on function public.answer_dispute_solution(uuid, uuid, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Staff
-- ---------------------------------------------------------------------------

create or replace function public.admin_dispute_request_response(
  target_dispute uuid,
  recipients text,     -- 'both' | 'brand' | 'factory'
  business_days int,
  body text
)
returns public.order_disputes
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  d public.order_disputes;
  o public.production_orders;
  orgs_asked uuid[];
  r uuid;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may do this' using errcode = '42501';
  end if;
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found then
    raise exception 'case not found' using errcode = 'P0002';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  if public.is_org_member(o.brand_org_id) or public.is_org_member(o.factory_org_id) then
    raise exception 'staff cannot handle a case of a company they belong to' using errcode = '42501';
  end if;
  if d.status = 'resolved' then
    raise exception 'This case is resolved.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if business_days not in (2, 3, 5) then
    raise exception 'Choose a reply time.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(body, ''))) < 10 then
    raise exception 'Describe what you need.' using errcode = '22023', hint = 'dispute_need';
  end if;
  orgs_asked := case recipients
    when 'both' then array[o.brand_org_id, o.factory_org_id]
    when 'brand' then array[o.brand_org_id]
    when 'factory' then array[o.factory_org_id] end;
  if orgs_asked is null then
    raise exception 'Choose who should respond.' using errcode = '22023', hint = 'dispute_state';
  end if;

  update public.order_disputes
     set pending_org_ids = orgs_asked,
         response_due_on = public.dispute_business_days_after(current_date, business_days),
         status = 'awaiting_response',
         updated_at = now()
   where id = d.id
  returning * into d;
  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body, data)
  values (d.id, 'request', null, auth.uid(), btrim(body),
          jsonb_build_object('recipients', to_jsonb(orgs_asked), 'due_on', d.response_due_on));
  foreach r in array orgs_asked loop
    perform public.dispute_notify(r, 'dispute_response_requested', d,
      format('Our team asked for your response on %s', o.order_number),
      format('Respond by %s', to_char(d.response_due_on, 'Mon FMDD')),
      jsonb_build_object('due_on', d.response_due_on));
  end loop;
  return d;
end;
$$;
revoke all on function public.admin_dispute_request_response(uuid, text, int, text) from public, anon;
grant execute on function public.admin_dispute_request_response(uuid, text, int, text) to authenticated;

create or replace function public.admin_record_dispute_resolution(
  target_dispute uuid,
  outcome text,
  details text,
  amount_cents bigint default null
)
returns public.order_disputes
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  d public.order_disputes;
  o public.production_orders;
  total bigint;
  line text;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may do this' using errcode = '42501';
  end if;
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found then
    raise exception 'case not found' using errcode = 'P0002';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  if public.is_org_member(o.brand_org_id) or public.is_org_member(o.factory_org_id) then
    raise exception 'staff cannot handle a case of a company they belong to' using errcode = '42501';
  end if;
  if d.status = 'resolved' or d.resolution is not null then
    raise exception 'This case already has a recorded resolution.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if outcome is null or outcome not in ('Rework or replacement', 'Revised delivery date', 'Partial refund agreed',
       'Full refund agreed', 'Release payment agreed', 'Cancel order by agreement', 'No action required') then
    raise exception 'Choose an outcome.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(details, ''))) < 20 then
    raise exception 'Write at least 20 characters.' using errcode = '22023', hint = 'dispute_short';
  end if;
  select s.total_cents into total from public.production_order_summary s where s.id = o.id;
  if amount_cents is not null and (amount_cents <= 0 or amount_cents > coalesce(total, 0)) then
    raise exception 'Enter an amount between $0.01 and %.', public.format_money(coalesce(total, 0), o.currency)
      using errcode = '22023', hint = 'dispute_amount';
  end if;

  update public.order_dispute_proposals set status = 'closed_by_tsc'
   where dispute_id = d.id and status = 'pending';
  update public.order_disputes
     set status = 'awaiting_completion', resolution = admin_record_dispute_resolution.outcome,
         decision = btrim(admin_record_dispute_resolution.details),
         decision_amount_cents = admin_record_dispute_resolution.amount_cents,
         pending_org_ids = '{}', response_due_on = null,
         updated_at = now()
   where id = d.id
  returning * into d;
  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body, data)
  values (d.id, 'resolution', null, auth.uid(), btrim(details),
          jsonb_strip_nulls(jsonb_build_object('outcome', outcome, 'amount_cents', amount_cents)));

  line := public.dispute_outcome_line(outcome, amount_cents, o.currency);
  perform public.dispute_notify(o.brand_org_id, 'dispute_resolution_recorded', d,
    format('%s dispute: %s', o.order_number, line), 'Awaiting completion');
  perform public.dispute_notify(o.factory_org_id, 'dispute_resolution_recorded', d,
    format('%s dispute: %s', o.order_number, line), 'Awaiting completion');
  return d;
end;
$$;
revoke all on function public.admin_record_dispute_resolution(uuid, text, text, bigint) from public, anon;
grant execute on function public.admin_record_dispute_resolution(uuid, text, text, bigint) to authenticated;

create or replace function public.admin_complete_dispute(target_dispute uuid, note text)
returns public.order_disputes
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  d public.order_disputes;
  o public.production_orders;
  line text;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may do this' using errcode = '42501';
  end if;
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found then
    raise exception 'case not found' using errcode = 'P0002';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  if public.is_org_member(o.brand_org_id) or public.is_org_member(o.factory_org_id) then
    raise exception 'staff cannot handle a case of a company they belong to' using errcode = '42501';
  end if;
  -- Pressed twice: the first one closed it.
  if d.status = 'resolved' then
    return d;
  end if;
  if d.resolution is null then
    raise exception 'Record a resolution before confirming completion.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(note, ''))) = 0 then
    raise exception 'Add a completion note and confirm that the agreed actions are complete.'
      using errcode = '22023', hint = 'dispute_note';
  end if;

  update public.order_disputes
     set status = 'resolved', completion_note = btrim(note), resolved_at = now(), resolved_by = auth.uid(),
         pending_org_ids = '{}', response_due_on = null, updated_at = now()
   where id = d.id
  returning * into d;
  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body)
  values (d.id, 'completed', null, auth.uid(), btrim(note));

  line := public.dispute_outcome_line(d.resolution, d.decision_amount_cents, o.currency);
  perform public.dispute_notify(o.brand_org_id, 'dispute_resolved', d,
    format('%s dispute resolved', o.order_number), line);
  perform public.dispute_notify(o.factory_org_id, 'dispute_resolved', d,
    format('%s dispute resolved', o.order_number), line);
  return d;
end;
$$;
revoke all on function public.admin_complete_dispute(uuid, text) from public, anon;
grant execute on function public.admin_complete_dispute(uuid, text) to authenticated;

-- The queue: every case, newest activity first.
create or replace function public.admin_dispute_queue()
returns table (
  id uuid, case_number text, status text, order_id uuid, order_number text, order_title text,
  brand_name text, factory_name text, reason text, step_title text, updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may do this' using errcode = '42501';
  end if;
  return query
    select d.id, d.case_number, d.status, o.id, o.order_number, coalesce(r.title, o.order_number),
           b.name, f.name, d.reason, coalesce(m.title, 'Whole order'),
           greatest(d.updated_at, coalesce((select max(e.created_at) from public.order_dispute_events e
                                              where e.dispute_id = d.id), d.updated_at))
      from public.order_disputes d
      join public.production_orders o on o.id = d.order_id
      join public.orgs b on b.id = o.brand_org_id
      join public.orgs f on f.id = o.factory_org_id
      left join public.rfqs r on r.id = o.rfq_id
      left join public.order_milestones m on m.id = d.milestone_id
     order by 11 desc;
end;
$$;
revoke all on function public.admin_dispute_queue() from public, anon;
grant execute on function public.admin_dispute_queue() to authenticated;

-- Payment handling: the money actions recorded on the order since the case
-- opened (staff carry them out from the existing screens and Stripe).
create or replace function public.admin_dispute_payment_actions(target_dispute uuid)
returns table (kind text, step_title text, amount_cents bigint, currency text, at timestamptz)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  d public.order_disputes;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may do this' using errcode = '42501';
  end if;
  select * into d from public.order_disputes where id = target_dispute;
  if not found then
    raise exception 'case not found' using errcode = 'P0002';
  end if;
  return query
    select x.kind, x.step_title, x.amount_cents, x.currency, x.at from (
      -- What Stripe reports refunded on the step's charge.
      select 'refund_recorded'::text as kind, m.title as step_title,
             (p.refunded_cents)::bigint as amount_cents, p.currency::text as currency,
             coalesce(p.refund_amount_at, p.refunded_at) as at
        from public.order_payments p
        left join public.order_milestones m on m.id = p.milestone_id
       -- refund_amount_at: when the refunded total was last recorded (a partial
       -- refund sets only that one); refunded_at: the older full-refund path.
       where p.order_id = d.order_id and coalesce(p.refund_amount_at, p.refunded_at) >= d.created_at
         and coalesce(p.refunded_cents, 0) > 0
      union all
      -- Approved: released to the factory's balance.
      select 'released', m.title, public.payment_factory_cents(p), p.currency::text, p.release_requested_at
        from public.order_payments p
        left join public.order_milestones m on m.id = p.milestone_id
       where p.order_id = d.order_id and p.release_requested_at >= d.created_at
      union all
      select 'order_cancelled', null, null::bigint, o.currency::text, o.cancelled_at
        from public.production_orders o
       where o.id = d.order_id and o.cancelled_at >= d.created_at
    ) x
    order by x.at;
end;
$$;
revoke all on function public.admin_dispute_payment_actions(uuid) from public, anon;
grant execute on function public.admin_dispute_payment_actions(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- The hold: only the disputed money (each function below is its latest
-- definition with the case hold added next to the chargeback test).
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.payment_claimable(p order_payments)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select p.state = 'confirmed' and p.release_requested_at is not null
     and p.currency = 'USD'
     and p.disputed_at is null
     -- An open dispute case on its step or the whole order (20261129300000).
     and not public.payment_case_held(p)
     and not p.stripe_release_started and p.release_claimed_at is null
     and public.payment_cleared(p)
     and coalesce((select x.status from public.provider_payouts x where x.payment_id = p.id
                     order by x.created_at desc limit 1), '') not in ('processing', 'paid');
$function$;

CREATE OR REPLACE FUNCTION public.per_step_payout_check(p order_payments, factory uuid)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  other bigint;
begin
  -- Under the company lock its callers take, like claim_owed_steps().
  -- What the factory owes TSC must be covered by its OTHER earnings: this
  -- step is what would be sent, so it covers nothing (20261121370000).
  other := (public.owed_reachable(factory) ->> 'any_cents')::bigint
           - case when public.payment_claimable(p)
                  then greatest(public.payment_factory_cents(p) - public.payment_taken_cents(p.id), 0)
                  else 0 end;
  if public.factory_debt_cents(factory) > 0 and other < 0 then
    -- The part not covered (20261121387000).
    raise exception 'the factory owes TSC %', public.format_money(-other, 'USD')
      using errcode = '22023', hint = 'payout_owes_tsc', detail = public.format_money(-other, 'USD');
  end if;
  if p.disputed_at is not null then
    raise exception 'the brand disputed this payment' using errcode = '22023', hint = 'payout_disputed';
  end if;
  -- An open dispute case on its step or the whole order (20261129300000).
  if public.payment_case_held(p) then
    raise exception 'A dispute is open on this payment.' using errcode = '22023', hint = 'payout_dispute_open';
  end if;
  -- Part of it went back to the brand: the factory withdraws the rest from
  -- its balance (a per-step payout pays the whole step). A factory with no
  -- method it can withdraw to does so once it adds one: staff are told which.
  if p.factory_refund_cents > 0 then
    raise exception 'part of this payment was returned to the brand' using errcode = '22023',
      hint = case when public.factory_can_withdraw(factory) then 'payout_refunded' else 'payout_refunded_no_method' end;
  end if;
  if not public.payment_cleared(p) then
    raise exception 'the brand''s payment has not cleared yet' using errcode = '22023', hint = 'payout_not_cleared';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.factory_balance(target_org uuid, target_client uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  r record;
  stripe_on_way bigint := 0;
  fw public.factory_withdrawals;
  out_withdrawals jsonb := '[]'::jsonb;
  fees bigint;
  rest bigint;
  out_rows jsonb := '[]'::jsonb;
  awaiting bigint := 0;
  owed_cleared bigint := 0;
  owed_clearing bigint := 0;
  owed_moving bigint := 0;
  stripe_released bigint := 0;
  other_released bigint := 0;
  taken_open bigint := 0;
  taken_paid bigint := 0;
  stripe_fees bigint := 0;
  disputed bigint := 0;
  next_at timestamptz;
  available bigint;
  pending bigint;
  processing bigint;
  paid_out bigint;
  debt bigint := 0;
  refunded_total bigint := 0;
  refund_part bigint;
begin
  if not (public.is_org_member(target_org) or public.is_platform_admin()) then
    raise exception 'not a member of this company' using errcode = '42501';
  end if;

  -- What a provider kept of a withdrawal it returned (paid or still being
  -- sent) counts like a fee: the factory bears it (20261121385000).
  select coalesce(sum(w.fee_cents) filter (where w.status = 'paid'), 0)
         + coalesce(sum(w.kept_cents) filter (where w.status = 'failed'), 0)
    into fees
    from public.factory_withdrawals w
   where w.org_id = target_org and w.currency = 'USD';
  -- Stripe's payout fee, taken by reversal when the factory withdrew to its
  -- bank (api/_stripe-withdrawals.js), in US cents; a fee given back is not
  -- counted. The same rule the owner's card used to apply on its own.
  select coalesce(sum(s.fee_cents), 0) into stripe_fees
    from public.stripe_withdrawals s
   where s.org_id = target_org and s.state in ('fee_taken', 'paid_out') and s.fee_cents is not null;

  -- Payment by payment (the old pool was turned into takes, 20261121350000).
  for r in
    select p, o.status as order_status,
           public.payment_factory_cents(p) as factory_cents,
           public.payment_factory_base_cents(p) as base_cents,
           (select x.status from public.provider_payouts x where x.payment_id = p.id
             order by x.created_at desc limit 1) as attempt_status,
           -- Held by a withdrawal, less any part refunded since (that part is
           -- in no figure: its row reads Refunded, below).
           coalesce((select sum(t.amount_cents - public.take_refunded_cents(t)) from public.payment_takes t
                      where t.payment_id = p.id and t.status = 'held' and t.road = 'stripe'), 0)::bigint as held_stripe,
           coalesce((select sum(t.amount_cents - public.take_refunded_cents(t)) from public.payment_takes t
                      where t.payment_id = p.id and t.status = 'held' and t.road = 'pool'), 0)::bigint as held_pool,
           coalesce((select sum(t.amount_cents) from public.payment_takes t
                      where t.payment_id = p.id and t.status = 'sent' and t.road = 'stripe'), 0)::bigint as sent_stripe,
           -- The part of that whose Stripe payout is still on its way to the
           -- bank (the same test as the withdrawals' 'on_its_way' below).
           coalesce((select sum(t.amount_cents) from public.payment_takes t
                       join public.stripe_withdrawals s on s.id = t.stripe_withdrawal_id
                      where t.payment_id = p.id and t.status = 'sent' and t.road = 'stripe'
                        and s.state = 'paid_out' and coalesce(s.payout_status, 'pending') not in ('failed', 'canceled')
                        and (s.payout_arrives_on > (now() at time zone 'utc')::date
                             or (s.payout_arrives_on is null and coalesce(s.payout_status, 'pending') in ('pending', 'in_transit')))), 0)::bigint as sent_stripe_on_way,
           coalesce((select sum(t.amount_cents) from public.payment_takes t
                      where t.payment_id = p.id and t.status = 'sent' and t.road = 'pool'), 0)::bigint as sent_pool
      from public.order_payments p
      join public.production_orders o on o.id = p.order_id
     where o.factory_org_id = target_org and p.currency = 'USD'
       and p.state in ('confirmed', 'released')
       and (target_client is null or o.brand_org_id = target_client)
       and not (p.state = 'confirmed' and p.release_requested_at is null and o.status = 'cancelled')
  loop
    -- Refunded to the brand, or a dispute lost, since it was funded: dated
    -- rows of their own, below zero; the step's own row is left as it was.
    -- The figures already count the step at what the factory now earns.
    if r.base_cents > r.factory_cents then
      refund_part := least(r.base_cents, coalesce(round(((r.p).refunded_cents)::numeric * (r.p).amount_cents
                       / nullif(coalesce((r.p).charged_cents, (r.p).amount_received_cents, (r.p).amount_cents), 0))::bigint, 0));
      refund_part := least(refund_part, r.base_cents - r.factory_cents);
      refunded_total := refunded_total + (r.base_cents - r.factory_cents);
      if refund_part > 0 then
        out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'refunded',
          'amount_cents', -refund_part, 'stripe', false, 'cause', 'refund', 'at', (r.p).refund_amount_at));
      end if;
      if r.base_cents - r.factory_cents - refund_part > 0 then
        out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'refunded',
          'amount_cents', -(r.base_cents - r.factory_cents - refund_part), 'stripe', false, 'cause', 'dispute_lost',
          'at', (r.p).dispute_lost_at));
      end if;
    end if;
    -- What withdrawals took.
    if r.held_stripe > 0 then
      taken_open := taken_open + r.held_stripe;
      out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'processing',
        'amount_cents', r.held_stripe, 'stripe', true, 'taken', true));
    end if;
    if r.held_pool > 0 then
      taken_open := taken_open + r.held_pool;
      out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'processing',
        'amount_cents', r.held_pool, 'stripe', false, 'taken', true));
    end if;
    if r.sent_stripe > 0 then
      stripe_released := stripe_released + r.sent_stripe;
      -- Still on its way to the bank: the row says so (its row word "On its
      -- way"); the figures are unchanged (Processing counts the payout below).
      if r.sent_stripe - r.sent_stripe_on_way > 0 then
        out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'paid_out',
          'amount_cents', r.sent_stripe - r.sent_stripe_on_way, 'stripe', true, 'taken', true));
      end if;
      if r.sent_stripe_on_way > 0 then
        out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'on_its_way',
          'amount_cents', r.sent_stripe_on_way, 'stripe', true, 'taken', true));
      end if;
    end if;
    if r.sent_pool > 0 then
      taken_paid := taken_paid + r.sent_pool;
      out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'paid_out',
        'amount_cents', r.sent_pool, 'stripe', false, 'taken', true));
    end if;
    rest := r.factory_cents - r.held_stripe - r.held_pool - r.sent_stripe - r.sent_pool;

    if (r.p).state = 'released' then
      -- Released by withdrawals: their takes said it all. Released the old
      -- way (a transfer or a payout per step): the whole step.
      -- (A step withdrawals released whose parts all came back sent nothing.)
      if r.held_stripe + r.held_pool + r.sent_stripe + r.sent_pool = 0
         and not ((r.p).released_note = 'Withdrawn'
                  and exists (select 1 from public.payment_takes t where t.payment_id = (r.p).id and t.status = 'returned')) then
        -- What was sent then: Paid out never falls when it is refunded later
        -- (that part is owed to TSC, below).
        if (r.p).stripe_transfer_id is not null then
          stripe_released := stripe_released + r.base_cents;
        else
          other_released := other_released + r.base_cents;
        end if;
        out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'paid_out',
          'amount_cents', r.base_cents, 'stripe', (r.p).stripe_transfer_id is not null));
      end if;
    elsif (r.p).release_requested_at is null then
      awaiting := awaiting + r.factory_cents;
      out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'awaiting',
        'amount_cents', r.factory_cents, 'stripe', false));
    elsif rest <= 0 then
      null;
    -- Moving, or staff's to settle: an earlier version's Stripe release, a
    -- claim, a Wise / PayPal payout per step under way, or a disputed charge.
    elsif (r.p).stripe_release_started or (r.p).release_claimed_at is not null
          or r.attempt_status = 'processing' or (r.p).disputed_at is not null
          or public.payment_case_held(r.p) then
      owed_moving := owed_moving + rest;
      -- A disputed charge's step, or one an open dispute case holds
      -- (20261129300000), is held: never "available on" any date.
      if (r.p).disputed_at is not null or public.payment_case_held(r.p) then
        disputed := disputed + rest;
      end if;
      out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', case when (r.p).disputed_at is not null or public.payment_case_held(r.p) then 'pending' else 'processing' end,
        'amount_cents', rest, 'stripe', false, 'held', (r.p).disputed_at is not null or public.payment_case_held(r.p),
        'held_reason', case when (r.p).disputed_at is not null then 'disputed' when public.payment_case_held(r.p) then 'dispute' end));
    elsif public.payment_cleared(r.p) then
      owed_cleared := owed_cleared + rest;
      out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'available',
        'amount_cents', rest, 'stripe', false));
    else
      owed_clearing := owed_clearing + rest;
      next_at := least(coalesce(next_at, public.payment_clears_at(r.p)), public.payment_clears_at(r.p));
      out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', (r.p).id, 'figure', 'pending',
        'amount_cents', rest, 'stripe', false, 'clears_at', public.payment_clears_at(r.p)));
    end if;
  end loop;

  -- An old pool step refunded in full after a withdrawal took it, reset to be
  -- paid again (20261121350000): what was sent stays Paid out, and is owed to
  -- TSC (factory_debt_cents, below) until the brand pays the step again.
  for r in
    select p.id, p.refunded_at, sum(t.amount_cents)::bigint as sent
      from public.payment_takes t
      join public.order_payments p on p.id = t.payment_id
      join public.production_orders o on o.id = p.order_id
     where o.factory_org_id = target_org and p.currency = 'USD' and t.status = 'sent'
       and p.state not in ('confirmed', 'released')
       and (target_client is null or o.brand_org_id = target_client)
     group by p.id, p.refunded_at
  loop
    taken_paid := taken_paid + r.sent;
    refunded_total := refunded_total + r.sent;
    out_rows := out_rows || jsonb_build_array(
      jsonb_build_object('payment_id', r.id, 'figure', 'paid_out', 'amount_cents', r.sent, 'stripe', false, 'taken', true),
      jsonb_build_object('payment_id', r.id, 'figure', 'refunded', 'amount_cents', -r.sent, 'stripe', false,
                         'cause', 'refund', 'at', r.refunded_at));
  end loop;

  -- A part a waiting withdrawal holds on a step refunded since (in full the
  -- old way, or in part: take_refunded_cents): that money went back to the
  -- brand, so it is in no figure (not earnings, never "on hold"); its row
  -- reads Refunded. Cancelling or declining the withdrawal gives back only
  -- the rest.
  for r in
    select t.payment_id, public.take_refunded_cents(t) as amount_cents, t.road
      from public.payment_takes t
      join public.order_payments p on p.id = t.payment_id
      join public.production_orders o on o.id = p.order_id
     where t.org_id = target_org and t.status = 'held' and p.currency = 'USD'
       and (target_client is null or o.brand_org_id = target_client)
  loop
    continue when r.amount_cents <= 0;
    out_rows := out_rows || jsonb_build_array(jsonb_build_object('payment_id', r.payment_id, 'figure', 'refunded',
      'amount_cents', r.amount_cents, 'stripe', r.road = 'stripe', 'taken', true, 'refunded', true));
  end loop;

  -- Money that had already left TSC when it was refunded: owed to TSC,
  -- taken off Available (which can go below zero). Paid out is unchanged.
  debt := public.factory_debt_cents(target_org, target_client);

  if target_client is not null then
    fees := 0;
    stripe_fees := 0;
  end if;
  -- Every withdrawal, as the factory's list shows it, in the US dollars it
  -- took from the balance (a Stripe one: the amount asked less its fee, never
  -- a re-conversion of the payout). A Stripe payout is on its way (Pending)
  -- until its arrival day, then Paid out; withdrawals span clients, so a
  -- client's view has none.
  if target_client is null then
    for r in
      select s.id, s.state, s.payout_status, s.payout_arrives_on, s.destination_label, s.created_at, s.fee_cents,
             case when s.usd_cents is not null then s.usd_cents - coalesce(s.fee_cents, 0)
                  when upper(s.currency) = 'USD' then s.amount_minor - coalesce(s.fee_cents, 0) end as net_cents,
             s.payout_minor, s.currency
        from public.stripe_withdrawals s
       where s.org_id = target_org and s.state in ('paid_out', 'refused', 'fee_returned')
    loop
      out_withdrawals := out_withdrawals || jsonb_build_array(jsonb_build_object(
        'id', r.id, 'road', 'stripe', 'created_at', r.created_at, 'to', r.destination_label,
        'amount_cents', r.net_cents, 'fee_cents', r.fee_cents,
        'receives_minor', r.payout_minor, 'receives_currency', upper(r.currency),
        'arrives_on', r.payout_arrives_on,
        'word', case
          when r.state <> 'paid_out' or r.payout_status in ('failed', 'canceled') then 'returned'
          when r.payout_arrives_on > (now() at time zone 'utc')::date
               or (r.payout_arrives_on is null and coalesce(r.payout_status, 'pending') in ('pending', 'in_transit'))
            then 'on_its_way'
          else 'paid' end));
      if r.state = 'paid_out' and coalesce(r.payout_status, 'pending') not in ('failed', 'canceled')
         and (r.payout_arrives_on > (now() at time zone 'utc')::date
              or (r.payout_arrives_on is null and coalesce(r.payout_status, 'pending') in ('pending', 'in_transit'))) then
        stripe_on_way := stripe_on_way + coalesce(r.net_cents, 0);
      end if;
    end loop;
    for fw in
      select w.* from public.factory_withdrawals w where w.org_id = target_org and w.currency = 'USD'
    loop
      out_withdrawals := out_withdrawals || jsonb_build_array(jsonb_build_object(
        'id', fw.id, 'road', 'pool', 'provider', fw.provider, 'created_at', fw.created_at, 'to', fw.paid_to,
        'amount_cents', fw.amount_cents, 'fee_cents', fw.fee_cents,
        'receives_minor', fw.receives_minor, 'receives_currency', fw.receives_currency,
        -- A failed one: what came back to the balance (the rest went to the
        -- brand), for the card's line (20261121290000).
        -- As kept when it failed (20261121300000), never recomputed.
        'back_cents', case when fw.status = 'failed' then fw.back_cents end,
        -- Returned or failed: what the provider kept (20261121385000).
        'kept_cents', case when fw.status = 'failed' then fw.kept_cents end,
        -- What sent its refunded part back to the brand: 'reversed' when the
        -- brand's bank took part of it (a lost dispute), else 'refunded'
        -- (20261121260000). Null when nothing went back.
        'refund_cause', case
          when fw.status not in ('requested', 'paying') or public.withdrawal_refunded_cents(fw) <= 0 then null
          when exists (select 1 from public.payment_takes k join public.order_payments p on p.id = k.payment_id
                        where k.factory_withdrawal_id = fw.id and k.status = 'held' and p.dispute_lost_cents > 0
                          and public.take_refunded_cents(k) > 0)
            then 'reversed'
          else 'refunded' end,
        'word', case
          when fw.status = 'requested' then case when public.withdrawal_covered(fw) then 'waiting' else 'on_hold' end
          when fw.status = 'paying' then 'on_its_way'
          when fw.status = 'paid' then 'paid'
          else 'returned' end,
        -- A waiting request part of which is on a step disputed since: that
        -- part is on hold; on a step refunded since: that part is refunded
        -- (gone back to the brand, in no figure); the rest still waiting.
        -- Other states: one part, the whole amount.
        'parts', case
          -- Being sent, part of which went back to the brand since (a refund or
          -- a lost dispute): what it still holds, and that part (20261121280000).
          when fw.status = 'paying' and public.withdrawal_refunded_cents(fw) > 0 then
            (case when fw.amount_cents - public.withdrawal_refunded_cents(fw) > 0
                  then jsonb_build_array(jsonb_build_object('word', 'on_its_way', 'amount_cents', fw.amount_cents - public.withdrawal_refunded_cents(fw)))
                  else '[]'::jsonb end)
            || jsonb_build_array(jsonb_build_object('word', 'refunded', 'amount_cents', public.withdrawal_refunded_cents(fw)))
          when fw.status = 'requested' and public.withdrawal_on_hold_cents(fw) > 0 then
            (case when fw.amount_cents - public.withdrawal_on_hold_cents(fw) > 0
                  then jsonb_build_array(jsonb_build_object('word', 'waiting', 'amount_cents', fw.amount_cents - public.withdrawal_on_hold_cents(fw)))
                  else '[]'::jsonb end)
            || (case when public.withdrawal_on_hold_cents(fw) - public.withdrawal_refunded_cents(fw) > 0
                  then jsonb_build_array(jsonb_build_object('word', 'on_hold', 'amount_cents', public.withdrawal_on_hold_cents(fw) - public.withdrawal_refunded_cents(fw)))
                  else '[]'::jsonb end)
            || (case when public.withdrawal_refunded_cents(fw) > 0
                  then jsonb_build_array(jsonb_build_object('word', 'refunded', 'amount_cents', public.withdrawal_refunded_cents(fw)))
                  else '[]'::jsonb end)
          else jsonb_build_array(jsonb_build_object('word', case
            when fw.status = 'requested' then case when public.withdrawal_covered(fw) then 'waiting' else 'on_hold' end
            when fw.status = 'paying' then 'on_its_way'
            when fw.status = 'paid' then 'paid'
            else 'returned' end, 'amount_cents', fw.amount_cents)) end));
    end loop;
  end if;

  available := owed_cleared - debt;
  -- Pending: earnings not yet available (card payments clearing, disputed
  -- steps). Processing: withdrawals asked for or being sent (and old
  -- step-by-step payouts under way): no longer earnings to wait for.
  pending := owed_clearing + disputed;
  processing := (owed_moving - disputed) + taken_open + stripe_on_way;
  paid_out := stripe_released + other_released + taken_paid - fees - stripe_fees - stripe_on_way;

  return jsonb_build_object(
    'currency', 'USD',
    'client', target_client,
    'awaiting_cents', awaiting,
    'available_cents', available,
    'pending_cents', pending,
    'processing_cents', processing,
    'paid_out_cents', paid_out,
    'owed_to_tsc_cents', debt,
    -- What its earnings do not cover: the card's "You owe TSC" line; gone
    -- once they do (20261121380000).
    'uncovered_debt_cents', case when target_client is null then public.factory_debt_uncovered_cents(target_org)
                                 else least(debt, public.factory_debt_uncovered_cents(target_org)) end,
    'refunded_cents', refunded_total,
    'total_cents', awaiting + available + pending + processing + paid_out,
    'has_method', public.factory_can_withdraw(target_org),
    -- The one rule for "Add a withdrawal method": the notices' own
    -- (factory_has_no_saved_method), read by the card and the order page
    -- (20261121380000).
    'no_saved_method', public.factory_has_no_saved_method(target_org),
    'next_cleared_at', next_at,
    'parts', jsonb_build_object(
      'owed_cleared_cents', owed_cleared,
      'owed_clearing_cents', owed_clearing,
      'owed_moving_cents', owed_moving,
      'taken_open_cents', taken_open,
      'taken_paid_cents', taken_paid,
      'withdrawal_fees_cents', fees,
      'stripe_withdrawal_fees_cents', stripe_fees,
      'disputed_cents', disputed,
      'stripe_on_way_cents', stripe_on_way,
      'stripe_released_cents', stripe_released,
      'other_released_cents', other_released,
      'owed_to_tsc_cents', debt),
    'rows', out_rows,
    'withdrawals', out_withdrawals
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.approve_milestone(target_milestone uuid, note text DEFAULT NULL::text)
 RETURNS order_milestones
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  m public.order_milestones;
  o public.production_orders;
  p public.order_payments;
begin
  select * into o from public.production_orders
   where id = (select order_id from public.order_milestones where id = target_milestone)
   for update;
  if not found then
    raise exception 'milestone not found' using errcode = 'P0002';
  end if;

  select * into m from public.order_milestones where id = target_milestone for update;

  if o.status <> 'active' then
    raise exception 'this order is %', o.status using errcode = '22023';
  end if;

  if m.kind = 'payment_only' then
    raise exception 'there is nothing to approve on a payment step' using errcode = '22023';
  end if;

  -- Approving is Approve samples; a step that releases money also needs
  -- Release funds (both, so neither alone pays a factory).
  if not public.is_org_member(o.brand_org_id) then
    raise exception 'only the brand on this order approves its steps' using errcode = '42501';
  end if;
  perform public.require_org_permission(o.brand_org_id, 'approve');
  if m.kind = 'approval_and_payment' then
    perform public.require_org_permission(o.brand_org_id, 'releaseFunds');
  end if;

  -- Also the double-approve guard: a second concurrent call blocks on the row
  -- lock above, then reads the new state and lands here.
  if m.state not in ('active', 'submitted') then
    raise exception 'that step is %, so it is not waiting on you', m.state
      using errcode = '22023';
  end if;

  -- An open dispute case on this step (or on the whole order, for a step
  -- that pays): it waits until the two sides agree or staff record a
  -- resolution (20261129300000). The money then stays held until resolved.
  if public.milestone_case_blocks_approval(m) then
    raise exception 'This step is on hold while the dispute is open.' using errcode = '22023', hint = 'dispute_on_hold';
  end if;

  if m.kind = 'approval_and_payment' then
    select * into p from public.order_payments where milestone_id = m.id for update;

    -- Approving pays the factory, so there has to be money to pay it with.
    if not found or p.state <> 'confirmed' then
      raise exception 'Fund "%" before you approve it. When you approve, the payment goes to the factory''s balance.',
        m.title using errcode = '22023';
    end if;

    update public.order_milestones
       set state = 'complete', approved_by = auth.uid(), approved_at = now(),
           approval_note = nullif(btrim(coalesce(note, '')), ''), completed_at = now()
     where id = m.id
    returning * into m;

    update public.order_payments
       set release_requested_at = now()
     where id = p.id
    returning * into p;

    insert into public.notifications
      (org_id, kind, subject_type, subject_id, order_id, title, body)
    values (
      o.factory_org_id, 'milestone_approved', 'milestone', m.id, o.id,
      format('"%s" was approved', m.title),
      -- The amount always, then what the factory must do first when it has no
      -- way to withdraw, then the brand's note. Nothing is sent on approval:
      -- the money waits in the factory's balance until it withdraws.
      -- A charge already disputed: the money is on hold, not in the balance
      -- (the notice below says so); never "added to your balance".
      case when p.disputed_at is not null
        then format('The brand approved this step.%s',
                    coalesce(' Their note: ' || nullif(btrim(coalesce(note, '')), ''), ''))
        else format('The brand approved this step. %s added to your balance.%s%s',
             -- What is added: the step less the factory's part of any refund (20261121280000).
             public.format_money(public.payment_factory_cents(p), p.currency),
             case when public.factory_has_no_saved_method(o.factory_org_id)
                  then ' Add a withdrawal method to receive earnings.' else '' end,
             coalesce(' Their note: ' || nullif(btrim(coalesce(note, '')), ''), '')) end
    );
    if p.disputed_at is not null then
      perform public.tell_payment_hold(p, true);
    end if;

    -- The chain moves on the brand's approval, never on the payout: a
    -- transfer that fails must not freeze the order.
    perform public.advance_order_chain(o.id);
  else
    update public.order_milestones
       set state = 'complete', approved_by = auth.uid(), approved_at = now(),
           approval_note = nullif(btrim(coalesce(note, '')), ''), completed_at = now()
     where id = m.id
    returning * into m;

    insert into public.notifications
      (org_id, kind, subject_type, subject_id, order_id, title, body)
    values (
      o.factory_org_id, 'milestone_approved', 'milestone', m.id, o.id,
      format('"%s" was approved', m.title),
      coalesce(nullif(btrim(coalesce(note, '')), ''), 'You can carry on to the next step.')
    );

    perform public.advance_order_chain(o.id);
  end if;

  return m;
end;
$function$;

CREATE OR REPLACE FUNCTION public.notification_email_category(kind text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case
    when kind in ('rfq_invited', 'rfq_cancelled', 'quote_received', 'quote_withdrawn',
                  'quote_accepted', 'quote_declined', 'rfq_matched', 'capacity_reminder')
      then 'rfq'
    when kind in ('payment_due', 'payment_sent', 'payment_confirmed', 'payment_rejected',
                  'payment_failed', 'payment_refunded', 'payment_disputed', 'funds_released',
                  'milestone_submitted', 'milestone_approved', 'milestone_dispute',
                  'milestone_reminder', 'milestone_due_soon',
                  'schedule_updated', 'schedule_agreed',
                  'order_created', 'order_activated', 'order_completed', 'order_cancelled',
                  'cancellation_proposed', 'cancellation_withdrawn', 'cancellation_declined',
                  'dispute_opened', 'dispute_response', 'dispute_solution_proposed',
                  'dispute_solution_accepted', 'dispute_solution_declined',
                  'dispute_response_requested', 'dispute_resolution_recorded', 'dispute_resolved')
      then 'payments'
    when kind in ('message', 'call_proposed', 'call_accepted', 'call_declined',
                  'call_countered', 'call_cancelled', 'call_started')
      then 'messages'
    when kind = 'payout_method_changed'
      then 'account'
    when kind = 'profile_updated'
      then 'profile'
    else null
  end
$function$;


-- A withdrawal the factory asked for before a case opened on its step (or on
-- the whole order) is still money with TSC: staff cannot pay it until the
-- case is resolved. The latest definition (20261121400000) with the case added.
CREATE OR REPLACE FUNCTION public.check_withdrawal_can_go(w factory_withdrawals)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  why text := public.withdrawal_blocker(w);
begin
  if why = 'withdrawal_owes_tsc' then
    -- The amount travels in detail, for staff's sentence.
    -- What its earnings do not cover: the To recover row's amount (20261121380000).
    raise exception 'the factory owes TSC %', public.format_money(public.factory_debt_uncovered_cents(w.org_id), 'USD')
      using errcode = '22023', hint = 'withdrawal_owes_tsc', detail = public.format_money(public.factory_debt_uncovered_cents(w.org_id), 'USD');
  elsif why = 'withdrawal_over_balance' then
    raise exception 'the factory''s balance no longer covers this' using errcode = '22023', hint = 'withdrawal_over_balance';
  end if;
  if exists (select 1 from public.payment_takes k
               join public.order_payments p on p.id = k.payment_id
              where k.factory_withdrawal_id = w.id and k.status = 'held'
                and public.payment_case_held(p)) then
    raise exception 'A dispute is open on this payment.' using errcode = '22023', hint = 'withdrawal_dispute_open';
  end if;
end;
$function$;

-- A message never carries a video: the bucket admits them for dispute
-- evidence only (Youssef, Nov 29). Messages stay exactly as they were.
create or replace function public.documents_message_type_guard()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  -- The row's type is the browser's word, so what storage recorded for the
  -- upload counts too.
  if new.message_id is not null
     and (tg_op = 'INSERT' or new.message_id is distinct from old.message_id
          or new.mime_type is distinct from old.mime_type)
     and (coalesce(new.mime_type, '') like 'video/%'
          or exists (select 1 from storage.objects s
                      where s.bucket_id = new.bucket and s.name = new.storage_path
                        and coalesce(s.metadata ->> 'mimetype', '') like 'video/%')) then
    raise exception 'a message cannot carry this kind of file' using errcode = '22023';
  end if;
  return new;
end;
$$;
revoke all on function public.documents_message_type_guard() from public, anon, authenticated;
create trigger documents_message_type_guard
  before insert or update of message_id, mime_type on public.documents
  for each row execute function public.documents_message_type_guard();

-- Evidence may be a video (her form: PDF, JPG, PNG, WebP, MP4, MOV).
update storage.buckets
   set allowed_mime_types = (
     select array(select distinct unnest(coalesce(allowed_mime_types, '{}') || array['video/mp4', 'video/quicktime'])))
 where id = 'org-private';
