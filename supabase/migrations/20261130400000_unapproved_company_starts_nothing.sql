-- A company TSC has not approved starts no business (audit TSC-25).
--
-- The app shows a company the onboarding pages until staff approve it
-- (src/app/main.jsx: verification_status <> 'verified'), and that was the
-- only thing stopping it. The database checked the OTHER side (an invited
-- factory must be verified, award_quote checks the winning factory) but never
-- the company acting. So a brand nobody approved, or one staff declined,
-- could through the API publish requests (and have TSC email up to 20
-- matching factories a title it chose), invite factories, open a conversation
-- with any factory, message and ring it, award a quote, start the order and
-- pay by card. A factory waiting for review could message and ring the brand
-- behind any open request.
--
-- Now a signed-in person acting for a company that is not verified (as the
-- kind of company it is now: a brand by brand_profiles, a factory by
-- factory_profiles) cannot:
--   - create a request, or publish one or open it to every factory;
--   - invite a factory;
--   - open a new conversation on a request;
--   - send a message or start a call in a conversation with no order behind
--     it (thread_has_contract);
--   - start an order (award_quote inserts it).
-- Sending a quote already needs a verified factory (submit_quote).
--
-- What is already under way carries on: an order's conversation, messages
-- and calls where an order exists, steps, approvals and payments are not
-- checked, so a company staff send back for more information never freezes
-- an order halfway. Answering, declining or cancelling a call is not checked
-- either.
--
-- One trigger function on the six tables these actions write, so no
-- function body is copied here. It applies to requests made as a signed-in
-- person, directly or through a security-definer function: inside one,
-- current_user is the owner but the role setting is still 'authenticated'.
-- The server key, staff tools that run as service_role, and migrations are
-- not checked.

create or replace function public.org_is_approved(target_org uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.orgs o
     where o.id = target_org
       and ((o.type = 'brand' and exists (
               select 1 from public.brand_profiles b
                where b.org_id = o.id and b.verification_status = 'verified'))
         or (o.type = 'factory' and exists (
               select 1 from public.factory_profiles f
                where f.org_id = o.id and f.verification_status = 'verified')))
  );
$$;

revoke all on function public.org_is_approved(uuid) from public, anon, authenticated;

create or replace function public.guard_company_approved()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  acting uuid;
begin
  if coalesce(current_setting('role', true), '') <> 'authenticated' then
    return new;
  end if;

  if tg_table_name = 'rfqs' then
    -- Creating a request, publishing it, or opening it to every factory.
    -- Editing or cancelling one is not new business.
    if tg_op = 'UPDATE'
       and not (new.status = 'open'
                and (old.status is distinct from 'open' or old.visibility is distinct from new.visibility)) then
      return new;
    end if;
    acting := new.brand_org_id;

  elsif tg_table_name = 'rfq_invitations' then
    select r.brand_org_id into acting from public.rfqs r where r.id = new.rfq_id;

  elsif tg_table_name = 'production_orders' then
    acting := new.brand_org_id;

  elsif tg_table_name = 'message_threads' then
    -- An order's conversation, a conversation that already exists (open_rfq_thread
    -- inserts with on conflict do nothing, and a before trigger runs first), and
    -- one on a request this factory holds an order on are all existing business.
    if new.order_id is not null
       or exists (select 1 from public.message_threads t
                   where t.rfq_id = new.rfq_id and t.factory_org_id = new.factory_org_id)
       or exists (select 1 from public.production_orders o
                   where o.rfq_id = new.rfq_id and o.factory_org_id = new.factory_org_id
                     and o.brand_org_id = new.brand_org_id) then
      return new;
    end if;
    acting := case
      when public.is_org_member(new.brand_org_id) then new.brand_org_id
      when public.is_org_member(new.factory_org_id) then new.factory_org_id
    end;

  elsif tg_table_name = 'messages' then
    if public.thread_has_contract(new.thread_id) then
      return new;
    end if;
    acting := new.sender_org_id;

  elsif tg_table_name = 'calls' then
    if public.thread_has_contract(new.thread_id) then
      return new;
    end if;
    acting := new.proposer_org_id;
  end if;

  if acting is not null and not public.org_is_approved(acting) then
    raise exception 'TSC has not approved this company yet'
      using errcode = '42501', hint = 'company_not_approved';
  end if;
  return new;
end;
$$;

revoke all on function public.guard_company_approved() from public, anon, authenticated;

create trigger rfqs_company_approved
  before insert or update of status, visibility on public.rfqs
  for each row execute function public.guard_company_approved();

create trigger rfq_invitations_company_approved
  before insert on public.rfq_invitations
  for each row execute function public.guard_company_approved();

create trigger message_threads_company_approved
  before insert on public.message_threads
  for each row execute function public.guard_company_approved();

create trigger messages_company_approved
  before insert on public.messages
  for each row execute function public.guard_company_approved();

create trigger calls_company_approved
  before insert on public.calls
  for each row execute function public.guard_company_approved();

create trigger production_orders_company_approved
  before insert on public.production_orders
  for each row execute function public.guard_company_approved();
