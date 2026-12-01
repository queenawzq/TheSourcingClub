-- Order disputes: fixes after review. Each function is replaced with the
-- same signature and its latest body plus the change named above it.

-- 1. A Stripe withdrawal resumed or retried after a case opened sends nothing
--    of the held money: marking a part as being transferred is refused, and
--    the server asks before any transfer (payment_held_by_case).
create or replace function public.mark_take_attempted(target_take uuid)
returns timestamptz
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  at timestamptz;
begin
  if exists (select 1 from public.payment_takes k
               join public.order_payments p on p.id = k.payment_id
              where k.id = target_take and public.payment_case_held(p)) then
    raise exception 'A dispute is open on this payment.' using errcode = '22023', hint = 'withdrawal_dispute_open';
  end if;
  update public.payment_takes set attempted_at = coalesce(attempted_at, now()), updated_at = now()
   where id = target_take and road = 'stripe' and status = 'held'
  returning attempted_at into at;
  return at;
end;
$$;
revoke all on function public.mark_take_attempted(uuid) from public, anon, authenticated;
grant execute on function public.mark_take_attempted(uuid) to service_role;

create or replace function public.payment_held_by_case(target_payment uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce((select public.payment_case_held(p) from public.order_payments p where p.id = target_payment), false);
$$;
revoke all on function public.payment_held_by_case(uuid) from public, anon, authenticated;
grant execute on function public.payment_held_by_case(uuid) to service_role;

-- 2. Evidence is frozen once it is sent with a case: its row cannot be
--    repointed, renamed or deleted, nor its file replaced or deleted, by a
--    signed-in user. Functions (definer) and the server key are not affected.
-- Invoker on purpose: current_user is 'authenticated' only for a direct
-- write through the API, never inside a definer function or for the server key.
create or replace function public.documents_dispute_evidence_frozen()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if old.dispute_event_id is not null and current_user = 'authenticated'
     and (tg_op = 'DELETE'
          or new.bucket is distinct from old.bucket
          or new.storage_path is distinct from old.storage_path
          or new.file_name is distinct from old.file_name
          or new.mime_type is distinct from old.mime_type
          or new.size_bytes is distinct from old.size_bytes) then
    raise exception 'dispute evidence cannot be changed once it is sent' using errcode = '42501';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;
revoke all on function public.documents_dispute_evidence_frozen() from public, anon, authenticated;
create trigger documents_dispute_evidence_frozen
  before update or delete on public.documents
  for each row execute function public.documents_dispute_evidence_frozen();

create or replace function public.storage_object_is_evidence(bucket text, object_name text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.documents d
                  where d.bucket = storage_object_is_evidence.bucket and d.storage_path = object_name
                    and d.dispute_event_id is not null);
$$;
revoke all on function public.storage_object_is_evidence(text, text) from public, anon;
grant execute on function public.storage_object_is_evidence(text, text) to authenticated;

create policy "dispute evidence not replaced" on storage.objects
  as restrictive for update to authenticated
  using (not public.storage_object_is_evidence(bucket_id, name));
create policy "dispute evidence not deleted" on storage.objects
  as restrictive for delete to authenticated
  using (not public.storage_object_is_evidence(bucket_id, name));

-- 3. A waiting withdrawal holding money a case holds is "on hold", not
--    payable: one reason in the one rule, read by covered and the factory's words.
create or replace function public.withdrawal_blocker(w public.factory_withdrawals)
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select case
    -- Money refunded after the factory withdrew it, more than its other
    -- earnings cover: TSC recovers it before paying anything more (20261121210000).
    when public.factory_debt_uncovered_cents(w.org_id) > 0 then 'withdrawal_owes_tsc'
    -- A step under it no longer confirmed, disputed, or refunded in part since it was asked.
    when exists (select 1 from public.payment_takes k
                   join public.order_payments p on p.id = k.payment_id
                  where k.factory_withdrawal_id = w.id and k.status = 'held'
                    and (p.state <> 'confirmed' or p.disputed_at is not null
                         or public.take_refunded_cents(k) > 0)) then 'withdrawal_over_balance'
    -- An open order dispute case holds a step under it.
    when exists (select 1 from public.payment_takes k
                   join public.order_payments p on p.id = k.payment_id
                  where k.factory_withdrawal_id = w.id and k.status = 'held'
                    and public.payment_case_held(p)) then 'withdrawal_dispute_open'
  end;
$$;

create or replace function public.withdrawal_on_hold_cents(w public.factory_withdrawals)
returns bigint
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select (select coalesce(sum(case when p.state <> 'confirmed' or p.disputed_at is not null
                                        or public.payment_case_held(p) then k.amount_cents
                           else public.take_refunded_cents(k) end), 0)::bigint
    from public.payment_takes k
    join public.order_payments p on p.id = k.payment_id
   where k.factory_withdrawal_id = w.id and k.status = 'held');
$$;

create or replace function public.check_withdrawal_can_go(w public.factory_withdrawals)
returns void
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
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
  elsif why = 'withdrawal_dispute_open' then
    raise exception 'A dispute is open on this payment.' using errcode = '22023', hint = 'withdrawal_dispute_open';
  end if;
end;
$$;

-- 4. A whole-order case holds every step's approval, as the order page says.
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
       and (d.milestone_id = m.id or d.milestone_id is null));
$$;

-- 5. Staff's record of a bank transfer for a waiting withdrawal refuses held money.
CREATE OR REPLACE FUNCTION public.mark_withdrawal_paid_by_bank(target_withdrawal uuid, reference text)
 RETURNS factory_withdrawals
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  w public.factory_withdrawals;
  said text := nullif(btrim(coalesce(reference, '')), '');
  a public.factory_payout_accounts;
begin
  if not public.is_platform_admin() then
    raise exception 'paying a factory is limited to platform staff' using errcode = '42501';
  end if;
  select * into w from public.factory_withdrawals where id = target_withdrawal;
  if not found then
    raise exception 'withdrawal not found' using errcode = 'P0002';
  end if;
  perform public.payout_staff_check(w.org_id);
  -- The company first, then the withdrawal, as claim_withdrawal locks them
  -- (20261121230000).
  perform 1 from public.orgs where id = w.org_id for no key update;
  select * into w from public.factory_withdrawals where id = target_withdrawal for update;
  if w.status <> 'requested' then
    raise exception 'only a waiting withdrawal can be marked paid' using errcode = '22023', hint = 'withdrawal_not_waiting';
  end if;
  if w.provider <> 'bank' then
    raise exception 'this withdrawal is paid through its provider' using errcode = '22023', hint = 'withdrawal_provider';
  end if;
  -- Money an open dispute case holds does not leave, by this road either.
  if exists (select 1 from public.payment_takes k
               join public.order_payments p on p.id = k.payment_id
              where k.factory_withdrawal_id = w.id and k.status = 'held'
                and public.payment_case_held(p)) then
    raise exception 'A dispute is open on this payment.' using errcode = '22023', hint = 'withdrawal_dispute_open';
  end if;
  -- claim_withdrawal's check. The account staff would send to is gone, or
  -- its payee details changed since the factory asked: decline, so it asks again.
  select * into a from public.factory_payout_accounts x where x.id = w.account_id;
  if not found or a.payee_changed_at is distinct from w.paid_to_changed_at
     or public.withdrawal_provider_for(a) is distinct from w.provider then
    raise exception 'this factory changed where it is paid' using errcode = '22023', hint = 'payout_changed';
  end if;
  if said is null or length(said) < 3 or length(said) > 200 or said !~ '[[:alnum:]]' then
    raise exception 'enter the bank''s reference for this transfer' using errcode = '22023', hint = 'reference_required';
  end if;
  if public.payout_text_holds_number(w.org_id, said) then
    raise exception 'the factory can read this, so it cannot hold the account number' using errcode = '22023', hint = 'reference_holds_number';
  end if;
  -- The wire fee the factory pays, fixed (bank_payout_fee_cents()).
  if w.amount_cents <= public.bank_payout_fee_cents() then
    raise exception 'this withdrawal is not more than the bank transfer fee, so nothing would arrive'
      using errcode = '22023', hint = 'fee_too_large';
  end if;
  -- The bank transfer already went: recorded as it is, never refused for
  -- the balance. A part refunded since becomes a debt to TSC, which staff
  -- see in To recover (20261121230000).
  perform set_config('tsc.bank_sent', 'on', true);
  update public.factory_withdrawals
     set status = 'paid', paid_at = now(), provider_ref = said, fee_cents = public.bank_payout_fee_cents(),
         receives_minor = w.amount_cents - public.bank_payout_fee_cents(), receives_currency = w.currency,
         decided_by = auth.uid(), decided_at = now(), updated_at = now()
   where id = w.id returning * into w;
  perform set_config('tsc.bank_sent', 'off', true);
  perform public.withdrawal_notice(w,
    format('%s paid out to you', public.format_money(coalesce(w.receives_minor, w.amount_cents), coalesce(w.receives_currency, w.currency))),
    format('Sent by bank transfer to %s. Payout fee %s is taken from this payment: you receive %s. Reference: %s',
           w.paid_to, public.format_money(w.fee_cents, w.currency), public.format_money(w.receives_minor, w.currency), said));
  return w;
end;
$function$;

-- 6. Payment handling lists only what was refunded after the case opened:
--    each payment's refunded total when the case opens is kept on the case.
alter table public.order_disputes add column if not exists refunded_at_open jsonb;

create or replace function public.order_disputes_refund_baseline()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  new.refunded_at_open := coalesce((
    select jsonb_object_agg(p.id, coalesce(p.refunded_cents, 0))
      from public.order_payments p where p.order_id = new.order_id), '{}'::jsonb);
  return new;
end;
$$;
revoke all on function public.order_disputes_refund_baseline() from public, anon, authenticated;
create trigger order_disputes_refund_baseline
  before insert on public.order_disputes
  for each row execute function public.order_disputes_refund_baseline();

create or replace function public.admin_dispute_payment_actions(target_dispute uuid)
returns table(kind text, step_title text, amount_cents bigint, currency text, at timestamptz)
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
      -- What Stripe reports refunded on the step's charge since the case
      -- opened (cases opened before 20261201200000 have no baseline: the total).
      select 'refund_recorded'::text as kind, m.title as step_title,
             (coalesce(p.refunded_cents, 0) - coalesce((d.refunded_at_open ->> p.id::text)::bigint, 0))::bigint as amount_cents,
             p.currency::text as currency,
             coalesce(p.refund_amount_at, p.refunded_at) as at
        from public.order_payments p
        left join public.order_milestones m on m.id = p.milestone_id
       -- refund_amount_at: when the refunded total was last recorded (a partial
       -- refund sets only that one); refunded_at: the older full-refund path.
       where p.order_id = d.order_id and coalesce(p.refund_amount_at, p.refunded_at) >= d.created_at
         and coalesce(p.refunded_cents, 0) - coalesce((d.refunded_at_open ->> p.id::text)::bigint, 0) > 0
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

-- 7. Staff ask for a response only before a solution is agreed or a
--    resolution recorded, and the request may be any length (not empty).
CREATE OR REPLACE FUNCTION public.admin_dispute_request_response(target_dispute uuid, recipients text, business_days integer, body text)
 RETURNS order_disputes
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
  -- Once a solution is agreed or a resolution recorded, nothing is asked of
  -- the parties: asking would undo the agreement and hold the step again.
  if d.resolution is not null then
    raise exception 'This case already has a recorded resolution.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(body, ''))) = 0 then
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
$function$;

-- 8. Accepting a solution tells the other company only.
CREATE OR REPLACE FUNCTION public.answer_dispute_solution(target_proposal uuid, acting_org uuid, answer text, reason text DEFAULT NULL::text)
 RETURNS order_disputes
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
  -- Only the other company: the one that accepted knows (as every other notice).
  perform public.dispute_notify(p.by_org_id, 'dispute_solution_accepted', d,
    format('%s dispute: %s', o.order_number, line), 'Awaiting completion');
  return d;
end;
$function$;
