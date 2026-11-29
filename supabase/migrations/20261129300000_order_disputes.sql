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
