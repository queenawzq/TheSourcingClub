-- The verification queue's live signal also fires when evidence is removed.
--
-- 20261220200000 signalled an evidence document's insert only, so a company
-- deleting its registration reached an open queue only on the next fallback
-- re-read. signal_admin_queue() now reads the deleted row (OLD) when there is
-- no NEW, and a second trigger fires on delete.
--
-- Signed-out visitors: admin_queue_signals grants anon nothing (revoked in
-- 20261220200000, pinned again in queue_activity_test.sql). Realtime still
-- answers an anon subscription to any table in supabase_realtime with an
-- empty, unauthorised event on each change; that is Realtime's own handling
-- of a subscriber without access, the same for every published table.

create or replace function public.signal_admin_queue()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  changed jsonb := to_jsonb(coalesce(new, old));
  -- orgs has no org_id: a record field is resolved even in a branch not taken.
  target uuid := (case when tg_table_name = 'orgs' then changed->>'id' else changed->>'org_id' end)::uuid;
begin
  if target is null then
    return null;
  end if;
  -- A company deleted with its documents leaves nothing to signal.
  if not exists (select 1 from public.orgs o where o.id = target) then
    return null;
  end if;
  insert into public.admin_queue_signals (org_id, changed_at)
  values (target, clock_timestamp())
  on conflict (org_id) do update set changed_at = excluded.changed_at;
  return null;
end;
$$;

revoke all on function public.signal_admin_queue() from public, anon, authenticated;

drop trigger if exists documents_delete_signal_admin_queue on public.documents;
create trigger documents_delete_signal_admin_queue
  after delete on public.documents
  for each row when (public.is_evidence_kind(old.kind))
  execute function public.signal_admin_queue();
