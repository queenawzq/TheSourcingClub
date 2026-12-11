-- ============================================================================
-- Admin team: permissions, invitations and email switches
-- ----------------------------------------------------------------------------
-- Admin Settings gets two sections: who is on the admin team (with what they
-- may do), and which staff emails each admin receives.
--
-- Permissions (platform_admins.permissions), four keys:
--   reviews   verification decisions, requests for information, document
--             and evidence review, credit adjustments, the review page's
--             records
--   payments  the payments board, payouts, withdrawals, refunds, disputes,
--             payment providers
--   messages  releasing or rejecting a held message
--   admins    inviting admins, changing their permissions, removing them
-- Reading the console stays open to every admin. Every existing row gets all
-- four, and a row inserted without them (the seed, the tests, a person
-- added by hand) gets all four too, so nobody loses anything.
-- The write functions check the permission right after is_platform_admin()
-- (20261211100100); require_admin_permission() is that check.
--
-- Guards: the last admin holding `admins` cannot be removed or lose it; an
-- admin cannot change their own permissions or remove themselves; removing
-- an admin deletes the platform_admins row and leaves the account. Every
-- change is written to admin_team_events (who, when, what).
--
-- Invitations: an admin with `admins` enters an email and the permissions.
-- The link carries a random token; only its SHA-256 is stored. Accepting
-- needs the token AND a signed-in account on the invited address: "Confirm
-- email" is off, so the address alone proves nothing (20261124700000), and
-- the token proves the mailbox was read. Seven days, revocable; resending
-- makes a new token and seven more days.
--
-- Email switches (admin_email_preferences): per admin, four groups, a
-- missing row is every switch on. enqueue_admin_email() now chooses its
-- recipients by them, and by permission: profile emails go only to admins
-- with `reviews`, money emails only to admins with `payments`.
--
-- Nothing here is readable or writable from a browser except through the
-- functions. Safe with the live site while applied: new columns with
-- defaults, new tables, new functions, one replaced function with the same
-- signature.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- platform_admins: permissions and who added them
-- ---------------------------------------------------------------------------
create or replace function public.admin_permission_keys()
returns text[]
language sql
immutable
as $$
  select array['reviews', 'payments', 'messages', 'admins']::text[];
$$;
grant execute on function public.admin_permission_keys() to authenticated, service_role;

alter table public.platform_admins
  add column permissions text[] not null default array['reviews', 'payments', 'messages', 'admins']::text[],
  add column added_by uuid references auth.users (id) on delete set null;

alter table public.platform_admins
  add constraint platform_admins_permissions_known
  check (permissions <@ array['reviews', 'payments', 'messages', 'admins']::text[]);

-- Read through RLS (admins only), written only by the functions below. The
-- stack's default privileges had given every signed-in account insert,
-- update, delete and truncate here; RLS stopped the first three, and none is
-- needed.
revoke insert, update, delete, truncate on public.platform_admins from anon, authenticated;

-- ---------------------------------------------------------------------------
-- require_admin_permission: the check every admin write makes
-- ---------------------------------------------------------------------------
-- Raises unless the caller is an admin holding `permission`. The message is
-- what the screen shows, as it is.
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
      when 'messages' then 'You don''t have permission to manage messages. An admin who manages admins can add it.'
      when 'admins'   then 'You don''t have permission to manage admins. An admin who manages admins can add it.'
      else 'You don''t have permission to do this.'
    end
    using errcode = '42501', hint = 'admin_permission:' || coalesce(permission, '');
end;
$$;

revoke all on function public.require_admin_permission(text) from public, anon;
grant execute on function public.require_admin_permission(text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- admin_team_events: the record of every change to the team
-- ---------------------------------------------------------------------------
create table public.admin_team_events (
  id             uuid primary key default gen_random_uuid(),
  kind           text not null check (kind in (
                   'invited', 'invitation_resent', 'invitation_revoked', 'invitation_accepted',
                   'permissions_changed', 'removed')),
  actor          uuid references auth.users (id) on delete set null,
  subject_user   uuid references auth.users (id) on delete set null,
  subject_email  text,
  invitation_id  uuid,
  permissions    text[],
  previous       text[],
  created_at     timestamptz not null default now()
);

alter table public.admin_team_events enable row level security;
revoke all on public.admin_team_events from public, anon, authenticated;
grant select, insert on public.admin_team_events to service_role;

-- ---------------------------------------------------------------------------
-- admin_invitations
-- ---------------------------------------------------------------------------
create table public.admin_invitations (
  id           uuid primary key default gen_random_uuid(),
  email        text not null check (email = lower(btrim(email)) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  permissions  text[] not null default '{}'::text[]
               check (permissions <@ array['reviews', 'payments', 'messages', 'admins']::text[]),
  token_hash   text not null unique,
  invited_by   uuid references auth.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  sent_at      timestamptz not null default now(),
  expires_at   timestamptz not null default now() + interval '7 days',
  accepted_at  timestamptz,
  accepted_by  uuid references auth.users (id) on delete set null,
  revoked_at   timestamptz,
  revoked_by   uuid references auth.users (id) on delete set null
);

-- One open invitation per address; an expired one is closed when a new one is made.
create unique index admin_invitations_one_open
  on public.admin_invitations (email)
  where accepted_at is null and revoked_at is null;

alter table public.admin_invitations enable row level security;
revoke all on public.admin_invitations from public, anon, authenticated;
grant select on public.admin_invitations to service_role;

-- ---------------------------------------------------------------------------
-- admin_email_preferences: each admin's email switches
-- ---------------------------------------------------------------------------
create table public.admin_email_preferences (
  user_id     uuid primary key references auth.users (id) on delete cascade,
  signups     boolean not null default true,
  reviews     boolean not null default true,
  rfqs        boolean not null default true,
  money       boolean not null default true,
  updated_at  timestamptz not null default now()
);

alter table public.admin_email_preferences enable row level security;
revoke all on public.admin_email_preferences from public, anon, authenticated;
grant select, delete on public.admin_email_preferences to service_role;

-- Which switch an event belongs to, and which permission it needs (null: none).
create or replace function public.admin_email_group(event_kind text)
returns text
language sql
immutable
as $$
  select case
    when event_kind = 'company_created' then 'signups'
    when event_kind in ('profile_submitted', 'profile_resubmitted') then 'reviews'
    when event_kind = 'rfq_published' then 'rfqs'
    when event_kind in ('withdrawal_requested', 'payout_failed', 'refund_failed') then 'money'
  end;
$$;

create or replace function public.admin_email_group_permission(email_group text)
returns text
language sql
immutable
as $$
  select case email_group when 'reviews' then 'reviews' when 'money' then 'payments' end;
$$;

-- True when this admin gets this group's emails: the switch is on (a missing
-- row is on) and, for profile and money emails, they hold the permission.
create or replace function public.admin_wants_email(admin_user uuid, email_group text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
      from public.platform_admins a
      left join public.admin_email_preferences p on p.user_id = a.user_id
     where a.user_id = admin_user
       and case email_group
             when 'signups' then coalesce(p.signups, true)
             when 'reviews' then coalesce(p.reviews, true)
             when 'rfqs'    then coalesce(p.rfqs, true)
             when 'money'   then coalesce(p.money, true)
             else true
           end
       and (public.admin_email_group_permission(email_group) is null
            or public.admin_email_group_permission(email_group) = any (a.permissions))
  );
$$;

revoke all on function public.admin_wants_email(uuid, text) from public, anon, authenticated;
grant execute on function public.admin_wants_email(uuid, text) to service_role;

-- Pending emails to someone who no longer wants them (a switch turned off, a
-- permission taken away, removed from the team) are skipped, not sent.
create or replace function public.skip_unwanted_admin_emails(admin_user uuid)
returns void
language sql
security definer
set search_path = public, pg_temp
as $$
  update public.admin_email_outbox o
     set status = 'skipped', last_error = 'switched off or not allowed', claimed_at = null
    from public.admin_email_events e
   where e.id = o.event_id
     and o.recipient_user_id = admin_user
     and o.status = 'pending'
     and not public.admin_wants_email(admin_user, public.admin_email_group(e.kind));
$$;

revoke all on function public.skip_unwanted_admin_emails(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- enqueue_admin_email: recipients chosen by switch and permission
-- ---------------------------------------------------------------------------
-- Same signature and behaviour as 20261210200000, except for who is chosen.
create or replace function public.enqueue_admin_email(
  event_kind text,
  event_key  text,
  target_org uuid,
  subject    uuid,
  details    jsonb default '{}'::jsonb,
  notify     boolean default true
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  event_id uuid;
begin
  insert into public.admin_email_events (kind, dedupe_key, org_id, subject_id, data, notified)
  values (event_kind, event_key, target_org, subject, coalesce(details, '{}'::jsonb), notify)
  on conflict (dedupe_key) do nothing
  returning id into event_id;

  if event_id is null or not notify then
    return event_id;
  end if;

  insert into public.admin_email_outbox (event_id, recipient_user_id, recipient_email)
  select event_id, a.user_id, x.email
    from public.platform_admins a
    join auth.users u on u.id = a.user_id
    left join public.user_profiles p on p.id = a.user_id
   cross join lateral (select coalesce(nullif(btrim(p.email), ''), nullif(btrim(u.email::text), '')) as email) x
   where x.email is not null
     and public.admin_wants_email(a.user_id, public.admin_email_group(event_kind))
  on conflict do nothing;

  return event_id;
end;
$$;

revoke all on function public.enqueue_admin_email(text, text, uuid, uuid, jsonb, boolean) from public, anon, authenticated;
grant execute on function public.enqueue_admin_email(text, text, uuid, uuid, jsonb, boolean) to service_role;

-- ---------------------------------------------------------------------------
-- my_admin_email_preferences / set_admin_email_preference
-- ---------------------------------------------------------------------------
create or replace function public.my_admin_email_preferences()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  result jsonb;
begin
  if not public.is_platform_admin() then
    raise exception 'admin settings are limited to platform staff' using errcode = '42501';
  end if;

  select jsonb_build_object(
           'signups', coalesce(p.signups, true),
           'reviews', coalesce(p.reviews, true),
           'rfqs', coalesce(p.rfqs, true),
           'money', coalesce(p.money, true),
           'permissions', to_jsonb(a.permissions))
    into result
    from public.platform_admins a
    left join public.admin_email_preferences p on p.user_id = a.user_id
   where a.user_id = auth.uid();
  return result;
end;
$$;

revoke all on function public.my_admin_email_preferences() from public, anon;
grant execute on function public.my_admin_email_preferences() to authenticated;

create or replace function public.set_admin_email_preference(category text, enabled boolean)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'admin settings are limited to platform staff' using errcode = '42501';
  end if;
  if category is null or category not in ('signups', 'reviews', 'rfqs', 'money') then
    raise exception 'unknown email group' using errcode = '22023';
  end if;
  if enabled is null then
    raise exception 'say on or off' using errcode = '22023';
  end if;

  insert into public.admin_email_preferences (user_id, signups, reviews, rfqs, money, updated_at)
  values (auth.uid(),
          case when category = 'signups' then enabled else true end,
          case when category = 'reviews' then enabled else true end,
          case when category = 'rfqs' then enabled else true end,
          case when category = 'money' then enabled else true end,
          now())
  on conflict (user_id) do update
     set signups = case when category = 'signups' then enabled else admin_email_preferences.signups end,
         reviews = case when category = 'reviews' then enabled else admin_email_preferences.reviews end,
         rfqs    = case when category = 'rfqs' then enabled else admin_email_preferences.rfqs end,
         money   = case when category = 'money' then enabled else admin_email_preferences.money end,
         updated_at = now();

  perform public.skip_unwanted_admin_emails(auth.uid());
  return public.my_admin_email_preferences();
end;
$$;

revoke all on function public.set_admin_email_preference(text, boolean) from public, anon;
grant execute on function public.set_admin_email_preference(text, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- admin_team: the team, open invitations, and the caller's own permissions
-- ---------------------------------------------------------------------------
create or replace function public.admin_team()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'the admin team is limited to platform staff' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'me', (select jsonb_build_object('user_id', a.user_id, 'permissions', to_jsonb(a.permissions))
             from public.platform_admins a where a.user_id = auth.uid()),
    'admins', coalesce((
      select jsonb_agg(jsonb_build_object(
               'user_id', a.user_id,
               'name', nullif(btrim(coalesce(p.full_name, '')), ''),
               'email', coalesce(nullif(btrim(p.email), ''), u.email::text),
               'permissions', to_jsonb(a.permissions),
               'added_at', a.created_at,
               'is_me', a.user_id = auth.uid())
             order by a.created_at, a.user_id)
        from public.platform_admins a
        join auth.users u on u.id = a.user_id
        left join public.user_profiles p on p.id = a.user_id), '[]'::jsonb),
    'invitations', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', i.id,
               'email', i.email,
               'permissions', to_jsonb(i.permissions),
               'sent_at', i.sent_at,
               'expires_at', i.expires_at,
               'expired', i.expires_at <= now(),
               'invited_by', nullif(btrim(coalesce(p.full_name, '')), ''))
             order by i.sent_at desc)
        from public.admin_invitations i
        left join public.user_profiles p on p.id = i.invited_by
       where i.accepted_at is null and i.revoked_at is null), '[]'::jsonb));
end;
$$;

revoke all on function public.admin_team() from public, anon;
grant execute on function public.admin_team() to authenticated;

-- The permissions given, checked and in the usual order.
create or replace function public.admin_permissions_given(given text[])
returns text[]
language plpgsql
immutable
as $$
declare
  cleaned text[];
begin
  if given is null then
    raise exception 'choose what they can do' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(given) g(key) where g.key is null or not (g.key = any (public.admin_permission_keys()))) then
    raise exception 'unknown permission' using errcode = '22023';
  end if;
  select coalesce(array_agg(k.key order by k.n), '{}'::text[])
    into cleaned
    from unnest(public.admin_permission_keys()) with ordinality k(key, n)
   where k.key = any (given);
  return cleaned;
end;
$$;

-- A new random token: two v4 UUIDs, 244 random bits, as 64 hex characters.
create or replace function public.admin_invitation_token()
returns text
language sql
volatile
as $$
  select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
$$;

create or replace function public.admin_token_hash(token text)
returns text
language sql
immutable
as $$
  select encode(sha256(convert_to(coalesce(token, ''), 'UTF8')), 'hex');
$$;

revoke all on function public.admin_invitation_token() from public, anon, authenticated;
revoke all on function public.admin_token_hash(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- invite_admin
-- ---------------------------------------------------------------------------
-- Returns the invitation with its token: the only time the token exists in
-- the clear. The caller (api/admin-invite) puts it in the email.
create or replace function public.invite_admin(invite_email text, invite_permissions text[])
returns table (id uuid, email text, permissions text[], expires_at timestamptz, token text)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
#variable_conflict use_column
declare
  address text := lower(btrim(coalesce(invite_email, '')));
  given text[];
  fresh text := public.admin_invitation_token();
  saved public.admin_invitations;
begin
  if not public.is_platform_admin() then
    raise exception 'inviting admins is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('admins');

  given := public.admin_permissions_given(invite_permissions);
  if address !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'Enter a valid email address.' using errcode = '22023', hint = 'email_invalid';
  end if;
  if exists (
    select 1 from public.platform_admins a join auth.users u on u.id = a.user_id
     where lower(u.email::text) = address
  ) then
    raise exception 'This person is already an admin.' using errcode = '23505', hint = 'already_admin';
  end if;

  -- An expired invitation to the same address is closed, so a new one can be made.
  update public.admin_invitations i
     set revoked_at = now(), revoked_by = auth.uid()
   where i.email = address and i.accepted_at is null and i.revoked_at is null and i.expires_at <= now();

  if exists (select 1 from public.admin_invitations i
              where i.email = address and i.accepted_at is null and i.revoked_at is null) then
    raise exception 'This address already has an open invitation. Resend it from Invited.' using errcode = '23505', hint = 'already_invited';
  end if;

  insert into public.admin_invitations (email, permissions, token_hash, invited_by)
  values (address, given, public.admin_token_hash(fresh), auth.uid())
  returning * into saved;

  insert into public.admin_team_events (kind, actor, subject_email, invitation_id, permissions)
  values ('invited', auth.uid(), address, saved.id, given);

  return query select saved.id, saved.email, saved.permissions, saved.expires_at, fresh;
end;
$$;

revoke all on function public.invite_admin(text, text[]) from public, anon;
grant execute on function public.invite_admin(text, text[]) to authenticated;

-- ---------------------------------------------------------------------------
-- resend_admin_invitation: a new token and seven more days
-- ---------------------------------------------------------------------------
create or replace function public.resend_admin_invitation(target_invitation uuid)
returns table (id uuid, email text, permissions text[], expires_at timestamptz, token text)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
#variable_conflict use_column
declare
  fresh text := public.admin_invitation_token();
  saved public.admin_invitations;
begin
  if not public.is_platform_admin() then
    raise exception 'inviting admins is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('admins');

  select * into saved from public.admin_invitations i where i.id = target_invitation for update;
  if not found or saved.accepted_at is not null or saved.revoked_at is not null then
    raise exception 'This invitation is no longer open.' using errcode = 'P0002', hint = 'invitation_closed';
  end if;
  if saved.sent_at > now() - interval '1 minute' then
    raise exception 'This invitation was just sent. Wait a minute before sending it again.' using errcode = '54000', hint = 'too_soon';
  end if;

  update public.admin_invitations i
     set token_hash = public.admin_token_hash(fresh), sent_at = now(), expires_at = now() + interval '7 days'
   where i.id = saved.id
  returning * into saved;

  insert into public.admin_team_events (kind, actor, subject_email, invitation_id, permissions)
  values ('invitation_resent', auth.uid(), saved.email, saved.id, saved.permissions);

  return query select saved.id, saved.email, saved.permissions, saved.expires_at, fresh;
end;
$$;

revoke all on function public.resend_admin_invitation(uuid) from public, anon;
grant execute on function public.resend_admin_invitation(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- revoke_admin_invitation
-- ---------------------------------------------------------------------------
create or replace function public.revoke_admin_invitation(target_invitation uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  saved public.admin_invitations;
begin
  if not public.is_platform_admin() then
    raise exception 'inviting admins is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('admins');

  update public.admin_invitations i
     set revoked_at = now(), revoked_by = auth.uid()
   where i.id = target_invitation and i.accepted_at is null and i.revoked_at is null
  returning * into saved;
  if not found then
    raise exception 'This invitation is no longer open.' using errcode = 'P0002', hint = 'invitation_closed';
  end if;

  insert into public.admin_team_events (kind, actor, subject_email, invitation_id, permissions)
  values ('invitation_revoked', auth.uid(), saved.email, saved.id, saved.permissions);
end;
$$;

revoke all on function public.revoke_admin_invitation(uuid) from public, anon;
grant execute on function public.revoke_admin_invitation(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- admin_invitation_preview (server only): what the link's page may say
-- ---------------------------------------------------------------------------
-- The address and whether it is still open, for the page the link opens
-- before anyone signs in. Only the server calls it, with the token.
create or replace function public.admin_invitation_preview(token text)
returns table (email text, state text, expires_at timestamptz)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select i.email,
         case
           when i.accepted_at is not null then 'accepted'
           when i.revoked_at is not null then 'revoked'
           when i.expires_at <= now() then 'expired'
           else 'open'
         end,
         i.expires_at
    from public.admin_invitations i
   where i.token_hash = public.admin_token_hash(token);
$$;

revoke all on function public.admin_invitation_preview(text) from public, anon, authenticated;
grant execute on function public.admin_invitation_preview(text) to service_role;

-- ---------------------------------------------------------------------------
-- accept_admin_invitation: the signed-in invitee joins the team
-- ---------------------------------------------------------------------------
create or replace function public.accept_admin_invitation(token text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  saved public.admin_invitations;
  caller_email text;
begin
  select * into saved from public.admin_invitations i
   where i.token_hash = public.admin_token_hash(token)
     for update;
  if not found then
    raise exception 'This invitation link isn''t valid. Ask the admin who invited you to send it again.' using errcode = 'P0002', hint = 'invitation_unknown';
  end if;
  if saved.revoked_at is not null then
    raise exception 'This invitation was withdrawn. Ask an admin to invite you again.' using errcode = '42501', hint = 'invitation_revoked';
  end if;
  if saved.accepted_at is not null then
    raise exception 'This invitation has already been used.' using errcode = '42501', hint = 'invitation_used';
  end if;
  if saved.expires_at <= now() then
    raise exception 'This invitation has expired. Ask an admin to send it again.' using errcode = '42501', hint = 'invitation_expired';
  end if;

  select lower(u.email::text) into caller_email from auth.users u where u.id = auth.uid();
  if caller_email is null then
    raise exception 'Sign in to accept this invitation.' using errcode = '42501', hint = 'signed_out';
  end if;
  if caller_email <> saved.email then
    raise exception 'This invitation is for %. You''re signed in as %.', saved.email, caller_email
      using errcode = '42501', hint = 'invitation_wrong_email';
  end if;

  insert into public.platform_admins (user_id, note, permissions, added_by)
  values (auth.uid(), 'accepted an admin invitation', saved.permissions, saved.invited_by)
  on conflict (user_id) do nothing;

  update public.admin_invitations i
     set accepted_at = now(), accepted_by = auth.uid()
   where i.id = saved.id;

  insert into public.admin_team_events (kind, actor, subject_user, subject_email, invitation_id, permissions)
  values ('invitation_accepted', auth.uid(), auth.uid(), saved.email, saved.id, saved.permissions);

  return jsonb_build_object('permissions', to_jsonb(
    (select a.permissions from public.platform_admins a where a.user_id = auth.uid())));
end;
$$;

revoke all on function public.accept_admin_invitation(text) from public, anon;
grant execute on function public.accept_admin_invitation(text) to authenticated;

-- ---------------------------------------------------------------------------
-- set_admin_permissions / remove_admin
-- ---------------------------------------------------------------------------
create or replace function public.set_admin_permissions(target_user uuid, new_permissions text[])
returns text[]
language plpgsql
security definer
set search_path = public, pg_temp
as $$
#variable_conflict use_column
declare
  given text[];
  before_change text[];
begin
  if not public.is_platform_admin() then
    raise exception 'managing admins is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('admins');

  given := public.admin_permissions_given(new_permissions);
  if target_user = auth.uid() then
    raise exception 'You can''t change your own permissions. Ask another admin who manages admins.' using errcode = '42501', hint = 'own_permissions';
  end if;

  -- Every admin row is locked, so two admins cannot each take `admins` from
  -- the other at the same moment.
  perform 1 from public.platform_admins for update;
  select a.permissions into before_change from public.platform_admins a where a.user_id = target_user;
  if not found then
    raise exception 'This person is no longer an admin.' using errcode = 'P0002', hint = 'not_admin';
  end if;
  if 'admins' = any (before_change) and not ('admins' = any (given))
     and not exists (select 1 from public.platform_admins a
                      where a.user_id <> target_user and 'admins' = any (a.permissions)) then
    raise exception 'At least one admin must be able to manage admins.' using errcode = '42501', hint = 'last_admins_holder';
  end if;

  update public.platform_admins a set permissions = given where a.user_id = target_user;

  insert into public.admin_team_events (kind, actor, subject_user, permissions, previous)
  values ('permissions_changed', auth.uid(), target_user, given, before_change);

  perform public.skip_unwanted_admin_emails(target_user);
  return given;
end;
$$;

revoke all on function public.set_admin_permissions(uuid, text[]) from public, anon;
grant execute on function public.set_admin_permissions(uuid, text[]) to authenticated;

create or replace function public.remove_admin(target_user uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  before_change text[];
  address text;
begin
  if not public.is_platform_admin() then
    raise exception 'managing admins is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('admins');

  if target_user = auth.uid() then
    raise exception 'You can''t remove yourself. Ask another admin who manages admins.' using errcode = '42501', hint = 'own_permissions';
  end if;

  perform 1 from public.platform_admins for update;
  select a.permissions into before_change from public.platform_admins a where a.user_id = target_user;
  if not found then
    raise exception 'This person is no longer an admin.' using errcode = 'P0002', hint = 'not_admin';
  end if;
  if 'admins' = any (before_change)
     and not exists (select 1 from public.platform_admins a
                      where a.user_id <> target_user and 'admins' = any (a.permissions)) then
    raise exception 'At least one admin must be able to manage admins.' using errcode = '42501', hint = 'last_admins_holder';
  end if;

  select lower(u.email::text) into address from auth.users u where u.id = target_user;
  delete from public.platform_admins a where a.user_id = target_user;

  insert into public.admin_team_events (kind, actor, subject_user, subject_email, previous)
  values ('removed', auth.uid(), target_user, address, before_change);

  -- No longer staff: nothing waiting is sent to them.
  update public.admin_email_outbox o
     set status = 'skipped', last_error = 'no longer an admin', claimed_at = null
   where o.recipient_user_id = target_user and o.status = 'pending';
end;
$$;

revoke all on function public.remove_admin(uuid) from public, anon;
grant execute on function public.remove_admin(uuid) to authenticated;

revoke all on function public.admin_permissions_given(text[]) from public, anon, authenticated;
revoke all on function public.admin_email_group(text) from public, anon, authenticated;
revoke all on function public.admin_email_group_permission(text) from public, anon, authenticated;
