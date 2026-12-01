-- A published request never goes back to draft, and only a request nobody
-- has seen can be deleted (audit TSC-23).
--
-- rfqs_brand_update lets a brand set an open request's status to 'draft'
-- (it allows draft and open both ways), and rfqs_brand_delete lets it delete
-- any request whose status is 'draft'. Every table under a request cascades
-- on delete. So a brand could set a published request back to draft and
-- delete it, erasing every factory's quote (answers, sample plan, contract
-- files), every conversation (messages, calls, screening records), its
-- invitations, questions and the factories' saved entries. The credit charges
-- for those quotes stayed, the notifications pointed at nothing, and nobody
-- was told. The app never does either: closing a request is cancel_rfq, which
-- keeps the quotes and tells the factories.
--
-- Now, for a signed-in person:
--   - a request that is not a draft never becomes one again;
--   - a request's publish date, once set, is never cleared (it may move
--     forward: the composer stamps it again when a brand invites more
--     vendors), so "never published" cannot be faked either;
--   - a request is deleted only if nobody else has seen it: never published,
--     no quote, no invitation, no factory's saved entry, and no conversation
--     with a message or a call in it. An empty conversation the brand opened
--     on its own draft does not count.
-- A request deleted because its brand is deleted (staff's delete tools delete
-- the company and its requests go with it) is not checked here: the trigger
-- finds the brand gone. The server key and migrations are not checked.
--
-- The trigger is named to run after rfqs_permission, so a member without
-- Quote flow is told that first, not "cancel it instead", which it could not
-- do either.

create or replace function public.guard_rfq_lifecycle()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if coalesce(current_setting('role', true), '') <> 'authenticated' then
    return coalesce(new, old);
  end if;

  if tg_op = 'UPDATE' then
    if new.status = 'draft' and old.status is distinct from 'draft' then
      raise exception 'a published request cannot go back to draft; cancel it instead'
        using errcode = '22023';
    end if;
    if old.published_at is not null and new.published_at is null then
      raise exception 'a published request keeps its publish date'
        using errcode = '22023';
    end if;
    return new;
  end if;

  -- DELETE. A request whose brand is already gone is going with its company.
  if not exists (select 1 from public.orgs o where o.id = old.brand_org_id) then
    return old;
  end if;

  if old.published_at is not null
     or exists (select 1 from public.quotes q where q.rfq_id = old.id)
     or exists (select 1 from public.rfq_invitations i where i.rfq_id = old.id)
     or exists (select 1 from public.saved_rfqs s where s.rfq_id = old.id)
     or exists (select 1 from public.message_threads t
                 where t.rfq_id = old.id
                   and (exists (select 1 from public.messages m where m.thread_id = t.id)
                        or exists (select 1 from public.calls c where c.thread_id = t.id))) then
    raise exception 'only a request nobody has seen can be deleted; cancel it instead'
      using errcode = '22023';
  end if;
  return old;
end;
$$;

revoke all on function public.guard_rfq_lifecycle() from public, anon, authenticated;

-- After rfqs_permission in name order: the permission refusal comes first.
create trigger rfqs_stays_published
  before update of status, published_at or delete on public.rfqs
  for each row execute function public.guard_rfq_lifecycle();
