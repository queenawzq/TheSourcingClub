-- Order disputes: bell and email titles that say what happened (tester, Nov 30).
--
-- 20261129300000 titled a proposal "X made an offer on TSC-…", a declined one
-- "X declined the offer on …", and an agreement or staff's resolution
-- "TSC-… dispute: Rework or replacement". These say who did what; the outcome
-- line moves to the body, where "Awaiting completion" was.
--
-- A separate migration because 20261129300000 is already applied on the qa
-- database. The notice functions pass their old titles; dispute_notify builds
-- these four kinds' titles itself, from the case and the proposal. Every other
-- kind keeps the title it is given.

create or replace function public.dispute_notify(
  target_org uuid, kind text, d public.order_disputes, title text, body text, extra jsonb default '{}'::jsonb)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  order_no text;
  p public.order_dispute_proposals;
begin
  select o.order_number into order_no from public.production_orders o where o.id = d.order_id;

  if kind in ('dispute_solution_proposed', 'dispute_solution_declined') then
    select * into p from public.order_dispute_proposals where id = nullif(extra ->> 'proposal_id', '')::uuid;
  elsif kind = 'dispute_solution_accepted' then
    select * into p from public.order_dispute_proposals where id = d.agreement_proposal_id;
  end if;

  if kind = 'dispute_solution_proposed' and p.id is not null then
    title := format('%s proposed a solution on %s', (select g.name from public.orgs g where g.id = p.by_org_id), order_no);
  elsif kind = 'dispute_solution_declined' and p.id is not null then
    title := format('%s declined the solution on %s', (select g.name from public.orgs g where g.id = p.responded_by_org_id), order_no);
  elsif kind = 'dispute_solution_accepted' and p.id is not null then
    title := format('%s accepted the solution on %s', (select g.name from public.orgs g where g.id = p.responded_by_org_id), order_no);
    body := public.dispute_outcome_line(p.outcome, p.amount_cents, d.currency);
  elsif kind = 'dispute_resolution_recorded' then
    title := format('Our team recorded a resolution on %s', order_no);
    body := public.dispute_outcome_line(d.resolution, d.decision_amount_cents, d.currency);
  end if;

  insert into public.notifications (org_id, kind, subject_type, subject_id, order_id, title, body, data)
  values (target_org, kind, 'order', d.order_id, d.order_id, title, nullif(btrim(coalesce(body, '')), ''),
          jsonb_build_object('dispute_id', d.id, 'case_number', d.case_number) || coalesce(extra, '{}'::jsonb));
end;
$$;
revoke all on function public.dispute_notify(uuid, text, public.order_disputes, text, text, jsonb) from public, anon, authenticated;
