-- Staff may approve a company that has not signed the terms (Nov 29 decision).
--
-- 1. The terms guard (20261124310000) is dropped. The terms row on the review
--    page stays as information (org_signed_current_terms, admin_terms_signed).
-- 2. Approving a company that has not finished signup finishes it: the profile
--    is marked complete and a factory is published, as completing onboarding
--    does, so the company lands on its dashboard. Missing fields stay empty.
--    The "profile submitted" email that completing queues is not sent: the
--    company is told it is approved instead.
--
-- Finishing signup normally needs the terms (guard_onboarding_needs_terms,
-- 20261126300000); the guard is copied here to step aside only while
-- admin_review_decision sets the transaction-local flag tsc.staff_approval.
-- A client cannot set it (PostgREST runs no SET) and the function clears it.
--
-- admin_review_decision is a copy of 20261124210000 with step 2 added.
-- Same behaviour; one optional argument added (see below).

drop trigger if exists org_reviews_approval_needs_terms on public.org_reviews;
drop function if exists public.guard_approval_needs_terms();

create or replace function public.guard_onboarding_needs_terms()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.onboarding_completed_at is null
     or (tg_op = 'UPDATE' and old.onboarding_completed_at is not null) then
    return new;
  end if;
  if coalesce(nullif(current_setting('role', true), ''), 'none') <> 'authenticated' then
    return new;
  end if;
  if coalesce(current_setting('tsc.staff_approval', true), '') = 'on' then
    return new;
  end if;
  if not public.org_signed_current_terms(new.org_id) then
    raise exception 'Sign the terms to finish signing up' using errcode = '22023';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_onboarding_needs_terms() from public, anon, authenticated;

-- A decision may say which type of company the staff member was looking at
-- (expected_type): a page left open while another staff member switched the
-- company between brand and factory is refused instead of deciding on a
-- company that is no longer what the page showed. Callers that send none
-- (the site live during the deploy, scripts) decide as before.
drop function if exists public.admin_review_decision_with_tier(uuid, public.org_review_state, text, public.org_review_risk, public.factory_trust_tier);
drop function if exists public.admin_review_decision(uuid, public.org_review_state, text, public.org_review_risk);

create or replace function public.admin_review_decision(
  target_org uuid,
  decision   public.org_review_state,
  note       text default null,
  risk       public.org_review_risk default null,
  expected_type public.org_type default null
)
returns public.org_reviews
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  decided  public.org_reviews;
  is_final boolean := decision in ('approved', 'declined');
  status   public.verification_status;
  prior    public.org_reviews;
  already_told boolean := false;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may decide a review' using errcode = '42501';
  end if;

  -- One decision on a company at a time (the company's row, since a first
  -- review has no review row to lock), and the one before it read under
  -- that lock: a double click ran this twice side by side.
  perform 1 from public.orgs o where o.id = target_org for update;
  if not found then
    raise exception 'org not found' using errcode = 'P0002';
  end if;
  select * into prior from public.org_reviews r where r.org_id = target_org;

  if expected_type is not null
     and expected_type is distinct from (select o.type from public.orgs o where o.id = target_org) then
    raise exception 'the company''s type changed: reload the page and review it again'
      using errcode = '22023';
  end if;

  -- Approving a company that is already approved, or already verified some
  -- other way (a file review, the seed, an older path), tells it nothing
  -- again and keeps the message it was sent, so staff read what the company
  -- received. (Re-approving still sets a new badge, in
  -- admin_review_decision_with_tier.)
  already_told := decision = 'approved' and (
    prior.state is not distinct from 'approved'
    or exists (select 1 from public.factory_profiles f where f.org_id = target_org and f.verification_status = 'verified')
    or exists (select 1 from public.brand_profiles b where b.org_id = target_org and b.verification_status = 'verified'));
  if already_told then
    note := prior.note;
  end if;

  if decision = 'needs_information' and coalesce(btrim(note), '') = '' then
    raise exception 'returning a review needs a note saying what is missing'
      using errcode = '22023';
  end if;

  if decision = 'declined' and coalesce(btrim(note), '') = '' then
    raise exception 'declining a company needs a reason: it is what the company is told'
      using errcode = '22023';
  end if;

  status := case decision
    when 'approved'          then 'verified'::public.verification_status
    when 'declined'          then 'rejected'::public.verification_status
    when 'needs_information' then 'pending'::public.verification_status
    else null
  end;

  insert into public.org_reviews (org_id, state, note, risk, decided_at, decided_by, owner_user_id)
  values (
    target_org,
    decision,
    note,
    risk,
    case when is_final then now() end,
    case when is_final then auth.uid() end,
    auth.uid()
  )
  on conflict (org_id) do update
    set state       = excluded.state,
        -- The note travels with the decision the company is told about: an
        -- approval with no note must not carry the earlier request. Internal
        -- movements keep it.
        note        = case
                        when excluded.state in ('approved', 'declined', 'needs_information')
                          then excluded.note
                        else coalesce(excluded.note, public.org_reviews.note)
                      end,
        risk        = coalesce(excluded.risk, public.org_reviews.risk),
        decided_at  = case when is_final then now() else null end,
        decided_by  = case when is_final then auth.uid() else null end,
        -- An unclaimed review decided straight from the queue belongs to
        -- whoever decided it.
        owner_user_id = coalesce(public.org_reviews.owner_user_id, auth.uid())
  returning * into decided;

  if status is not null then
    update public.factory_profiles set verification_status = status where org_id = target_org;
    update public.brand_profiles   set verification_status = status where org_id = target_org;
  end if;

  -- An approval finishes a signup that was left open. The completion trigger
  -- queues a "profile submitted" email for the owners; remove only what this
  -- transaction queued, so the company hears "approved" and nothing else.
  if decision = 'approved' then
    perform set_config('tsc.staff_approval', 'on', true);
    update public.factory_profiles
       set onboarding_completed_at = coalesce(onboarding_completed_at, now()),
           published_at = coalesce(published_at, now())
     where org_id = target_org and onboarding_completed_at is null;
    update public.brand_profiles
       set onboarding_completed_at = now()
     where org_id = target_org and onboarding_completed_at is null;
    perform set_config('tsc.staff_approval', '', true);
    delete from public.onboarding_submission_email_outbox o
     where o.org_id = target_org and o.status = 'pending' and o.created_at = now();
  end if;

  -- What the company sees. No note is sent on 'in_review' or
  -- 'ready_for_review': those are internal movements and telling a factory
  -- "someone opened your file" is noise.
  -- The same decision again, with the same note, tells the company nothing
  -- new, so it is not told again.
  if already_told
     or (prior.state is not distinct from decision
         and coalesce(btrim(prior.note), '') = coalesce(btrim(note), '')) then
    return decided;
  end if;

  if decision = 'approved' then
    insert into public.notifications (org_id, kind, subject_type, subject_id, title, body)
    values (target_org, 'verification_approved', 'org', target_org,
            'Your profile is verified', note);
  elsif decision = 'declined' then
    insert into public.notifications (org_id, kind, subject_type, subject_id, title, body)
    values (target_org, 'verification_declined', 'org', target_org,
            'We could not verify your profile', note);
  elsif decision = 'needs_information' then
    insert into public.notifications (org_id, kind, subject_type, subject_id, title, body)
    values (target_org, 'verification_needs_information', 'org', target_org,
            'We need a little more information', note);
  end if;

  return decided;
end;
$$;
revoke all on function public.admin_review_decision(uuid, public.org_review_state, text, public.org_review_risk, public.org_type) from public, anon;
grant execute on function public.admin_review_decision(uuid, public.org_review_state, text, public.org_review_risk, public.org_type) to authenticated;

-- with_tier is 20261022000400's, with expected_type passed through.
create or replace function public.admin_review_decision_with_tier(
  target_org uuid,
  decision   public.org_review_state,
  note       text default null,
  risk       public.org_review_risk default null,
  tier       public.factory_trust_tier default null,
  expected_type public.org_type default null
)
returns public.org_reviews
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  decided     public.org_reviews;
  eligibility jsonb;
  chosen      public.factory_trust_tier;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may decide a review' using errcode = '42501';
  end if;

  if decision = 'approved' and exists (
    select 1 from public.factory_profiles f where f.org_id = target_org
  ) then
    chosen := tier;
    if chosen is not null then
      eligibility := public.admin_factory_tier_eligibility(target_org);

      if chosen = 'verified' and not (eligibility ->> 'eligibleVerified')::boolean then
        raise exception 'Verified requires a production walkthrough' using errcode = '22023';
      end if;
      if chosen = 'trusted' and not (eligibility ->> 'eligibleTrusted')::boolean then
        raise exception 'Trusted requires a walkthrough, completed on-time Club orders, and visible quality history'
          using errcode = '22023';
      end if;
    end if;
  elsif tier is not null then
    raise exception 'trust tiers may only be assigned when approving a factory profile' using errcode = '22023';
  end if;

  decided := public.admin_review_decision(target_org, decision, note, risk, expected_type);

  if decision = 'approved' and chosen is not null then
    update public.factory_profiles set trust_tier = chosen where org_id = target_org;
  end if;

  return decided;
end;
$$;
revoke all on function public.admin_review_decision_with_tier(uuid, public.org_review_state, text, public.org_review_risk, public.factory_trust_tier, public.org_type) from public, anon;
grant execute on function public.admin_review_decision_with_tier(uuid, public.org_review_state, text, public.org_review_risk, public.factory_trust_tier, public.org_type) to authenticated;
