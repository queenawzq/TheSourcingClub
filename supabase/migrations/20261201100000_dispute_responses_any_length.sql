-- Dispute responses and resolution details take any length (requested
-- change): the 20-character minimum of 20261129300000 is gone, and only an
-- empty one is refused. Same signatures, same grants; only the length check
-- changes. A new migration because 20261129300000 is already applied on qa.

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
  if char_length(btrim(coalesce(body, ''))) = 0 then
    raise exception 'Write your response.' using errcode = '22023', hint = 'dispute_short';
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
$$;
revoke all on function public.admin_record_dispute_resolution(uuid, text, text, bigint) from public, anon;
grant execute on function public.admin_record_dispute_resolution(uuid, text, text, bigint) to authenticated;
