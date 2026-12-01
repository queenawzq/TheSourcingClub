-- Order disputes: once the two sides agreed a solution (and before staff
-- confirm completion), a refusal says so: "This case already has an agreed
-- solution." A resolution staff recorded keeps "This case already has a
-- recorded resolution." Same signatures and grants; only the sentence.

CREATE OR REPLACE FUNCTION public.propose_dispute_solution(target_dispute uuid, acting_org uuid, outcome text, details text, amount_cents bigint DEFAULT NULL::bigint, due_on date DEFAULT NULL::date)
 RETURNS order_dispute_proposals
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
    raise exception '%', case when d.agreement_proposal_id is not null and d.status <> 'resolved'
      then 'This case already has an agreed solution.' else 'This case already has a recorded resolution.' end
      using errcode = '22023', hint = 'dispute_state';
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
$function$;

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
    raise exception '%', case when d.agreement_proposal_id is not null and d.status <> 'resolved'
      then 'This case already has an agreed solution.' else 'This case already has a recorded resolution.' end
      using errcode = '22023', hint = 'dispute_state';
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

CREATE OR REPLACE FUNCTION public.admin_record_dispute_resolution(target_dispute uuid, outcome text, details text, amount_cents bigint DEFAULT NULL::bigint)
 RETURNS order_disputes
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
    raise exception '%', case when d.agreement_proposal_id is not null and d.status <> 'resolved'
      then 'This case already has an agreed solution.' else 'This case already has a recorded resolution.' end
      using errcode = '22023', hint = 'dispute_state';
  end if;
  if outcome is null or outcome not in ('Rework or replacement', 'Revised delivery date', 'Partial refund agreed',
       'Full refund agreed', 'Release payment agreed', 'Cancel order by agreement', 'No action required') then
    raise exception 'Choose an outcome.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(details, ''))) = 0 then
    raise exception 'Add the resolution details.' using errcode = '22023', hint = 'dispute_short';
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
$function$;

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
    raise exception '%', case when d.agreement_proposal_id is not null and d.status <> 'resolved'
      then 'This case already has an agreed solution.' else 'This case already has a recorded resolution.' end
      using errcode = '22023', hint = 'dispute_state';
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
