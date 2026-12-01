-- A published request never goes back to draft, and only a request nobody
-- has seen can be deleted (audit TSC-23).
--
-- rfqs_brand_update lets a brand set an open request's status to 'draft'
-- (it allows draft and open both ways), and rfqs_brand_delete lets it delete
-- any request whose status is 'draft'. Every table under a request cascades
-- on delete. So a brand could set a published request back to draft and
-- delete it, erasing every factory's quote (answers, sample plan, contract
-- files), every conversation (messages, calls, screening records), its
-- invitations and questions. The credit charges for those quotes stayed, the
-- notifications pointed at nothing, and nobody was told. The app never does
-- either: closing a request is cancel_rfq, which keeps the quotes and tells
-- the factories.
--
-- Now, for a signed-in person:
--   - a request that is not a draft never becomes one again;
--   - a request is deleted only if it was never published and has no quote
--     and no conversation.
-- A request deleted because its company is deleted (staff's delete tools:
-- pg_trigger_depth() > 1, the cascade from orgs) is not checked here; those
-- tools refuse a company whose requests have quotes themselves. The server
-- key and migrations are not checked.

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
    return new;
  end if;

  -- DELETE, of this request itself rather than by its company being deleted.
  if pg_trigger_depth() = 1
     and (old.published_at is not null
          or exists (select 1 from public.quotes q where q.rfq_id = old.id)
          or exists (select 1 from public.message_threads t where t.rfq_id = old.id)) then
    raise exception 'only a request nobody has seen can be deleted; cancel it instead'
      using errcode = '22023';
  end if;
  return old;
end;
$$;

revoke all on function public.guard_rfq_lifecycle() from public, anon, authenticated;

create trigger rfqs_lifecycle
  before update of status or delete on public.rfqs
  for each row execute function public.guard_rfq_lifecycle();
