-- A question stays on its request, and an answered sensitive question stays
-- sensitive (audit TSC-22).
--
-- guard_rfq_permission() checked the Quote flow permission only for the
-- request a row was going TO (new.rfq_id). rfq_questions_brand_write needs
-- the person to belong to both brands, nothing more. So someone who is a
-- restricted member of one brand (no Quote flow) and holds Quote flow in
-- another could, in one update, move the first brand's question onto the
-- second brand's open request and mark it not sensitive. quote_answers_read
-- lets a competing factory read an answer whose question is not sensitive and
-- visible to it, so every factory's answer to that question, given in
-- confidence, became readable by every competing factory and any signed-in
-- account. The first brand lost the question and could not see it any more.
-- rfq_colour_splits had the same gap.
--
-- Two more guards had the same mistake, checking only where a row goes:
-- guard_quote_line_permission (a draft quote's sample lines, material lines
-- and answers) and guard_rfq_subject_permission (a request's tags and its
-- matching details). Nothing confidential leaks through them (the person
-- could already read those rows), but a restricted member of one company
-- could move them off that company's draft quote or request into another
-- company it runs, and the first could not get them back.
--
-- Now:
--   - all three guards check the permission for the row's request or quote
--     before the change as well as after it (the app never moves these rows:
--     it deletes and inserts, or saves on the same quote or request);
--   - a question never moves to another request (the composer deletes and
--     inserts; nothing in the app moves one);
--   - a sensitive question that a factory has answered cannot be made not
--     sensitive, by anyone: the factories answered on that promise. Making a
--     question sensitive, editing its words, or changing an unanswered one
--     stays as it was.

create or replace function public.guard_rfq_permission()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  target uuid;
begin
  if tg_table_name = 'rfqs' then
    target := case when tg_op = 'DELETE' then old.brand_org_id else new.brand_org_id end;
  else
    target := public.rfq_brand_org(case when tg_op = 'DELETE' then old.rfq_id else new.rfq_id end);
  end if;
  perform public.require_org_permission(target, 'rfqFlow');

  -- The request the row belonged to before the change, too.
  if tg_op = 'UPDATE' then
    if tg_table_name = 'rfqs' then
      if old.brand_org_id is distinct from new.brand_org_id then
        perform public.require_org_permission(old.brand_org_id, 'rfqFlow');
      end if;
    elsif old.rfq_id is distinct from new.rfq_id then
      perform public.require_org_permission(public.rfq_brand_org(old.rfq_id), 'rfqFlow');
    end if;
  end if;
  return coalesce(new, old);
end;
$$;

-- Security definer: "has a factory answered?" must see every answer, not
-- only the ones the person changing the question may read.
create or replace function public.guard_rfq_question_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.rfq_id is distinct from old.rfq_id then
    raise exception 'a question stays on its request' using errcode = '22023';
  end if;
  if old.is_sensitive and not new.is_sensitive
     and exists (select 1 from public.quote_question_answers a where a.question_id = old.id) then
    raise exception 'factories answered this question in confidence, so it stays sensitive'
      using errcode = '22023';
  end if;
  return new;
end;
$$;

revoke all on function public.guard_rfq_question_change() from public, anon, authenticated;

create trigger rfq_questions_stay_put
  before update on public.rfq_questions
  for each row execute function public.guard_rfq_question_change();

-- A draft quote's sample lines, material lines and answers: the quote a row
-- leaves is checked too.
create or replace function public.guard_quote_line_permission()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  perform public.require_org_permission(
    (select q.factory_org_id from public.quotes q
      where q.id = case when tg_op = 'DELETE' then old.quote_id else new.quote_id end),
    'rfqFlow');
  if tg_op = 'UPDATE' and old.quote_id is distinct from new.quote_id then
    perform public.require_org_permission(
      (select q.factory_org_id from public.quotes q where q.id = old.quote_id),
      'rfqFlow');
  end if;
  return coalesce(new, old);
end;
$$;

-- A request's tags and matching details: the request a row leaves is checked
-- too.
create or replace function public.guard_rfq_subject_permission()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  row_subject_type text;
  row_subject_id   uuid;
begin
  if tg_op = 'DELETE' then
    row_subject_type := old.subject_type::text;
    row_subject_id := old.subject_id;
  else
    row_subject_type := new.subject_type::text;
    row_subject_id := new.subject_id;
  end if;
  if row_subject_type = 'rfq' then
    perform public.require_org_permission(public.rfq_brand_org(row_subject_id), 'rfqFlow');
  end if;
  if tg_op = 'UPDATE' and old.subject_type::text = 'rfq'
     and (old.subject_type, old.subject_id) is distinct from (new.subject_type, new.subject_id) then
    perform public.require_org_permission(public.rfq_brand_org(old.subject_id), 'rfqFlow');
  end if;
  return coalesce(new, old);
end;
$$;
