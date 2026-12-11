-- ============================================================================
-- Admin team: the review round's fixes
-- ----------------------------------------------------------------------------
-- 1. Permissions on three more admin writes, right after the staff check:
--    admin_close_order (payments), admin_delete_brand and admin_delete_factory
--    (reviews). Each is its current definition with that one line added:
--    same signature, so its grants stay as they were.
-- 2. A company member's address is not invited to the admin team, and a
--    company member cannot accept an invitation: staff accounts are separate
--    from company accounts, so nobody reviews or pays their own company.
-- 3. A link replaced by a newer one (Resend, or a new invitation after it
--    expired or was withdrawn) says so, instead of "isn't valid": resending
--    keeps the old token's hash in previous_token_hashes.
-- 4. Two invitations to one address at the same moment: the second gets the
--    same sentence as an open invitation, not the unique index's error.
-- 5. admin_permission_keys() is not granted to anon.
-- Safe with the live site while applied: one new column with a default, and
-- same-signature replacements.
-- ============================================================================

revoke all on function public.admin_permission_keys() from public, anon;
grant execute on function public.admin_permission_keys() to authenticated, service_role;

alter table public.admin_invitations
  add column previous_token_hashes text[] not null default '{}'::text[];

-- A company member's account: in any company's org_members.
create or replace function public.is_company_account_email(address text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from auth.users u join public.org_members m on m.user_id = u.id
     where lower(u.email::text) = lower(btrim(coalesce(address, '')))
  );
$$;
revoke all on function public.is_company_account_email(text) from public, anon, authenticated;

-- How an invitation that is not open reads when a newer one is open for the
-- same address: 'replaced'. Otherwise its own state.
create or replace function public.admin_invitation_state(saved public.admin_invitations, by_old_token boolean)
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select case
    when saved.accepted_at is not null then 'accepted'
    when by_old_token
      or ((saved.revoked_at is not null or saved.expires_at <= now())
          and exists (select 1 from public.admin_invitations n
                       where n.email = saved.email and n.id <> saved.id and n.created_at > saved.created_at
                         and n.accepted_at is null and n.revoked_at is null and n.expires_at > now()))
      then 'replaced'
    when saved.revoked_at is not null then 'revoked'
    when saved.expires_at <= now() then 'expired'
    else 'open'
  end;
$$;
revoke all on function public.admin_invitation_state(public.admin_invitations, boolean) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- invite_admin: company addresses refused; the race reads as an open invitation
-- ---------------------------------------------------------------------------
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
  if public.is_company_account_email(address) then
    raise exception 'This address belongs to a company account. Invite a separate staff address.' using errcode = '22023', hint = 'company_address';
  end if;

  update public.admin_invitations i
     set revoked_at = now(), revoked_by = auth.uid()
   where i.email = address and i.accepted_at is null and i.revoked_at is null and i.expires_at <= now();

  if exists (select 1 from public.admin_invitations i
              where i.email = address and i.accepted_at is null and i.revoked_at is null) then
    raise exception 'This address already has an open invitation. Resend it from Invited.' using errcode = '23505', hint = 'already_invited';
  end if;

  begin
    insert into public.admin_invitations (email, permissions, token_hash, invited_by)
    values (address, given, public.admin_token_hash(fresh), auth.uid())
    returning * into saved;
  exception when unique_violation then
    raise exception 'This address already has an open invitation. Resend it from Invited.' using errcode = '23505', hint = 'already_invited';
  end;

  insert into public.admin_team_events (kind, actor, subject_email, invitation_id, permissions)
  values ('invited', auth.uid(), address, saved.id, given);

  return query select saved.id, saved.email, saved.permissions, saved.expires_at, fresh;
end;
$$;

-- ---------------------------------------------------------------------------
-- resend_admin_invitation: the old token is kept, to say "use the latest"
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
  if public.is_company_account_email(saved.email) then
    raise exception 'This address belongs to a company account. Invite a separate staff address.' using errcode = '22023', hint = 'company_address';
  end if;

  update public.admin_invitations i
     set previous_token_hashes = i.previous_token_hashes || i.token_hash,
         token_hash = public.admin_token_hash(fresh), sent_at = now(), expires_at = now() + interval '7 days'
   where i.id = saved.id
  returning * into saved;

  insert into public.admin_team_events (kind, actor, subject_email, invitation_id, permissions)
  values ('invitation_resent', auth.uid(), saved.email, saved.id, saved.permissions);

  return query select saved.id, saved.email, saved.permissions, saved.expires_at, fresh;
end;
$$;

-- ---------------------------------------------------------------------------
-- admin_invitation_preview: 'replaced' for a link a newer one took over
-- ---------------------------------------------------------------------------
create or replace function public.admin_invitation_preview(token text)
returns table (email text, state text, expires_at timestamptz)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select i.email,
         public.admin_invitation_state(i, i.token_hash <> public.admin_token_hash(token)),
         i.expires_at
    from public.admin_invitations i
   where i.token_hash = public.admin_token_hash(token)
      or public.admin_token_hash(token) = any (i.previous_token_hashes)
   limit 1;
$$;

-- ---------------------------------------------------------------------------
-- accept_admin_invitation: replaced links and company accounts refused
-- ---------------------------------------------------------------------------
create or replace function public.accept_admin_invitation(token text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  saved public.admin_invitations;
  state text;
  caller_email text;
begin
  select * into saved from public.admin_invitations i
   where i.token_hash = public.admin_token_hash(token)
      or public.admin_token_hash(token) = any (i.previous_token_hashes)
   limit 1
     for update;
  if not found then
    raise exception 'This invitation link isn''t valid. Ask the admin who invited you to send it again.' using errcode = 'P0002', hint = 'invitation_unknown';
  end if;
  state := public.admin_invitation_state(saved, saved.token_hash <> public.admin_token_hash(token));
  if state = 'replaced' then
    raise exception 'A newer invitation was sent to this address. Use the latest email.' using errcode = '42501', hint = 'invitation_replaced';
  end if;
  if state = 'revoked' then
    raise exception 'This invitation was withdrawn. Ask an admin to invite you again.' using errcode = '42501', hint = 'invitation_revoked';
  end if;
  if state = 'accepted' then
    raise exception 'This invitation has already been used.' using errcode = '42501', hint = 'invitation_used';
  end if;
  if state = 'expired' then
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
  if exists (select 1 from public.org_members m where m.user_id = auth.uid()) then
    raise exception 'This address belongs to a company account. Ask for an invitation to a separate staff address.'
      using errcode = '42501', hint = 'company_address';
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

-- ---------------------------------------------------------------------------
-- Three more admin writes check their permission
-- ---------------------------------------------------------------------------

-- admin_close_order: payments
CREATE OR REPLACE FUNCTION public.admin_close_order(target_order uuid, reason text)
 RETURNS production_orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  o public.production_orders;
begin
  if not public.is_platform_admin() then
    raise exception 'this is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');
  if length(btrim(coalesce(reason, ''))) = 0 then
    raise exception 'a forced close needs a reason; both sides see it' using errcode = '22023';
  end if;

  perform public.close_order(target_order, btrim(reason));
  select * into o from public.production_orders where id = target_order;
  return o;
end;
$function$;

-- admin_delete_brand: reviews
CREATE OR REPLACE FUNCTION public.admin_delete_brand(target_org uuid, confirm_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare company public.orgs; receipt public.admin_factory_deletions;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform staff can delete brands' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  select * into company from public.orgs where id = target_org for update;
  if not found or company.type <> 'brand' then
    raise exception 'Brand not found' using errcode = 'P0002';
  end if;
  if confirm_name is null or btrim(confirm_name) <> company.name then
    raise exception 'Type the exact brand name to confirm deletion' using errcode = '22023';
  end if;
  if exists (select 1 from public.quotes q join public.rfqs r on r.id = q.rfq_id where r.brand_org_id = target_org)
    or exists (select 1 from public.production_orders where factory_org_id = target_org or brand_org_id = target_org)
    or exists (select 1 from public.credit_purchases where org_id = target_org)
    or exists (select 1 from public.stripe_connect_accounts where org_id = target_org)
  then
    raise exception 'This brand has quotes, orders or payment records and cannot be deleted' using errcode = '22023';
  end if;
  insert into public.admin_factory_deletions(org_id, org_name, deleted_by, files)
  select company.id, company.name, auth.uid(), coalesce(jsonb_agg(jsonb_build_object('bucket', d.bucket, 'path', d.storage_path)) filter (where d.id is not null), '[]'::jsonb)
  from public.documents d where d.org_id = target_org
    and d.bucket in ('org-public', 'org-private')
    and split_part(d.storage_path, '/', 1) = target_org::text
  returning * into receipt;
  -- The org lock also serializes new FK references (quotes/orders) against
  -- deletion. Any restrictive reference refuses the whole transaction.
  delete from public.orgs where id = target_org;
  return jsonb_build_object('id', receipt.id, 'name', company.name, 'files', receipt.files);
end;
$function$;

-- admin_delete_factory: reviews
CREATE OR REPLACE FUNCTION public.admin_delete_factory(target_org uuid, confirm_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare company public.orgs; receipt public.admin_factory_deletions;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform staff can delete factories' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  select * into company from public.orgs where id = target_org for update;
  if not found or company.type <> 'factory' then
    raise exception 'Factory not found' using errcode = 'P0002';
  end if;
  if confirm_name is null or btrim(confirm_name) <> company.name then
    raise exception 'Type the exact factory name to confirm deletion' using errcode = '22023';
  end if;
  if exists (select 1 from public.quotes where factory_org_id = target_org)
    or exists (select 1 from public.production_orders where factory_org_id = target_org or brand_org_id = target_org)
    or exists (select 1 from public.credit_purchases where org_id = target_org)
    or exists (select 1 from public.stripe_connect_accounts where org_id = target_org)
  then
    raise exception 'This factory has quotes, orders or payment records and cannot be deleted' using errcode = '22023';
  end if;
  insert into public.admin_factory_deletions(org_id, org_name, deleted_by, files)
  select company.id, company.name, auth.uid(), coalesce(jsonb_agg(jsonb_build_object('bucket', d.bucket, 'path', d.storage_path)) filter (where d.id is not null), '[]'::jsonb)
  from public.documents d where d.org_id = target_org
    and d.bucket in ('org-public', 'org-private')
    and split_part(d.storage_path, '/', 1) = target_org::text
  returning * into receipt;
  -- The org lock also serializes new FK references (quotes/orders) against
  -- deletion. Any restrictive reference refuses the whole transaction.
  delete from public.orgs where id = target_org;
  return jsonb_build_object('id', receipt.id, 'name', company.name, 'files', receipt.files);
end;
$function$;
