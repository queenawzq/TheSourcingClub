-- ============================================================================
-- Admin permissions: drop `messages`
-- ----------------------------------------------------------------------------
-- The `messages` permission guarded releasing or rejecting a held message.
-- No screen does either any more: the staff queue was removed, and since
-- 20261109400000 a flagged message is blocked automatically. So the key
-- guarded nothing a person can reach. Three permissions remain: reviews,
-- payments, admins.
--
-- 1. Every saved admin and invitation loses `messages`.
-- 2. The known set (both check constraints, the column default and
--    admin_permission_keys()) is the three keys, so admin_permissions_given()
--    (used by invite_admin and set_admin_permissions) refuses `messages` as an
--    unknown permission.
-- 3. require_admin_permission() loses its `messages` wording.
-- 4. release_held_message / reject_held_message stay guarded, by `reviews`;
--    otherwise identical to 20261211100100.
--
-- Safe while the current site is live: the site sends `messages` only when an
-- admin ticks it, which is now refused as an unknown permission.
-- ============================================================================

-- 1. Saved rows.
update public.platform_admins
   set permissions = array_remove(permissions, 'messages')
 where 'messages' = any (permissions);

update public.admin_invitations
   set permissions = array_remove(permissions, 'messages')
 where 'messages' = any (permissions);

-- 2. The known set.
alter table public.platform_admins
  drop constraint platform_admins_permissions_known;
alter table public.platform_admins
  add constraint platform_admins_permissions_known
  check (permissions <@ array['reviews', 'payments', 'admins']::text[]);
alter table public.platform_admins
  alter column permissions set default array['reviews', 'payments', 'admins']::text[];

alter table public.admin_invitations
  drop constraint admin_invitations_permissions_check;
alter table public.admin_invitations
  add constraint admin_invitations_permissions_check
  check (permissions <@ array['reviews', 'payments', 'admins']::text[]);

create or replace function public.admin_permission_keys()
returns text[]
language sql
immutable
as $$
  select array['reviews', 'payments', 'admins']::text[];
$$;
revoke all on function public.admin_permission_keys() from public, anon;
grant execute on function public.admin_permission_keys() to authenticated, service_role;

-- 3. The check every admin write makes.
create or replace function public.require_admin_permission(permission text)
returns void
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if exists (
    select 1 from public.platform_admins a
     where a.user_id = auth.uid() and permission = any (a.permissions)
  ) then
    return;
  end if;
  raise exception '%', case permission
      when 'reviews'  then 'You don''t have permission to review companies. An admin who manages admins can add it.'
      when 'payments' then 'You don''t have permission to manage payments. An admin who manages admins can add it.'
      when 'admins'   then 'You don''t have permission to manage admins. An admin who manages admins can add it.'
      else 'You don''t have permission to do this.'
    end
    using errcode = '42501', hint = 'admin_permission:' || coalesce(permission, '');
end;
$$;

revoke all on function public.require_admin_permission(text) from public, anon;
grant execute on function public.require_admin_permission(text) to authenticated, service_role;

-- 4. Held messages: no screen calls these; kept guarded, by reviews.
-- release_held_message: reviews
CREATE OR REPLACE FUNCTION public.release_held_message(target_message uuid, note text DEFAULT NULL::text)
 RETURNS messages
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  m public.messages;
begin
  if not public.is_platform_admin() then
    raise exception 'releasing a message is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');

  select * into m from public.messages where id = target_message for update;
  if not found then
    raise exception 'message not found' using errcode = 'P0002';
  end if;
  if not (m.delivery = 'held'
          or (m.delivery = 'checking' and m.created_at < now() - interval '2 minutes')) then
    raise exception 'that message is %; only a held one can be released', m.delivery
      using errcode = '22023';
  end if;

  update public.messages set delivery = 'delivered', delivered_at = now()
   where id = m.id returning * into m;

  insert into public.message_screenings (message_id, decision, decided_by, decided_at, decision_note)
  values (m.id, 'released', auth.uid(), now(), nullif(btrim(coalesce(note, '')), ''))
  on conflict (message_id) do update
    set decision = excluded.decision, decided_by = excluded.decided_by,
        decided_at = excluded.decided_at, decision_note = excluded.decision_note;

  -- The recipient is told exactly as if it had just been sent; the sender is
  -- not told anything, because from their side it simply went.
  perform public.announce_message(m.id);

  return m;
end;
$function$;

-- reject_held_message: reviews
CREATE OR REPLACE FUNCTION public.reject_held_message(target_message uuid, note text)
 RETURNS messages
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  m         public.messages;
  t         public.message_threads;
  recipient text;
  subject   text;
begin
  if not public.is_platform_admin() then
    raise exception 'rejecting a message is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');

  if length(btrim(coalesce(note, ''))) = 0 then
    raise exception 'say why it was not delivered; the sender sees this' using errcode = '22023';
  end if;

  select * into m from public.messages where id = target_message for update;
  if not found then
    raise exception 'message not found' using errcode = 'P0002';
  end if;
  if not (m.delivery = 'held'
          or (m.delivery = 'checking' and m.created_at < now() - interval '2 minutes')) then
    raise exception 'that message is %; only a held one can be rejected', m.delivery
      using errcode = '22023';
  end if;

  update public.messages set delivery = 'rejected', review_note = btrim(note)
   where id = m.id returning * into m;

  insert into public.message_screenings (message_id, decision, decided_by, decided_at, decision_note)
  values (m.id, 'rejected', auth.uid(), now(), btrim(note))
  on conflict (message_id) do update
    set decision = excluded.decision, decided_by = excluded.decided_by,
        decided_at = excluded.decided_at, decision_note = excluded.decision_note;

  select * into t from public.message_threads where id = m.thread_id;

  select name into recipient from public.orgs
   where id = case when t.brand_org_id = m.sender_org_id
                   then t.factory_org_id else t.brand_org_id end;

  if t.order_id is not null then
    select order_number into subject from public.production_orders where id = t.order_id;
  else
    select coalesce(nullif(btrim(title), ''), 'your request') into subject
    from public.rfqs where id = t.rfq_id;
  end if;

  insert into public.notifications
    (org_id, kind, subject_type, subject_id, order_id, title, body)
  values (
    m.sender_org_id, 'message_rejected', 'thread', t.id, t.order_id,
    format('Your message to %s about %s was not delivered', recipient, subject),
    btrim(note)
  );

  return m;
end;
$function$;
