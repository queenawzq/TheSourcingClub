-- ============================================================================
-- Admin permissions, enforced by the database
-- ----------------------------------------------------------------------------
-- Every admin write in an area now checks the area's permission right after
-- is_platform_admin() (require_admin_permission, 20261211100000):
--
--   reviews   decisions on a company, document and evidence review, credit
--             adjustments, and every record kept on the review page
--   payments  confirming, releasing and refunding payments, payouts and
--             withdrawals, disputes, payment providers, revealing payout
--             numbers
--   messages  releasing or rejecting a held message
--
-- Each function below is its current definition with that one line added:
-- same signature, so its grants stay as they were. Reads are not touched:
-- every admin can still see everything. Company deletion and user access on
-- the Users page are not in any area and stay open to every admin.
-- ============================================================================

-- admin_review_decision: reviews
CREATE OR REPLACE FUNCTION public.admin_review_decision(target_org uuid, decision org_review_state, note text DEFAULT NULL::text, risk org_review_risk DEFAULT NULL::org_review_risk, expected_type org_type DEFAULT NULL::org_type)
 RETURNS org_reviews
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
  perform public.require_admin_permission('reviews');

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
$function$;

-- admin_review_decision_with_tier: reviews
CREATE OR REPLACE FUNCTION public.admin_review_decision_with_tier(target_org uuid, decision org_review_state, note text DEFAULT NULL::text, risk org_review_risk DEFAULT NULL::org_review_risk, tier factory_trust_tier DEFAULT NULL::factory_trust_tier, expected_type org_type DEFAULT NULL::org_type)
 RETURNS org_reviews
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  decided     public.org_reviews;
  eligibility jsonb;
  chosen      public.factory_trust_tier;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may decide a review' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');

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
$function$;

-- review_document: reviews
CREATE OR REPLACE FUNCTION public.review_document(document_id uuid, decision verification_status, note text DEFAULT NULL::text)
 RETURNS documents
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  reviewed public.documents;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may review documents'
      using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');

  if decision not in ('verified', 'rejected', 'pending') then
    raise exception 'review decision must be verified, rejected or pending'
      using errcode = '22023';
  end if;

  update public.documents
     set status = decision,
         reviewed_by = auth.uid(),
         reviewed_at = now(),
         review_note = note
   where id = document_id
  returning * into reviewed;

  if not found then
    raise exception 'document not found' using errcode = 'P0002';
  end if;

  -- A business registration file is one piece of evidence. The company is
  -- approved (quoting, the 500 credits) only by admin_review_decision().

  if reviewed.kind = 'certificate' then
    update public.factory_certifications c
       set status = decision
     where c.document_id = reviewed.id;
  end if;

  return reviewed;
end;
$function$;

-- admin_adjust_credits: reviews
CREATE OR REPLACE FUNCTION public.admin_adjust_credits(target_org uuid, amount integer, reason text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  target  public.orgs;
  why     text := btrim(coalesce(reason, ''));
  balance integer;
begin
  if not public.is_platform_admin() then
    raise exception 'only TSC staff can adjust credits' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');

  select * into target from public.orgs where id = target_org for update;
  if not found then
    raise exception 'company not found' using errcode = 'P0002';
  end if;
  if target.type <> 'factory' then
    raise exception 'credits are for factories; % is a brand', target.name using errcode = '22023';
  end if;

  if amount is null or amount = 0 or abs(amount) > 10000 then
    raise exception 'enter an amount between 1 and 10,000 credits' using errcode = '22023';
  end if;
  if length(why) < 5 or length(why) > 300 then
    raise exception 'give a reason the company will understand (5 to 300 characters)' using errcode = '22023';
  end if;

  -- Only a removal can take the balance below what the company has.
  balance := public.credit_balance(target_org);
  if amount < 0 and balance + amount < 0 then
    raise exception 'this company has % credits; you cannot remove %', balance, abs(amount)
      using errcode = '22023';
  end if;

  insert into public.credit_ledger (org_id, delta, reason, note, created_by)
  values (target_org, amount, 'admin_adjustment', why, auth.uid());

  insert into public.notifications (org_id, kind, subject_type, subject_id, title, body)
  values (target_org, 'credits_adjusted', 'credits', target_org,
          case when amount > 0
               then format('TSC added %s credits', amount)
               else format('TSC removed %s credits', abs(amount)) end,
          why);

  return balance + amount;
end;
$function$;

-- admin_claim_review: reviews
CREATE OR REPLACE FUNCTION public.admin_claim_review(target_org uuid, assign_to uuid DEFAULT NULL::uuid)
 RETURNS org_reviews
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  claimed public.org_reviews;
  owner   uuid := coalesce(assign_to, auth.uid());
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may claim a review' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');

  if not exists (select 1 from public.orgs o where o.id = target_org) then
    raise exception 'org not found' using errcode = 'P0002';
  end if;

  -- Only a platform admin can be an assignee. Without this an admin could
  -- park a company's review on an arbitrary user id, and the queue would
  -- report it as owned by someone who cannot open it.
  if not exists (select 1 from public.platform_admins p where p.user_id = owner) then
    raise exception 'a review can only be assigned to a platform admin'
      using errcode = '22023';
  end if;

  insert into public.org_reviews (org_id, state, owner_user_id)
  values (target_org, 'in_review', owner)
  on conflict (org_id) do update
    set owner_user_id = excluded.owner_user_id,
        -- Claiming a decided review does not reopen it; reopening is
        -- admin_review_decision('ready_for_review'), which is a deliberate act.
        state = case
          when public.org_reviews.state in ('approved', 'declined')
            then public.org_reviews.state
          else 'in_review'
        end
  returning * into claimed;

  return claimed;
end;
$function$;

-- admin_check_reason: reviews
CREATE OR REPLACE FUNCTION public.admin_check_reason(target_org uuid, check_key text, note text, subject uuid DEFAULT NULL::uuid)
 RETURNS verification_check_reasons
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  said text := trim(coalesce(note, ''));
  old_key text;
  saved public.verification_check_reasons;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may explain a check' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if not exists (select 1 from public.orgs o where o.id = target_org) then
    raise exception 'org not found' using errcode = 'P0002';
  end if;
  old_key := case check_key
    when 'licence' then 'license_read'
    when 'registry' then 'registry'
    when 'scope' then 'trading_scope'
    when 'address' then 'address_owner'
    when 'photos' then 'photos'
    when 'certificate' then 'certificate'
  end;
  if old_key is null then
    raise exception 'unknown check' using errcode = '22023';
  end if;
  if said = '' then
    raise exception 'say why' using errcode = '22023';
  end if;

  if old_key <> 'certificate' then
    return public.admin_explain_check(target_org, old_key, said);
  end if;

  if subject is null or not exists (select 1 from public.factory_certifications c
                                      where c.id = subject and c.org_id = target_org) then
    raise exception 'certificate not found for this company' using errcode = 'P0002';
  end if;
  insert into public.verification_check_reasons (org_id, check_key, subject_id, note, reasoned_by)
  values (target_org, 'certificate', subject, left(said, 2000), auth.uid())
  returning * into saved;
  return saved;
end;
$function$;

-- admin_explain_check: reviews
CREATE OR REPLACE FUNCTION public.admin_explain_check(target_org uuid, check_key text, note text)
 RETURNS verification_check_reasons
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  said text := trim(coalesce(note, ''));
  trading jsonb;
  saved public.verification_check_reasons;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may explain a check' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if check_key is null or check_key not in ('license_read', 'registry', 'trading_scope',
                                            'address_owner', 'address_site', 'photos', 'video') then
    raise exception 'unknown check' using errcode = '22023';
  end if;
  if not exists (select 1 from public.orgs o where o.id = target_org) then
    raise exception 'org not found' using errcode = 'P0002';
  end if;
  if said = '' then
    raise exception 'say why' using errcode = '22023';
  end if;

  insert into public.verification_check_reasons (org_id, check_key, note, reasoned_by)
  values (target_org, check_key, left(said, 2000), auth.uid())
  returning * into saved;

  -- A reason on a trading-only licence is what lets it be approved.
  if check_key = 'trading_scope' then
    trading := public.registry_trading_reading(target_org);
    if trading is not null then
      insert into public.registry_trader_reviews (org_id, reading_id, note, reviewed_by)
      values (target_org, (trading ->> 'id')::uuid, left(said, 2000), auth.uid());
    end if;
  end if;
  return saved;
end;
$function$;

-- admin_explain_duplicate: reviews
CREATE OR REPLACE FUNCTION public.admin_explain_duplicate(target_org uuid, note text)
 RETURNS registry_duplicate_reviews
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  reg public.company_registrations;
  saved public.registry_duplicate_reviews;
  said text := trim(coalesce(note, ''));
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may explain a duplicate number' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  select * into reg from public.company_registrations r where r.org_id = target_org;
  if reg.number is null or not exists (select 1 from public.registry_duplicate_orgs(target_org)) then
    raise exception 'no other company uses this number' using errcode = '22023';
  end if;
  -- "ok" explains nothing: a sentence of at least three words.
  if char_length(said) < 15 or array_length(regexp_split_to_array(said, '\s+'), 1) < 3 then
    raise exception 'say in a sentence why two companies share this number' using errcode = '22023';
  end if;
  insert into public.registry_duplicate_reviews (org_id, number, note, reviewed_by)
  values (target_org, reg.number, said, auth.uid())
  returning * into saved;
  return saved;
end;
$function$;

-- admin_record_company_facts: reviews
CREATE OR REPLACE FUNCTION public.admin_record_company_facts(target_org uuid, insured_staff integer, founded_on date)
 RETURNS company_facts
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  saved public.company_facts;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may record company facts' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if not exists (select 1 from public.orgs o where o.id = target_org) then
    raise exception 'org not found' using errcode = 'P0002';
  end if;
  if insured_staff is not null and (insured_staff < 0 or insured_staff > 10000000) then
    raise exception 'insured staff must be a count' using errcode = '22023';
  end if;
  if founded_on is not null and (founded_on > current_date or founded_on < date '1800-01-01') then
    raise exception 'the founding date must be in the past' using errcode = '22023';
  end if;
  insert into public.company_facts as f (org_id, insured_staff, founded_on, recorded_by, recorded_at)
  values (target_org, admin_record_company_facts.insured_staff, admin_record_company_facts.founded_on, auth.uid(), now())
  on conflict (org_id) do update
    set insured_staff = excluded.insured_staff,
        founded_on = excluded.founded_on,
        recorded_by = excluded.recorded_by,
        recorded_at = excluded.recorded_at
  returning * into saved;
  return saved;
end;
$function$;

-- admin_record_registry_check: reviews
CREATE OR REPLACE FUNCTION public.admin_record_registry_check(target_org uuid, source text, result text, note text DEFAULT NULL::text, confirmed boolean DEFAULT false, seen jsonb DEFAULT '{}'::jsonb, name_differs_confirmed boolean DEFAULT false)
 RETURNS registry_checks
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  reg public.company_registrations;
  saved public.registry_checks;
  title text;
  display_name text;
  seen_clean jsonb;
  auto_name text;
  reading jsonb;
  differs boolean := false;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may record registry checks'
      using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if not exists (select 1 from public.orgs o where o.id = target_org) then
    raise exception 'company not found' using errcode = 'P0002';
  end if;
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if result not in ('found', 'mismatch', 'not_found', 'could_not_check') then
    raise exception 'result must be found, mismatch, not_found or could_not_check' using errcode = '22023';
  end if;
  if source !~ '^[a-z_]{2,20}$' then
    raise exception 'unknown source' using errcode = '22023';
  end if;
  if nullif(trim(coalesce(note, '')), '') is null then
    raise exception 'say what you saw: the name as shown, what differed, or why it could not be checked'
      using errcode = '22023';
  end if;

  select * into reg from public.company_registrations r where r.org_id = target_org;
  title := public.company_title(target_org);
  select o.name into display_name from public.orgs o where o.id = target_org;

  if source = 'vies' and result = 'found' and not coalesce(confirmed, false) and exists (
    select 1 from (
      select v.result from public.registry_checks v
       where v.org_id = target_org and v.source = 'vies' and v.automatic
         and v.number_checked is not distinct from reg.number
       order by v.checked_at desc limit 1) last
     where last.result <> 'registered')
  then
    raise exception 'VIES itself did not find this number: confirm you checked VIES yourself'
      using errcode = '22023';
  end if;

  select coalesce(jsonb_object_agg(k, left(trim(v), 300)), '{}'::jsonb) into seen_clean
    from jsonb_each_text(coalesce(seen, '{}'::jsonb)) as e(k, v)
   where k in ('name', 'address', 'startDate', 'industry') and nullif(trim(v), '') is not null;

  if result = 'found' then
    if seen_clean ? 'name' and not public.company_names_match(seen_clean ->> 'name', title) then
      differs := true;
    end if;
    select nullif(trim(c.details ->> 'name'), '') into auto_name
      from public.registry_checks c
     where c.org_id = target_org and c.automatic and c.number_checked is not distinct from reg.number
       and nullif(trim(c.details ->> 'name'), '') is not null
     order by c.checked_at desc limit 1;
    if auto_name is not null and auto_name !~ '^-+$' and not public.company_names_match(auto_name, title) then
      differs := true;
    end if;
    reading := public.registry_reading_differs(target_org);
    if reading is not null then
      differs := true;
    end if;
    if differs and not coalesce(name_differs_confirmed, false) then
      raise exception 'a source shows another name or number than "%": confirm the difference and say why', title
        using errcode = '22023';
    end if;
  end if;

  insert into public.registry_checks (org_id, country_code, number_checked, source, result, note, details, automatic, checked_by)
  values (target_org, reg.country_code, reg.number, source, result, nullif(trim(coalesce(note, '')), ''),
          seen_clean
          || jsonb_build_object('titleAtCheck', title, 'nameAtCheck', display_name)
          || case when differs then jsonb_build_object('nameDiffersConfirmed', true) else '{}'::jsonb end
          || case when reading is not null then jsonb_build_object('readingConfirmed', reading ->> 'id') else '{}'::jsonb end,
          false, auth.uid())
  returning * into saved;
  return saved;
end;
$function$;

-- admin_record_registry_result: reviews
CREATE OR REPLACE FUNCTION public.admin_record_registry_result(target_org uuid, source text, result text, reference text DEFAULT NULL::text, name_on_registry text DEFAULT NULL::text, reason text DEFAULT NULL::text)
 RETURNS registry_checks
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  said text := nullif(trim(coalesce(reason, '')), '');
  link text := nullif(trim(coalesce(reference, '')), '');
  seen_name text := nullif(trim(coalesce(name_on_registry, '')), '');
  -- The parameter, named apart from registry_checks.result for the UPDATE below.
  answer text := result;
  note_text text;
  saved public.registry_checks;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may record registry checks' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if not exists (select 1 from public.orgs o where o.id = target_org) then
    raise exception 'company not found' using errcode = 'P0002';
  end if;
  if result is null or result not in ('found', 'name_differs', 'not_found', 'could_not_check') then
    raise exception 'result must be found, name_differs, not_found or could_not_check' using errcode = '22023';
  end if;
  if char_length(coalesce(link, '')) > 500 or char_length(coalesce(seen_name, '')) > 300 then
    raise exception 'too long' using errcode = '22023';
  end if;
  -- The reason is the confirmation: "they differ, and this is why".
  if result = 'name_differs' and said is null then
    raise exception 'say why the name differs' using errcode = '22023';
  end if;

  note_text := coalesce(said, link, case result
    when 'found' then 'Found, name and number match'
    when 'not_found' then 'Not found'
    else 'Could not check' end);

  begin
    saved := public.admin_record_registry_check(
      target_org,
      source,
      case when result = 'name_differs' then 'found' else result end,
      note_text,
      -- Found on VIES is "I checked VIES myself".
      result in ('found', 'name_differs'),
      case when seen_name is null then '{}'::jsonb else jsonb_build_object('name', seen_name) end,
      result = 'name_differs');
  exception when sqlstate '22023' then
    if sqlerrm like 'a source shows another name or number%' then
      raise exception 'Another source shows a different name or number: choose Name differs and say why'
        using errcode = '22023';
    end if;
    raise;
  end;

  update public.registry_checks c
     set details = c.details
                   || jsonb_build_object('outcome', answer)
                   || case when link is null then '{}'::jsonb else jsonb_build_object('reference', link) end
                   || case when said is null then '{}'::jsonb else jsonb_build_object('reason', said) end
   where c.id = saved.id
  returning * into saved;
  return saved;
end;
$function$;

-- admin_record_signal: reviews
CREATE OR REPLACE FUNCTION public.admin_record_signal(target_org uuid, kind text, subject uuid, result text, note text, details jsonb DEFAULT '{}'::jsonb)
 RETURNS verification_signals
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  saved public.verification_signals;
  clean jsonb;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may record checks' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if kind = 'photo' then
    if result not in ('own', 'found_elsewhere', 'could_not_check') then
      raise exception 'result must be own, found_elsewhere or could_not_check' using errcode = '22023';
    end if;
    if not exists (select 1 from public.documents d where d.id = subject and d.org_id = target_org) then
      raise exception 'photo not found for this company' using errcode = 'P0002';
    end if;
  elsif kind = 'certificate' then
    if result not in ('found', 'not_found', 'expired', 'could_not_check') then
      raise exception 'result must be found, not_found, expired or could_not_check' using errcode = '22023';
    end if;
    if not exists (select 1 from public.factory_certifications c where c.id = subject and c.org_id = target_org) then
      raise exception 'certificate not found for this company' using errcode = 'P0002';
    end if;
  elsif kind = 'address' then
    if result not in ('confirmed', 'problem', 'could_not_check') then
      raise exception 'result must be confirmed, problem or could_not_check' using errcode = '22023';
    end if;
    if nullif(trim(coalesce(details ->> 'address', '')), '') is null then
      raise exception 'the company has no address to check' using errcode = '22023';
    end if;
    subject := null;
  elsif kind = 'scope' then
    if result not in ('factory', 'trading_company', 'could_not_tell') then
      raise exception 'result must be factory, trading_company or could_not_tell' using errcode = '22023';
    end if;
    if not exists (select 1 from public.orgs o where o.id = target_org and o.type = 'factory') then
      raise exception 'company not found' using errcode = 'P0002';
    end if;
    subject := null;
  elsif kind = 'licence' then
    if result not in ('original', 'problem', 'could_not_check') then
      raise exception 'result must be original, problem or could_not_check' using errcode = '22023';
    end if;
    if not exists (select 1 from public.documents d
                    where d.id = subject and d.org_id = target_org and d.kind = 'business_registration') then
      raise exception 'licence not found for this company' using errcode = 'P0002';
    end if;
  else
    raise exception 'staff record photo, certificate, address, scope and licence checks only' using errcode = '22023';
  end if;
  if nullif(trim(coalesce(note, '')), '') is null then
    raise exception 'say what you saw' using errcode = '22023';
  end if;
  select coalesce(jsonb_object_agg(k, left(trim(v), 500)), '{}'::jsonb) into clean
    from jsonb_each_text(coalesce(details, '{}'::jsonb)) as e(k, v)
   where k in ('link', 'number', 'source', 'address') and nullif(trim(v), '') is not null;
  if kind = 'photo' and result = 'found_elsewhere' and not clean ? 'link' then
    raise exception 'give the link where the photo was found' using errcode = '22023';
  end if;
  insert into public.verification_signals (org_id, kind, subject_id, result, note, details, automatic, checked_by)
  values (target_org, kind, subject, result, trim(note), clean, false, auth.uid())
  returning * into saved;
  -- A factory with a trading licence, judged a factory: that is the explanation Approve waits for.
  if kind = 'scope' and result = 'factory' and public.registry_trading_reading(target_org) is not null
     and not exists (select 1 from public.factory_profiles f where f.org_id = target_org and f.vendor_kind = 'trading_company') then
    perform public.admin_explain_trading_scope(target_org, trim(note));
  end if;
  return saved;
end;
$function$;

-- admin_requeue_review_emails: reviews
CREATE OR REPLACE FUNCTION public.admin_requeue_review_emails(target_org uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  waiting integer;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform staff can resend review emails' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');

  update public.verification_approval_email_outbox o
     set status = 'pending', attempts = 0, last_error = null
   where o.org_id = target_org
     and o.status in ('failed', 'unconfirmed', 'pending')
     and public.review_email_is_current(o.org_id, o.decision, o.review_updated_at);

  select count(*)::int into waiting
    from public.verification_approval_email_outbox o
   where o.org_id = target_org
     and o.status = 'pending'
     and public.review_email_is_current(o.org_id, o.decision, o.review_updated_at);

  return waiting;
end;
$function$;

-- admin_save_certificate_check: reviews
CREATE OR REPLACE FUNCTION public.admin_save_certificate_check(target_org uuid, certificate uuid, site text, result text, seen jsonb DEFAULT '{}'::jsonb, note text DEFAULT NULL::text, link text DEFAULT NULL::text, proof jsonb DEFAULT '[]'::jsonb)
 RETURNS verification_signals
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  answer text := result;
  where_text text := nullif(trim(coalesce(site, '')), '');
  said text := nullif(trim(coalesce(note, '')), '');
  url text := nullif(trim(coalesce(link, '')), '');
  files jsonb;
  saved public.verification_signals;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may record checks' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if answer is null or answer not in ('found', 'expired', 'not_found', 'could_not_check') then
    raise exception 'choose Found, Expired, Not found or Couldn''t check' using errcode = '22023';
  end if;
  if not exists (select 1 from public.factory_certifications c where c.id = certificate and c.org_id = target_org) then
    raise exception 'certificate not found for this company' using errcode = 'P0002';
  end if;
  if where_text is null then
    raise exception 'say where you checked' using errcode = '22023';
  end if;
  if answer in ('not_found', 'could_not_check') and said is null then
    raise exception 'add a note' using errcode = '22023';
  end if;
  if char_length(where_text) > 120 then
    raise exception 'the site name is too long' using errcode = '22023';
  elsif char_length(coalesce(said, '')) > 1000 then
    raise exception 'the note is too long' using errcode = '22023';
  elsif char_length(coalesce(url, '')) > 500 then
    raise exception 'the link is too long' using errcode = '22023';
  elsif char_length(coalesce(seen ->> 'number', '')) > 120 or char_length(coalesce(seen ->> 'holder', '')) > 300 then
    raise exception 'the number or holder is too long' using errcode = '22023';
  end if;
  url := public.normalise_web_address(url);
  files := public.verification_proof_clean(target_org, proof);

  insert into public.verification_signals (org_id, kind, subject_id, result, note, details, automatic, checked_by)
  values (target_org, 'certificate', certificate, answer,
          coalesce(said, case answer when 'found' then 'Found on ' when 'expired' then 'Expired on ' else 'Checked on ' end || where_text),
          jsonb_strip_nulls(jsonb_build_object(
            'form', 2, 'site', where_text, 'link', url, 'note', said,
            'number', nullif(trim(coalesce(seen ->> 'number', '')), ''),
            'holder', nullif(trim(coalesce(seen ->> 'holder', '')), '')))
          || jsonb_build_object('proof', files),
          false, auth.uid())
  returning * into saved;
  update public.verification_signals s set checked_at = clock_timestamp() where s.id = saved.id returning * into saved;

  insert into public.org_review_changes (org_id, kind, subject_id, details, changed_by)
  values (target_org, 'certificate_check', certificate,
          jsonb_strip_nulls(jsonb_build_object('result', answer, 'site', where_text, 'note', said, 'files', jsonb_array_length(files))),
          auth.uid());
  return saved;
end;
$function$;

-- admin_save_registry_check: reviews
CREATE OR REPLACE FUNCTION public.admin_save_registry_check(target_org uuid, site text, site_key text, result text, seen jsonb DEFAULT '{}'::jsonb, note text DEFAULT NULL::text, link text DEFAULT NULL::text, proof jsonb DEFAULT '[]'::jsonb)
 RETURNS registry_checks
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  answer text := result;
  where_text text := nullif(trim(coalesce(site, '')), '');
  said text := nullif(trim(coalesce(note, '')), '');
  url text := nullif(trim(coalesce(link, '')), '');
  seen_name text := nullif(trim(coalesce(seen ->> 'name', '')), '');
  seen_number text := nullif(trim(coalesce(seen ->> 'number', '')), '');
  seen_address text := nullif(trim(coalesce(seen ->> 'address', '')), '');
  source_key text := case when site_key ~ '^[a-z_]{2,20}$' then site_key else 'site' end;
  files jsonb;
  saved public.registry_checks;
  reg public.company_registrations;
  cc text;
  typed text;
  problem text;
  explained text;
  matches boolean;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may record registry checks' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if not exists (select 1 from public.orgs o where o.id = target_org) then
    raise exception 'company not found' using errcode = 'P0002';
  end if;
  if answer is null or answer not in ('found', 'not_found', 'could_not_check') then
    raise exception 'choose Found, Not found or Couldn''t check' using errcode = '22023';
  end if;
  if where_text is null then
    raise exception 'say where you checked' using errcode = '22023';
  end if;
  if answer <> 'found' and said is null then
    raise exception 'add a note' using errcode = '22023';
  end if;
  if char_length(where_text) > 120 then
    raise exception 'the site name is too long' using errcode = '22023';
  elsif char_length(coalesce(said, '')) > 1000 then
    raise exception 'the note is too long' using errcode = '22023';
  elsif char_length(coalesce(url, '')) > 500 then
    raise exception 'the link is too long' using errcode = '22023';
  elsif char_length(coalesce(seen_name, '')) > 300 or char_length(coalesce(seen_number, '')) > 60
     or char_length(coalesce(seen_address, '')) > 500 then
    raise exception 'the name, number or address is too long' using errcode = '22023';
  end if;
  url := public.normalise_web_address(url);
  files := public.verification_proof_clean(target_org, proof);

  -- A number read off the registry must look like the country's numbers,
  -- whether or not the company has one (Nov 26): a wrong one is a misread.
  select * into reg from public.company_registrations r where r.org_id = target_org;
  cc := coalesce(reg.country_code, (select f.country_code from public.factory_profiles f where f.org_id = target_org));
  if answer = 'found' and seen_number is not null and cc is not null and cc ~ '^[A-Z]{2}$' then
    problem := public.registration_number_problem(cc, public.normalise_registration_number(cc, seen_number));
    if problem = 'check_digit' then
      raise exception 'the registration number fails its check digit: copy it again from the registry' using errcode = '22023';
    elsif problem is not null and problem not in ('old_number', 'missing') then
      raise exception '%', coalesce(public.registration_number_format_text(cc) || ': copy it again from the registry',
                                    'the registration number is not in the usual format: copy it again from the registry')
        using errcode = '22023';
    end if;
  end if;

  -- Found, with a number, for a vendor with no number yet: the number staff
  -- read off the registry becomes the company's, so the check is on it.
  if answer = 'found' and seen_number is not null and reg.number is null
     and exists (select 1 from public.orgs o where o.id = target_org and o.type = 'factory') then
    if cc is not null and cc ~ '^[A-Z]{2}$' then
      typed := public.normalise_registration_number(cc, seen_number);
      insert into public.company_registrations as r
        (org_id, country_code, number, number_source, no_company_number, check_digit_confirmed, updated_by, updated_at)
      values (target_org, cc, typed, 'staff', false, false, auth.uid(), now())
      on conflict (org_id) do update
        set country_code = excluded.country_code,
            number = excluded.number,
            number_source = 'staff',
            no_company_number = false,
            check_digit_confirmed = false,
            updated_by = excluded.updated_by,
            updated_at = now();
      insert into public.registration_number_entries (org_id, country_code, number, note, entered_by)
      values (target_org, cc, typed, left('Typed in a registry check on ' || where_text, 2000), auth.uid());
    end if;
  end if;

  -- An explanation staff wrote on the Typed: line (a check carrying a reason), newest first.
  select c.details ->> 'readingConfirmed' into explained
    from public.registry_checks c
   where c.org_id = target_org and not c.automatic
     and nullif(trim(coalesce(c.details ->> 'reason', '')), '') is not null
     and c.details ? 'readingConfirmed'
   order by c.checked_at desc
   limit 1;
  select * into reg from public.company_registrations r where r.org_id = target_org;
  matches := answer = 'found' and seen_number is not null and reg.number is not null
             and public.normalise_registration_number(coalesce(reg.country_code, ''), seen_number) = reg.number
             and (seen_name is null or public.company_names_match(seen_name, public.company_title(target_org)));

  saved := public.admin_record_registry_check(
    target_org, source_key, answer,
    coalesce(said, 'Found on ' || where_text),
    answer = 'found',
    jsonb_strip_nulls(jsonb_build_object('name', seen_name, 'address', seen_address)),
    -- The page shows any difference itself; Found with one can be approved.
    true);

  -- The licence's difference stays to be explained unless it was, or this check matches the company.
  update public.registry_checks c
     set details = (c.details - 'readingConfirmed')
                   || case when matches and c.details ? 'readingConfirmed'
                             then jsonb_build_object('readingConfirmed', c.details ->> 'readingConfirmed')
                           when explained is not null then jsonb_build_object('readingConfirmed', explained)
                           else '{}'::jsonb end
                   || jsonb_strip_nulls(jsonb_build_object(
                        'form', 2, 'outcome', answer, 'site', where_text, 'number', seen_number,
                        'reference', url, 'note', said))
                   || jsonb_build_object('proof', files),
         -- Two saves in one transaction (a test, a retry) stay in order.
         checked_at = clock_timestamp()
   where c.id = saved.id
  returning * into saved;

  insert into public.org_review_changes (org_id, kind, subject_id, details, changed_by, changed_at)
  values (target_org, 'registry_check', saved.id,
          jsonb_strip_nulls(jsonb_build_object('result', answer, 'site', where_text, 'note', said, 'files', jsonb_array_length(files))),
          auth.uid(), clock_timestamp());
  return saved;
end;
$function$;

-- admin_set_org_type: reviews
CREATE OR REPLACE FUNCTION public.admin_set_org_type(target_org uuid, new_type org_type)
 RETURNS org_type_changes
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  company public.orgs;
  review  public.org_reviews;
  entry   public.org_type_changes;
  links   integer := 0;
  gone    integer := 0;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may change a company''s type' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');

  select * into company from public.orgs o where o.id = target_org for update;
  if not found then
    raise exception 'org not found' using errcode = 'P0002';
  end if;
  if company.type = new_type then
    raise exception 'the company is already a %', new_type using errcode = '22023';
  end if;

  select * into review from public.org_reviews r where r.org_id = target_org;
  -- Ever approved, not only approved now: a verified company that renames
  -- itself or changes its number is reopened and then looks unapproved.
  if review.state = 'approved'
     or exists (select 1 from public.credit_ledger l where l.org_id = target_org and l.reason = 'onboarding_grant')
     or exists (select 1 from public.verification_reopenings v where v.org_id = target_org)
     or exists (select 1 from public.notifications n where n.org_id = target_org and n.kind = 'verification_approved')
     or exists (select 1 from public.org_review_changes c where c.org_id = target_org and c.kind = 'decision' and c.details ->> 'state' = 'approved')
     or exists (select 1 from public.factory_profiles f where f.org_id = target_org and f.verification_status = 'verified')
     or exists (select 1 from public.brand_profiles b where b.org_id = target_org and b.verification_status = 'verified') then
    raise exception 'the type can''t be changed after approval' using errcode = '22023';
  end if;

  if exists (select 1 from public.rfqs where brand_org_id = target_org)
     or exists (select 1 from public.rfq_invitations where factory_org_id = target_org)
     or exists (select 1 from public.quotes where factory_org_id = target_org)
     or exists (select 1 from public.production_orders
                 where brand_org_id = target_org or factory_org_id = target_org) then
    raise exception 'the company has requests, quotes or orders, so its type can''t be changed'
      using errcode = '22023';
  end if;

  -- Answers that exist on both sides travel; the rest of the old side goes.
  if company.type = 'brand' then
    delete from public.taxonomy_links where org_id = target_org and subject_type = 'brand_profile';
    get diagnostics links = row_count;
    insert into public.factory_profiles (org_id, legal_name, website_url, location, founded_year, intro)
    select b.org_id, b.legal_name, b.website_url, b.hq_location, b.founded_year, b.intro
      from public.brand_profiles b where b.org_id = target_org
    on conflict (org_id) do nothing;
    insert into public.factory_profiles (org_id) values (target_org) on conflict (org_id) do nothing;
    delete from public.brand_profiles where org_id = target_org;
    get diagnostics gone = row_count;
  else
    delete from public.taxonomy_links where org_id = target_org and subject_type = 'factory_profile';
    get diagnostics links = row_count;
    delete from public.factory_capacity_months where org_id = target_org;
    delete from public.factory_capacity where org_id = target_org;
    delete from public.factory_rfq_organization where org_id = target_org;
    insert into public.brand_profiles (org_id, legal_name, website_url, hq_location, founded_year, intro)
    select f.org_id, f.legal_name, f.website_url, f.location, f.founded_year, f.intro
      from public.factory_profiles f where f.org_id = target_org
    on conflict (org_id) do nothing;
    insert into public.brand_profiles (org_id) values (target_org) on conflict (org_id) do nothing;
    -- matching facts and evidence go with the profile (on delete cascade)
    delete from public.factory_profiles where org_id = target_org;
    get diagnostics gone = row_count;
  end if;

  -- A "profile submitted" email not yet sent (pending, sending or failed: the
  -- server retries all three) is for the old type; its key (company,
  -- recipient) would block the new type's.
  delete from public.onboarding_submission_email_outbox o where o.org_id = target_org and o.status <> 'sent';

  update public.orgs set type = new_type where id = target_org;
  delete from public.org_reviews where org_id = target_org;

  insert into public.org_type_changes (org_id, from_type, to_type, changed_by, prior_review_state, prior_review_note, cleared)
  values (target_org, company.type, new_type, auth.uid(), review.state, review.note,
          jsonb_build_object('chips', links, 'profile_rows', gone))
  returning * into entry;
  return entry;
end;
$function$;

-- admin_set_registration_number: reviews
CREATE OR REPLACE FUNCTION public.admin_set_registration_number(target_org uuid, number text, note text, country text DEFAULT NULL::text)
 RETURNS company_registrations
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  cc text;
  v text;
  problem text;
  said text := trim(coalesce(note, ''));
  saved public.company_registrations;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may set a registration number' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if not exists (select 1 from public.orgs o where o.id = target_org and o.type = 'factory') then
    raise exception 'org not found' using errcode = 'P0002';
  end if;
  cc := coalesce(nullif(upper(trim(coalesce(country, ''))), ''),
                 (select r.country_code from public.company_registrations r where r.org_id = target_org),
                 (select f.country_code from public.factory_profiles f where f.org_id = target_org));
  if cc is null or cc !~ '^[A-Z]{2}$' then
    raise exception 'country must be a two-letter code' using errcode = '22023';
  end if;
  if said = '' then
    raise exception 'say where the number comes from' using errcode = '22023';
  end if;
  v := public.normalise_registration_number(cc, number);
  problem := public.registration_number_problem(cc, v);
  if problem = 'old_number' then
    problem := null;
  end if;
  if problem = 'format' and public.registration_number_format_text(cc) is not null then
    raise exception '%', public.registration_number_format_text(cc) using errcode = '22023';
  end if;
  if problem is not null then
    raise exception 'registration number: %', problem using errcode = '22023';
  end if;

  insert into public.company_registrations as r
    (org_id, country_code, number, number_source, no_company_number, check_digit_confirmed, updated_by, updated_at)
  values (target_org, cc, v, 'staff', false, false, auth.uid(), now())
  on conflict (org_id) do update
    set country_code = excluded.country_code,
        number = excluded.number,
        number_source = 'staff',
        no_company_number = false,
        check_digit_confirmed = false,
        updated_by = excluded.updated_by,
        updated_at = case when (r.country_code, r.number) is distinct from (excluded.country_code, excluded.number)
                          then now() else r.updated_at end
  returning * into saved;

  insert into public.registration_number_entries (org_id, country_code, number, note, entered_by)
  values (target_org, cc, v, left(said, 2000), auth.uid());
  return saved;
end;
$function$;

-- admin_update_company_profile: reviews
CREATE OR REPLACE FUNCTION public.admin_update_company_profile(target_org uuid, vendor_kind text DEFAULT NULL::text, address text DEFAULT NULL::text, company_name text DEFAULT NULL::text, country text DEFAULT NULL::text, website text DEFAULT NULL::text, legal_name text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  new_kind text := nullif(trim(coalesce(vendor_kind, '')), '');
  new_address text := nullif(trim(coalesce(address, '')), '');
  new_name text := trim(company_name);
  new_country text := trim(country);
  new_website text := nullif(trim(coalesce(website, '')), '');
  new_legal text := nullif(trim(coalesce(legal_name, '')), '');
  company public.orgs;
  old_kind text;
  old_address text;
  old_location text;
  old_country text;
  old_website text;
  old_legal text;
  country_code_new text;
  country_label text;
  kind_changed boolean := false;
  address_changed boolean := false;
  name_changed boolean := false;
  country_changed boolean := false;
  website_changed boolean := false;
  legal_changed boolean := false;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may change a company''s profile' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  select * into company from public.orgs o where o.id = target_org;
  if not found then
    raise exception 'company not found' using errcode = 'P0002';
  end if;
  if new_kind is null and new_address is null and company_name is null and country is null
     and website is null and legal_name is null then
    raise exception 'nothing to change' using errcode = '22023';
  end if;
  if company.type <> 'factory' and (new_kind is not null or new_address is not null) then
    raise exception 'only a vendor has a type and an address to change' using errcode = '22023';
  end if;
  if new_kind is not null and new_kind not in ('manufacturer', 'trading_company') then
    raise exception 'type must be Factory or Trading company' using errcode = '22023';
  end if;
  if char_length(coalesce(new_address, '')) > 500 then
    raise exception 'address is too long' using errcode = '22023';
  end if;
  if company_name is not null and new_name = '' then
    raise exception 'Enter the company name' using errcode = '22023';
  end if;
  if char_length(coalesce(new_name, '')) > 200 then
    raise exception 'The company name is too long' using errcode = '22023';
  end if;
  if char_length(coalesce(new_legal, '')) > 200 then
    raise exception 'The legal name is too long' using errcode = '22023';
  end if;
  -- A website looks like one (M1): a domain or a URL, given https:// when it has no scheme.
  if new_website is not null then
    new_website := public.normalise_web_address(new_website);
  end if;
  if char_length(coalesce(new_website, '')) > 300 then
    raise exception 'The website is too long' using errcode = '22023';
  end if;
  if country is not null then
    select c.code, c.name into country_code_new, country_label
      from public.signup_countries() c
     where c.code = upper(new_country) or lower(c.name) = lower(new_country)
     order by (c.code = upper(new_country)) desc
     limit 1;
    if country_label is null then
      raise exception 'Choose a country from the list' using errcode = '22023';
    end if;
  end if;

  if company.type = 'factory' then
    select f.vendor_kind::text, f.location, f.website_url, f.legal_name into old_kind, old_location, old_website, old_legal
      from public.factory_profiles f where f.org_id = target_org;
    select a.address into old_address from public.factory_production_addresses a where a.org_id = target_org;
  else
    select b.hq_location, b.website_url, b.legal_name into old_location, old_website, old_legal
      from public.brand_profiles b where b.org_id = target_org;
  end if;
  old_country := nullif(trim(regexp_replace(coalesce(old_location, ''), '^.*,', '')), '');
  old_legal := nullif(trim(coalesce(old_legal, '')), '');

  if new_kind is not null and new_kind is distinct from old_kind then
    update public.factory_profiles f set vendor_kind = new_kind::public.vendor_kind where f.org_id = target_org;
    insert into public.org_review_changes (org_id, kind, details, changed_by)
    values (target_org, 'vendor_kind', jsonb_strip_nulls(jsonb_build_object('from', old_kind, 'to', new_kind)), auth.uid());
    kind_changed := true;
  end if;
  if new_address is not null and new_address is distinct from old_address then
    insert into public.factory_production_addresses (org_id, address, updated_by, updated_at)
    values (target_org, new_address, auth.uid(), now())
    on conflict (org_id) do update set address = excluded.address, updated_by = excluded.updated_by, updated_at = now();
    insert into public.org_review_changes (org_id, kind, details, changed_by)
    values (target_org, 'address', jsonb_strip_nulls(jsonb_build_object('from', old_address, 'to', new_address)), auth.uid());
    address_changed := true;
  end if;
  if company_name is not null and new_name is distinct from company.name then
    update public.orgs o set name = new_name where o.id = target_org;
    insert into public.org_review_changes (org_id, kind, details, changed_by)
    values (target_org, 'company_name', jsonb_build_object('from', company.name, 'to', new_name), auth.uid());
    name_changed := true;
  end if;
  if legal_name is not null and new_legal is distinct from old_legal then
    if company.type = 'factory' then
      insert into public.factory_profiles as f (org_id, legal_name) values (target_org, new_legal)
      on conflict (org_id) do update set legal_name = excluded.legal_name;
    else
      insert into public.brand_profiles as b (org_id, legal_name) values (target_org, new_legal)
      on conflict (org_id) do update set legal_name = excluded.legal_name;
    end if;
    insert into public.org_review_changes (org_id, kind, details, changed_by)
    values (target_org, 'legal_name', jsonb_strip_nulls(jsonb_build_object('from', old_legal, 'to', new_legal)), auth.uid());
    legal_changed := true;
  end if;
  if country is not null and (old_country is distinct from country_label
      or (company.type = 'factory' and exists (select 1 from public.factory_profiles f
                                                 where f.org_id = target_org
                                                   and f.country_code is distinct from country_code_new))) then
    if company.type = 'factory' then
      insert into public.factory_profiles as f (org_id, country_code, location)
      values (target_org, country_code_new, country_label)
      on conflict (org_id) do update
        set country_code = excluded.country_code,
            location = public.location_with_country(f.location, country_label);
    else
      insert into public.brand_profiles as b (org_id, hq_location)
      values (target_org, country_label)
      on conflict (org_id) do update
        set hq_location = public.location_with_country(b.hq_location, country_label);
    end if;
    insert into public.org_review_changes (org_id, kind, details, changed_by)
    values (target_org, 'country', jsonb_strip_nulls(jsonb_build_object('from', old_country, 'to', country_label)), auth.uid());
    country_changed := true;
  end if;
  if website is not null and new_website is distinct from nullif(trim(coalesce(old_website, '')), '') then
    if company.type = 'factory' then
      insert into public.factory_profiles as f (org_id, website_url) values (target_org, new_website)
      on conflict (org_id) do update set website_url = excluded.website_url;
    else
      insert into public.brand_profiles as b (org_id, website_url) values (target_org, new_website)
      on conflict (org_id) do update set website_url = excluded.website_url;
    end if;
    insert into public.org_review_changes (org_id, kind, details, changed_by)
    values (target_org, 'website', jsonb_strip_nulls(jsonb_build_object('from', old_website, 'to', new_website)), auth.uid());
    website_changed := true;
  end if;

  if kind_changed or address_changed or name_changed or legal_changed or country_changed or website_changed then
    insert into public.notifications (org_id, kind, subject_type, subject_id, title, body)
    values (target_org, 'profile_updated', 'org', target_org, 'Your company profile was updated',
            concat_ws(' ',
              case when name_changed then 'We updated your company name to ' || new_name || '.' end,
              case when legal_changed then coalesce('We updated your legal name to ' || new_legal || '.', 'We updated your legal name.') end,
              case when kind_changed then 'We updated your company type to '
                   || case new_kind when 'trading_company' then 'trading company' else 'factory' end || '.' end,
              case when address_changed then 'We updated your company address to ' || new_address || '.' end,
              case when country_changed then 'We updated your country to ' || country_label || '.' end,
              case when website_changed then coalesce('We updated your website to ' || new_website || '.', 'We updated your website.') end));
  end if;
  return jsonb_build_object(
    'vendorKind', coalesce(new_kind, old_kind),
    'kindChanged', kind_changed, 'addressChanged', address_changed,
    'nameChanged', name_changed, 'legalNameChanged', legal_changed,
    'countryChanged', country_changed, 'websiteChanged', website_changed);
end;
$function$;

-- record_verification_field_edits: reviews
CREATE OR REPLACE FUNCTION public.record_verification_field_edits(target_org uuid, group_key text, edits jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  edit jsonb;
  saved integer := 0;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may edit what was read' using errcode = '42501';
  end if;
  perform public.require_admin_permission('reviews');
  if public.is_org_member(target_org) then
    raise exception 'staff cannot review a company they belong to' using errcode = '42501';
  end if;
  if not exists (select 1 from public.orgs o where o.id = target_org) then
    raise exception 'org not found' using errcode = 'P0002';
  end if;
  if group_key not in ('business_registration', 'company_information', 'certification') then
    raise exception 'unknown group' using errcode = '22023';
  end if;
  if edits is null or jsonb_typeof(edits) <> 'array' then
    raise exception 'edits must be a list' using errcode = '22023';
  end if;
  if jsonb_array_length(edits) > 20 then
    raise exception 'at most 20 edits at once' using errcode = '22023';
  end if;
  for edit in select value from jsonb_array_elements(edits) loop
    if coalesce(edit ->> 'field', '') !~ '^[A-Za-z][A-Za-z0-9_]{0,59}$' then
      raise exception 'each edit names a field' using errcode = '22023';
    end if;
    if edit ->> 'to' is null or length(edit ->> 'to') > 2000 or length(coalesce(edit ->> 'from', '')) > 2000 then
      raise exception 'an edited value is missing or too long' using errcode = '22023';
    end if;
    insert into public.verification_field_edits (org_id, group_key, field_key, value_before, value_after, edited_by)
    values (target_org, record_verification_field_edits.group_key, edit ->> 'field', edit ->> 'from', edit ->> 'to', auth.uid());
    saved := saved + 1;
  end loop;
  return saved;
end;
$function$;

-- review_matching_evidence: reviews
CREATE OR REPLACE FUNCTION public.review_matching_evidence(evidence_type text, evidence_id uuid, decision verification_status, note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare target_org uuid; target_term uuid; label text;
begin
 if not public.is_platform_admin() then raise exception 'only staff may review evidence' using errcode='42501'; end if;
  perform public.require_admin_permission('reviews');
 if decision not in ('verified','rejected','pending') then raise exception 'invalid review decision' using errcode='22023'; end if;
 -- A factory told only "rejected" or "needs information" has nothing to act on.
 if decision in ('rejected','pending') and coalesce(btrim(note),'')='' then
   raise exception 'add a note telling the factory what to change' using errcode='22023'; end if;
 if evidence_type='capability' then
   update public.factory_capability_evidence e set status=decision,reviewed_by=auth.uid(),reviewed_at=now(),review_note=note where e.id=evidence_id returning org_id,term_id into target_org,target_term;
 elsif evidence_type='certificate' then
   if decision='verified' and not exists(select 1 from public.factory_certifications c join public.documents d on d.id=c.document_id
     where c.id=evidence_id and (c.non_expiring or c.expires_at>=current_date) and c.facility_country is not null and nullif(btrim(c.facility_name),'') is not null
       and (c.scope_all_products or cardinality(c.scope_term_ids)>0)) then raise exception 'complete certificate validity, facility and scope before approval' using errcode='22023'; end if;
   update public.factory_certifications c set status=decision where c.id=evidence_id returning org_id,term_id into target_org,target_term;
 else raise exception 'invalid evidence type' using errcode='22023'; end if;
 if target_org is null then raise exception 'evidence not found' using errcode='P0002'; end if;
 insert into public.matching_evidence_history(org_id,evidence_id,evidence_type,decision,reviewer,note) values(target_org,evidence_id,evidence_type,decision::text,auth.uid(),note);
 -- What the factory sees, in the same transaction; it opens the profile, where the evidence is.
 label:=coalesce((select t.label_en from public.taxonomy_terms t where t.id=target_term),'Your')||case when evidence_type='certificate' then ' certificate' else ' evidence' end;
 insert into public.notifications(org_id,kind,subject_type,subject_id,title,body)
 values(target_org,
   case decision when 'verified' then 'matching_evidence_approved' when 'rejected' then 'matching_evidence_rejected' else 'matching_evidence_needs_information' end,
   'org',target_org,
   case decision when 'verified' then label||' was approved' when 'rejected' then label||' was not accepted' else 'We need more information about '||label end,
   nullif(btrim(note),''));
end $function$;

-- confirm_payment_received: payments
CREATE OR REPLACE FUNCTION public.confirm_payment_received(target_payment uuid, amount_received bigint DEFAULT NULL::bigint, note text DEFAULT NULL::text)
 RETURNS order_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  p public.order_payments;
  o public.production_orders;
  m public.order_milestones;
  charged bigint;
begin
  if not public.is_platform_admin() then
    raise exception 'confirming a payment is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');

  select * into p from public.order_payments where id = target_payment for update;
  if not found then
    raise exception 'payment not found' using errcode = 'P0002';
  end if;

  if p.state <> 'sent' then
    raise exception 'that payment is %; only one marked sent can be confirmed', p.state
      using errcode = '22023';
  end if;

  select * into o from public.production_orders where id = p.order_id for update;
  select * into m from public.order_milestones where id = p.milestone_id for update;

  -- What the brand pays is the step plus TSC's fee, as on the card path:
  -- the fee is added to the brand's payment and the factory gets the step.
  charged := coalesce(p.charged_cents, p.amount_cents + public.payment_fee_cents(p.id));

  update public.order_payments
     set state = 'confirmed', confirmed_by = auth.uid(), confirmed_at = now(),
         charged_cents = charged,
         amount_received_cents = coalesce(amount_received, charged),
         confirmed_note = nullif(btrim(coalesce(note, '')), '')
   where id = p.id
  returning * into p;

  insert into public.payment_events (payment_id, from_state, to_state, actor_user_id, actor_kind)
  values (p.id, 'sent', 'confirmed', auth.uid(), 'admin');

  -- The milestone finishes here, on confirmation, NOT on release. Releasing is
  -- downstream bookkeeping; if the chain waited for it, one forgotten admin
  -- click would freeze a production order permanently, with no error and no
  -- party able to unstick it.
  update public.order_milestones
     set state = 'complete', completed_at = now()
   where id = m.id and state in ('active', 'approved');

  perform public.advance_order_chain(o.id);

  insert into public.notifications
    (org_id, kind, subject_type, subject_id, order_id, title, body)
  values (
    o.factory_org_id, 'payment_confirmed', 'payment', p.id, o.id,
    format('Payment confirmed on %s', o.order_number),
    format('%s has arrived for "%s". You can start this work.',
           public.format_money(p.amount_cents, p.currency), m.title)
  );

  insert into public.notifications
    (org_id, kind, subject_type, subject_id, order_id, title, body)
  values (
    o.brand_org_id, 'payment_confirmed', 'payment', p.id, o.id,
    format('Your payment on %s was confirmed', o.order_number),
    format('%s received. The factory has been told to begin.',
           public.format_money(charged, p.currency))
  );

  return p;
end;
$function$;

-- reject_payment_sent: payments
CREATE OR REPLACE FUNCTION public.reject_payment_sent(target_payment uuid, note text)
 RETURNS order_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  p public.order_payments;
  o public.production_orders;
begin
  if not public.is_platform_admin() then
    raise exception 'this is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');

  if length(btrim(coalesce(note, ''))) = 0 then
    raise exception 'say why it was not received; the brand sees this' using errcode = '22023';
  end if;

  select * into p from public.order_payments where id = target_payment for update;
  if not found then
    raise exception 'payment not found' using errcode = 'P0002';
  end if;
  if p.state <> 'sent' then
    raise exception 'that payment is %', p.state using errcode = '22023';
  end if;

  select * into o from public.production_orders where id = p.order_id;

  update public.order_payments set state = 'due' where id = p.id returning * into p;

  insert into public.payment_events (payment_id, from_state, to_state, actor_user_id, actor_kind, note)
  values (p.id, 'sent', 'due', auth.uid(), 'admin', btrim(note));

  insert into public.notifications
    (org_id, kind, subject_type, subject_id, order_id, title, body)
  values (
    o.brand_org_id, 'payment_rejected', 'payment', p.id, o.id,
    format('We could not find your payment on %s', o.order_number),
    btrim(note)
  );

  return p;
end;
$function$;

-- release_payment_to_factory: payments
CREATE OR REPLACE FUNCTION public.release_payment_to_factory(target_payment uuid, note text DEFAULT NULL::text, paid_to_changed_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS order_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  p public.order_payments;
  o public.production_orders;
  account public.factory_payout_accounts;
  said text := nullif(btrim(coalesce(note, '')), '');
begin
  if not public.is_platform_admin() then
    raise exception 'releasing funds is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');

  -- The company first, the lock withdrawals and refunds take (20261121340000).
  perform 1 from public.orgs where id = (
    select po.factory_org_id from public.order_payments op join public.production_orders po on po.id = op.order_id where op.id = target_payment
  ) for no key update;
  select * into p from public.order_payments where id = target_payment for update;
  if not found then
    raise exception 'payment not found' using errcode = 'P0002';
  end if;

  select * into o from public.production_orders where id = p.order_id;

  if public.is_org_member(o.factory_org_id) then
    raise exception 'you belong to this company, so someone else on the staff must record its payout'
      using errcode = '42501', hint = 'payout_own_company';
  end if;
  if exists (select 1 from public.provider_payouts x where x.payment_id = p.id and x.status = 'processing') then
    raise exception 'a Wise or PayPal payment is under way for this: cancel it first, or it could be paid twice'
      using errcode = '22023', hint = 'payout_in_progress';
  end if;
  if p.state = 'released' then
    raise exception 'that payout was already marked as paid'
      using errcode = '22023', hint = 'payout_already_released';
  end if;
  if p.state <> 'confirmed' then
    raise exception 'that payment is %; only a confirmed one can be released', p.state
      using errcode = '22023';
  end if;
  if p.stripe_charge_id is not null and p.release_requested_at is null then
    raise exception 'the brand has not approved this step yet: money paid through Stripe is paid out once the brand approves it'
      using errcode = '22023';
  end if;
  -- New: the guard release_payment_by_payoneer has, and the pin.
  if p.stripe_payment_intent_id is not null and public.uses_stripe_payout(o.factory_org_id) then
    raise exception 'Stripe pays this factory: retry the payout instead'
      using errcode = '22023', hint = 'payout_stripe';
  end if;
  if p.release_claimed_at is not null or p.stripe_release_started then
    raise exception 'Stripe may already have paid this: press Retry payout, which checks with Stripe first'
      using errcode = '22023', hint = 'payout_stripe_started';
  end if;

  -- The rules every withdrawal follows (20261121340000).
  perform public.per_step_payout_check(p, o.factory_org_id);

  select * into account from public.factory_payout_accounts a
   where a.org_id = o.factory_org_id and a.is_primary;

  if said is null and account.method = 'payoneer' then
    raise exception 'this factory is paid by Payoneer: record the payment ID, or say why it was paid by bank'
      using errcode = '22023', hint = 'payoneer_default';
  end if;
  if said is null or length(said) < 3 or length(said) > 200 or said !~ '[[:alnum:]]' then
    raise exception 'enter the bank''s reference for this transfer'
      using errcode = '22023', hint = 'reference_required';
  end if;
  if public.payout_text_holds_number(o.factory_org_id, said) then
    raise exception 'the factory and the brand can read this, so it cannot hold the account number'
      using errcode = '22023', hint = 'reference_holds_number';
  end if;
  if paid_to_changed_at is not null
     and account.details_changed_at is distinct from paid_to_changed_at then
    raise exception 'this factory changed where it is paid'
      using errcode = '22023', hint = 'payout_changed';
  end if;

  -- The factory pays the wire fee: a payment no bigger than it is refused.
  if public.payment_factory_base_cents(p) <= public.bank_payout_fee_cents() then
    raise exception 'this payment is not more than the bank transfer fee, so nothing would arrive'
      using errcode = '22023', hint = 'fee_too_large';
  end if;

  update public.order_payments
     set state = 'released', released_by = auth.uid(), released_at = now(),
         released_note = said, payout_fee_cents = public.bank_payout_fee_cents()
   where id = p.id
  returning * into p;

  insert into public.bank_payouts
    (payment_id, factory_org_id, account_id, paid_to_holder, paid_to_bank, paid_to_last4, reference, recorded_by)
  values
    (p.id, o.factory_org_id, account.id,
     case when account.method = 'bank' then account.account_name end,
     case when account.method = 'bank' then account.bank_name end,
     case when account.method = 'bank' then account.account_number_last4 end,
     said, auth.uid());

  insert into public.payment_events (payment_id, from_state, to_state, actor_user_id, actor_kind)
  values (p.id, 'confirmed', 'released', auth.uid(), 'admin');

  -- Deliberately no milestone or chain effect. The work already opened when
  -- the payment was confirmed.
  insert into public.notifications
    (org_id, kind, subject_type, subject_id, order_id, title, body)
  values (
    o.factory_org_id, 'funds_released', 'payment', p.id, o.id,
    format('%s released to you', public.format_money(public.payment_factory_base_cents(p) + coalesce(p.payout_fee_cents, 0), p.currency)),
    format('Sent by bank transfer against %s.%s TSC''s note: %s', o.order_number, public.payout_fee_sentence(p), said)
  );

  return p;
end;
$function$;

-- release_payment_by_payoneer: payments
CREATE OR REPLACE FUNCTION public.release_payment_by_payoneer(target_payment uuid, paid_to text, payoneer_payment_id text, note text DEFAULT NULL::text)
 RETURNS order_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  p public.order_payments;
  o public.production_orders;
  current_email text;
  reference text := btrim(coalesce(payoneer_payment_id, ''));
begin
  if not public.is_platform_admin() then
    raise exception 'recording a payout is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');

  -- The company first, the lock withdrawals and refunds take (20261121370000).
  perform 1 from public.orgs where id = (
    select po.factory_org_id from public.order_payments op join public.production_orders po on po.id = op.order_id where op.id = target_payment
  ) for no key update;
  select * into p from public.order_payments where id = target_payment for update;
  if not found then
    raise exception 'payment not found' using errcode = 'P0002';
  end if;

  select * into o from public.production_orders where id = p.order_id;

  if public.is_org_member(o.factory_org_id) then
    raise exception 'you belong to this company, so someone else on the staff must record its payout'
      using errcode = '42501', hint = 'payout_own_company';
  end if;
  if exists (select 1 from public.provider_payouts x where x.payment_id = p.id and x.status = 'processing') then
    raise exception 'a Wise or PayPal payment is under way for this: cancel it first, or it could be paid twice'
      using errcode = '22023', hint = 'payout_in_progress';
  end if;
  if p.state = 'released' then
    raise exception 'that payout was already marked as paid'
      using errcode = '22023', hint = 'payout_already_released';
  end if;
  if p.state <> 'confirmed' then
    raise exception 'that payment is %; only a confirmed one can be released', p.state
      using errcode = '22023';
  end if;
  if p.stripe_charge_id is not null and p.release_requested_at is null then
    raise exception 'the brand has not approved this step yet: money paid through Stripe is paid out once the brand approves it'
      using errcode = '22023';
  end if;
  if p.stripe_payment_intent_id is not null and exists (
    select 1 from public.stripe_connect_accounts s
     where s.org_id = o.factory_org_id and public.uses_stripe_payout(o.factory_org_id)
  ) then
    raise exception 'Stripe pays this factory: retry the payout instead'
      using errcode = '22023', hint = 'payout_stripe';
  end if;
  -- New: a Stripe transfer may exist whatever the route says now.
  if p.release_claimed_at is not null or p.stripe_release_started then
    raise exception 'Stripe may already have paid this: press Retry payout, which checks with Stripe first'
      using errcode = '22023', hint = 'payout_stripe_started';
  end if;

  -- The rules every withdrawal follows, as the other per-step roads (20261121370000).
  perform public.per_step_payout_check(p, o.factory_org_id);

  select a.payoneer_email into current_email
    from public.factory_payout_accounts a
   where a.org_id = o.factory_org_id and a.is_primary and a.method = 'payoneer';
  if current_email is null or current_email <> lower(btrim(coalesce(paid_to, ''))) then
    raise exception 'this factory changed where it is paid'
      using errcode = '22023', hint = 'payout_changed';
  end if;

  if reference !~ '^[A-Za-z0-9._/-]{3,64}$' then
    raise exception 'the Payoneer payment ID is 3 to 64 letters, numbers or - _ . /'
      using errcode = '22023', hint = 'payoneer_id_format';
  end if;
  if exists (
    select 1 from public.payoneer_payouts x
     where lower(x.payoneer_payment_id) = lower(reference)
       and x.factory_org_id <> o.factory_org_id
  ) then
    raise exception 'that Payoneer payment ID is recorded for another factory'
      using errcode = '22023', hint = 'payoneer_id_used';
  end if;

  update public.order_payments
     set state = 'released', released_by = auth.uid(), released_at = now()
   where id = p.id
  returning * into p;

  insert into public.payoneer_payouts
    (payment_id, factory_org_id, paid_to_email, payoneer_payment_id, note, recorded_by)
  values
    (p.id, o.factory_org_id, current_email, reference, nullif(btrim(coalesce(note, '')), ''), auth.uid());

  insert into public.payment_events (payment_id, from_state, to_state, actor_user_id, actor_kind)
  values (p.id, 'confirmed', 'released', auth.uid(), 'admin');

  insert into public.notifications
    (org_id, kind, subject_type, subject_id, order_id, title, body)
  values (
    o.factory_org_id, 'funds_released', 'payment', p.id, o.id,
    format('%s released to you', public.format_money(p.amount_cents, p.currency)),
    format('Sent by Payoneer against %s. Payoneer payment ID %s.', o.order_number, reference)
  );

  return p;
end;
$function$;

-- record_refund_outside_stripe: payments
CREATE OR REPLACE FUNCTION public.record_refund_outside_stripe(target_payment uuid, reference text)
 RETURNS order_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  o public.production_orders;
  p public.order_payments;
  m public.order_milestones;
  said text := nullif(btrim(coalesce(reference, '')), '');
begin
  if not public.is_platform_admin() then
    raise exception 'recording a refund is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');

  select * into o from public.production_orders
   where id = (select order_id from public.order_payments where id = target_payment)
   for update;
  select * into p from public.order_payments where id = target_payment for update;
  if not found then
    raise exception 'payment not found' using errcode = 'P0002';
  end if;

  if public.is_org_member(o.brand_org_id) or public.is_org_member(o.factory_org_id) then
    raise exception 'you belong to a company on this order, so someone else on the staff must record it'
      using errcode = '42501', hint = 'payout_own_company';
  end if;
  if o.status <> 'cancelled' or p.state <> 'confirmed' or p.release_requested_at is not null or p.refund_failed_at is null then
    raise exception 'only a refund that failed on a cancelled order can be recorded this way'
      using errcode = '22023', hint = 'refund_not_failed';
  end if;
  if p.refund_claimed_at is not null and p.refund_claimed_at >= now() - interval '90 seconds' then
    raise exception 'this refund is being tried now: wait a moment'
      using errcode = '22023', hint = 'refund_in_progress';
  end if;
  if said is null or length(said) < 3 or length(said) > 200 or said !~ '[[:alnum:]]' then
    raise exception 'enter the reference for this refund'
      using errcode = '22023', hint = 'reference_required';
  end if;

  update public.order_payments
     set state = 'cancelled',
         charged_cents = coalesce(charged_cents, amount_received_cents),
         refund_claimed_at = null,
         refund_failed_at = null,
         refunded_at = now()
   where id = p.id
  returning * into p;

  insert into public.payment_refund_staff_notes (payment_id, outside_reference, recorded_by)
  values (p.id, said, auth.uid())
  on conflict (payment_id) do update
    set outside_reference = excluded.outside_reference, recorded_by = excluded.recorded_by, updated_at = now();

  insert into public.payment_events (payment_id, from_state, to_state, actor_user_id, actor_kind, note)
  values (p.id, 'confirmed', 'cancelled', auth.uid(), 'admin', 'Refunded to the brand outside Stripe.');

  select * into m from public.order_milestones where id = p.milestone_id;

  insert into public.notifications
    (org_id, kind, subject_type, subject_id, order_id, title, body)
  values
    (o.brand_org_id, 'payment_refunded', 'payment', p.id, o.id,
     format('Your payment for "%s" was refunded', m.title),
     format('%s was cancelled. You were refunded.', o.order_number)),
    (o.factory_org_id, 'payment_refunded', 'payment', p.id, o.id,
     format('The payment for "%s" went back to the brand', m.title),
     format('%s was cancelled.', o.order_number));

  return p;
end;
$function$;

-- claim_withdrawal: payments
CREATE OR REPLACE FUNCTION public.claim_withdrawal(target_withdrawal uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  w public.factory_withdrawals;
  a public.factory_payout_accounts;
  resumed boolean := false;
begin
  if not public.is_platform_admin() then
    raise exception 'paying a factory is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');
  select * into w from public.factory_withdrawals where id = target_withdrawal;
  if not found then
    raise exception 'withdrawal not found' using errcode = 'P0002';
  end if;
  perform public.payout_staff_check(w.org_id);
  perform 1 from public.orgs where id = w.org_id for no key update;
  select * into w from public.factory_withdrawals where id = target_withdrawal for update;
  if w.status = 'paying' then
    if w.lease_until is not null and w.lease_until > now() then
      raise exception 'this is already being paid' using errcode = '22023', hint = 'payout_in_progress';
    end if;
    resumed := true;
  elsif w.status <> 'requested' then
    raise exception 'this withdrawal is %', w.status using errcode = '22023', hint = 'withdrawal_not_waiting';
  end if;
  -- Money refunded after the factory withdrew it, more than its other
  -- earnings cover: TSC recovers it before paying anything more
  -- (20261121210000). The uncovered amount travels in detail, for staff's
  -- sentence (20261121380000).
  if not resumed then
    perform public.check_withdrawal_can_go(w);
  end if;
  select * into a from public.factory_payout_accounts x where x.id = w.account_id;
  if not found or a.payee_changed_at is distinct from w.paid_to_changed_at
     or public.withdrawal_provider_for(a) is distinct from w.provider then
    raise exception 'this factory changed where it is paid' using errcode = '22023', hint = 'payout_changed';
  end if;
  update public.factory_withdrawals
     set status = 'paying', lease_until = now() + interval '90 seconds', updated_at = now(),
         decided_by = coalesce(decided_by, auth.uid()), decided_at = coalesce(decided_at, now())
   where id = w.id returning * into w;
  return jsonb_build_object(
    'withdrawal_id', w.id, 'key', w.attempt_key, 'resumed', resumed, 'provider', w.provider,
    'provider_ref', w.provider_ref, 'amount_cents', w.amount_cents, 'currency', w.currency,
    'org_id', w.org_id, 'account_id', a.id, 'paypal_email', a.paypal_email,
    'wise_recipient_id', a.wise_recipient_id, 'wise_currency', a.wise_currency
  );
end;
$function$;

-- decline_withdrawal: payments
CREATE OR REPLACE FUNCTION public.decline_withdrawal(target_withdrawal uuid, why text)
 RETURNS factory_withdrawals
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  w public.factory_withdrawals;
  said text := nullif(btrim(coalesce(why, '')), '');
begin
  if not public.is_platform_admin() then
    raise exception 'deciding a withdrawal is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');
  select * into w from public.factory_withdrawals where id = target_withdrawal for update;
  if not found then
    raise exception 'withdrawal not found' using errcode = 'P0002';
  end if;
  perform public.payout_staff_check(w.org_id);
  if w.status <> 'requested' then
    raise exception 'only a waiting withdrawal can be declined' using errcode = '22023', hint = 'withdrawal_not_waiting';
  end if;
  if said is null or length(said) < 3 or length(said) > 300 then
    raise exception 'say why, in a sentence the factory will read' using errcode = '22023', hint = 'withdrawal_reason';
  end if;
  update public.factory_withdrawals
     set status = 'declined', reason = said, decided_by = auth.uid(), decided_at = now(), updated_at = now(),
         -- What came back, kept as it was at this moment, like a failed or
         -- cancelled one (20261121310000).
         back_cents = public.withdrawal_back_cents(w)
   where id = w.id returning * into w;
  perform public.withdrawal_notice(w,
    format('Withdrawal of %s declined', public.format_money(w.amount_cents, w.currency)),
    format('%s TSC''s reason: %s', public.withdrawal_back_sentence(w), said));
  return w;
end;
$function$;

-- mark_withdrawal_paid_by_bank: payments
CREATE OR REPLACE FUNCTION public.mark_withdrawal_paid_by_bank(target_withdrawal uuid, reference text)
 RETURNS factory_withdrawals
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  w public.factory_withdrawals;
  said text := nullif(btrim(coalesce(reference, '')), '');
  a public.factory_payout_accounts;
begin
  if not public.is_platform_admin() then
    raise exception 'paying a factory is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');
  select * into w from public.factory_withdrawals where id = target_withdrawal;
  if not found then
    raise exception 'withdrawal not found' using errcode = 'P0002';
  end if;
  perform public.payout_staff_check(w.org_id);
  -- The company first, then the withdrawal, as claim_withdrawal locks them
  -- (20261121230000).
  perform 1 from public.orgs where id = w.org_id for no key update;
  select * into w from public.factory_withdrawals where id = target_withdrawal for update;
  if w.status <> 'requested' then
    raise exception 'only a waiting withdrawal can be marked paid' using errcode = '22023', hint = 'withdrawal_not_waiting';
  end if;
  if w.provider <> 'bank' then
    raise exception 'this withdrawal is paid through its provider' using errcode = '22023', hint = 'withdrawal_provider';
  end if;
  -- Money an open dispute case holds does not leave, by this road either.
  if exists (select 1 from public.payment_takes k
               join public.order_payments p on p.id = k.payment_id
              where k.factory_withdrawal_id = w.id and k.status = 'held'
                and public.payment_case_held(p)) then
    raise exception 'A dispute is open on this payment.' using errcode = '22023', hint = 'withdrawal_dispute_open';
  end if;
  -- claim_withdrawal's check. The account staff would send to is gone, or
  -- its payee details changed since the factory asked: decline, so it asks again.
  select * into a from public.factory_payout_accounts x where x.id = w.account_id;
  if not found or a.payee_changed_at is distinct from w.paid_to_changed_at
     or public.withdrawal_provider_for(a) is distinct from w.provider then
    raise exception 'this factory changed where it is paid' using errcode = '22023', hint = 'payout_changed';
  end if;
  if said is null or length(said) < 3 or length(said) > 200 or said !~ '[[:alnum:]]' then
    raise exception 'enter the bank''s reference for this transfer' using errcode = '22023', hint = 'reference_required';
  end if;
  if public.payout_text_holds_number(w.org_id, said) then
    raise exception 'the factory can read this, so it cannot hold the account number' using errcode = '22023', hint = 'reference_holds_number';
  end if;
  -- The wire fee the factory pays, fixed (bank_payout_fee_cents()).
  if w.amount_cents <= public.bank_payout_fee_cents() then
    raise exception 'this withdrawal is not more than the bank transfer fee, so nothing would arrive'
      using errcode = '22023', hint = 'fee_too_large';
  end if;
  -- The bank transfer already went: recorded as it is, never refused for
  -- the balance. A part refunded since becomes a debt to TSC, which staff
  -- see in To recover (20261121230000).
  perform set_config('tsc.bank_sent', 'on', true);
  update public.factory_withdrawals
     set status = 'paid', paid_at = now(), provider_ref = said, fee_cents = public.bank_payout_fee_cents(),
         receives_minor = w.amount_cents - public.bank_payout_fee_cents(), receives_currency = w.currency,
         decided_by = auth.uid(), decided_at = now(), updated_at = now()
   where id = w.id returning * into w;
  perform set_config('tsc.bank_sent', 'off', true);
  perform public.withdrawal_notice(w,
    format('%s paid out to you', public.format_money(coalesce(w.receives_minor, w.amount_cents), coalesce(w.receives_currency, w.currency))),
    format('Sent by bank transfer to %s. Payout fee %s is taken from this payment: you receive %s. Reference: %s',
           w.paid_to, public.format_money(w.fee_cents, w.currency), public.format_money(w.receives_minor, w.currency), said));
  return w;
end;
$function$;

-- claim_provider_payout: payments
CREATE OR REPLACE FUNCTION public.claim_provider_payout(target_payment uuid, which text, paid_to_changed_at timestamp with time zone, cny_confirmed boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  p public.order_payments;
  o public.production_orders;
  account public.factory_payout_accounts;
  live public.provider_payouts;
  attempt public.provider_payout_attempts;
  resumed boolean := false;
  paid_to text;
begin
  if not public.is_platform_admin() then
    raise exception 'paying a factory is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');

  -- The company first, the lock claim_owed_steps() takes: "Pay again" and a
  -- withdrawal taking the same step go one after the other.
  perform 1 from public.orgs where id = (
    select po.factory_org_id from public.order_payments op join public.production_orders po on po.id=op.order_id where op.id=target_payment
  ) for no key update;
  perform 1 from public.stripe_connect_accounts where org_id=(
    select po.factory_org_id from public.order_payments op join public.production_orders po on po.id=op.order_id where op.id=target_payment
  ) for update;
  select * into p from public.order_payments where id = target_payment for update;
  if not found then
    raise exception 'payment not found' using errcode = 'P0002';
  end if;
  select * into o from public.production_orders where id = p.order_id;
  perform public.payout_staff_check(o.factory_org_id);

  if p.state = 'released' then
    raise exception 'that payout was already paid' using errcode = '22023', hint = 'payout_already_released';
  end if;
  if p.state <> 'confirmed' or p.release_requested_at is null then
    raise exception 'that payment is not approved for payout' using errcode = '22023', hint = 'payout_not_owed';
  end if;
  if p.stripe_payment_intent_id is not null and exists (
    select 1 from public.stripe_connect_accounts s
     where s.org_id = o.factory_org_id and public.uses_stripe_payout(o.factory_org_id)
  ) then
    raise exception 'Stripe pays this factory: retry the payout instead' using errcode = '22023', hint = 'payout_stripe';
  end if;
  if p.release_claimed_at is not null and p.release_claimed_at > now() - interval '10 minutes' then
    raise exception 'a Stripe payout is being made for this payment' using errcode = '22023', hint = 'payout_in_progress';
  end if;

  select * into account from public.factory_payout_accounts a
   where a.org_id = o.factory_org_id and a.is_primary;
  if which = 'wise' and (account.id is null or account.method <> 'bank' or account.wise_recipient_type is null) then
    raise exception 'this factory has no bank account Wise can pay' using errcode = '22023', hint = 'wise_not_set_up';
  end if;
  if which = 'paypal' and (account.id is null or account.method <> 'paypal') then
    raise exception 'this factory has no PayPal address' using errcode = '22023', hint = 'paypal_not_set_up';
  end if;
  if which not in ('wise', 'paypal') then
    raise exception 'unknown payment provider' using errcode = '22023';
  end if;
  if paid_to_changed_at is null or account.details_changed_at is distinct from paid_to_changed_at then
    raise exception 'this factory changed where it is paid' using errcode = '22023', hint = 'payout_changed';
  end if;
  if which = 'wise' and account.wise_currency = 'CNY' and not coalesce(cny_confirmed, false) then
    raise exception 'confirm the contract and invoice statement first' using errcode = '22023', hint = 'cny_statement';
  end if;

  select * into live from public.provider_payouts x
   where x.payment_id = p.id and x.status = 'processing';
  if found then
    if live.provider <> which then
      raise exception 'another payment is under way for this' using errcode = '22023', hint = 'payout_in_progress';
    end if;
    select * into attempt from public.provider_payout_attempts a where a.payout_id = live.id for update;
    if attempt.lease_until is not null and attempt.lease_until > now() then
      raise exception 'this is already being paid' using errcode = '22023', hint = 'payout_in_progress';
    end if;
    resumed := true;
  else
    -- New: only a payment already with this provider may carry on.
    if p.stripe_release_started then
      raise exception 'Stripe may already have paid this: press Retry payout, which checks with Stripe first'
        using errcode = '22023', hint = 'payout_stripe_started';
    end if;
    -- The rules every withdrawal follows (20261121340000).
    perform public.per_step_payout_check(p, o.factory_org_id);
    paid_to := case which
      when 'wise' then format('%s ending %s', account.bank_name, account.account_number_last4)
      else account.paypal_email
    end;
    insert into public.provider_payouts
      (payment_id, factory_org_id, account_id, provider, paid_to, amount_cents, currency, requested_by)
    -- The factory's money for the step, before the provider's fee.
    values (p.id, o.factory_org_id, account.id, which, paid_to, public.payment_factory_base_cents(p) + coalesce(p.payout_fee_cents, 0), p.currency, auth.uid())
    returning * into live;
    insert into public.provider_payout_attempts (payout_id) values (live.id);
    select * into attempt from public.provider_payout_attempts a where a.payout_id = live.id;
  end if;

  update public.provider_payout_attempts a
     set lease_until = now() + interval '90 seconds', updated_at = now(),
         cny_confirmed_by = case when coalesce(cny_confirmed, false) then auth.uid() else a.cny_confirmed_by end,
         cny_confirmed_at = case when coalesce(cny_confirmed, false) then now() else a.cny_confirmed_at end
   where a.payout_id = live.id
  returning * into attempt;

  return jsonb_build_object(
    'payout_id', live.id,
    'key', attempt.attempt_key,
    'stage', attempt.stage,
    'resumed', resumed,
    'provider_ref', live.provider_ref,
    'quote_id', attempt.quote_id,
    'amount_cents', live.amount_cents,
    'currency', p.currency,
    'order_number', o.order_number,
    'account_id', account.id,
    'paypal_email', account.paypal_email,
    'wise_recipient_id', account.wise_recipient_id
  );
end;
$function$;

-- lease_provider_payout: payments
CREATE OR REPLACE FUNCTION public.lease_provider_payout(target_payment uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  o public.production_orders;
  live public.provider_payouts;
  attempt public.provider_payout_attempts;
begin
  if not public.is_platform_admin() then
    raise exception 'paying a factory is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');
  select po.* into o from public.order_payments p
    join public.production_orders po on po.id = p.order_id
   where p.id = target_payment for update of p;
  if not found then
    raise exception 'payment not found' using errcode = 'P0002';
  end if;
  perform public.payout_staff_check(o.factory_org_id);

  select * into live from public.provider_payouts x
   where x.payment_id = target_payment and x.status = 'processing';
  if not found then
    raise exception 'nothing is under way for this payment' using errcode = '22023', hint = 'payout_not_processing';
  end if;
  select * into attempt from public.provider_payout_attempts a where a.payout_id = live.id for update;
  if attempt.lease_until is not null and attempt.lease_until > now() then
    raise exception 'this is already being paid' using errcode = '22023', hint = 'payout_in_progress';
  end if;
  update public.provider_payout_attempts a
     set lease_until = now() + interval '90 seconds', updated_at = now()
   where a.payout_id = live.id;

  return jsonb_build_object(
    'payout_id', live.id, 'provider', live.provider, 'stage', attempt.stage,
    'provider_ref', live.provider_ref, 'provider_item_id', attempt.provider_item_id,
    'staff_sentence', attempt.staff_sentence
  );
end;
$function$;

-- reveal_payout_account_number: payments
CREATE OR REPLACE FUNCTION public.reveal_payout_account_number(target_account uuid)
 RETURNS TABLE(account_number text, number_kind text, changed_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  a public.factory_payout_accounts;
  kind text;
begin
  if not public.is_platform_admin() then
    raise exception 'this is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');

  select * into a from public.factory_payout_accounts x where x.id = target_account;
  if not found then
    raise exception 'that account does not exist' using errcode = 'P0002';
  end if;

  if public.is_org_member(a.org_id) then
    raise exception 'you belong to this company, so someone else on the staff must pay it'
      using errcode = '42501', hint = 'payout_own_company';
  end if;
  if exists (
    select 1 from public.production_orders o
     where o.factory_org_id = a.org_id and public.is_org_member(o.brand_org_id)
  ) then
    raise exception 'your company has an order with this factory, so someone else on the staff must pay it'
      using errcode = '42501', hint = 'reveal_brand_side';
  end if;
  -- New: a withdrawal waiting on, or being paid by, staff to this account is owed too, whichever
  -- of the company's accounts it is (as payout_wise_recipient, 20261116200000).
  if exists (select 1 from public.factory_withdrawals w where w.account_id = a.id and w.status in ('requested', 'paying')) then
    null;
  elsif not a.is_primary or not exists (
    select 1
      from public.order_payments p
      join public.production_orders o on o.id = p.order_id
      left join public.stripe_connect_accounts s on s.org_id = o.factory_org_id
     where o.factory_org_id = a.org_id
       and p.state = 'confirmed'
       and p.release_requested_at is not null
       and not (public.uses_stripe_payout(o.factory_org_id) and p.stripe_payment_intent_id is not null)
  ) then
    raise exception 'TSC does not owe this company a payout by hand, so its number stays hidden'
      using errcode = '22023', hint = 'reveal_not_owed';
  end if;

  select n.number_kind into kind from public.payout_account_numbers n where n.account_id = a.id;
  if kind is null then
    raise exception 'no full account number is on file'
      using errcode = '22023', hint = 'no_number';
  end if;

  insert into public.payout_number_reveals
    (account_id, org_id, org_name, bank_name, last4, staff_user_id, staff_email)
  select a.id, a.org_id, o.name, a.bank_name, a.account_number_last4, auth.uid(),
         (select u.email from auth.users u where u.id = auth.uid())
    from public.orgs o where o.id = a.org_id;

  return query select public.payout_number_plain(a.id), kind, a.details_changed_at;
end;
$function$;

-- payout_wise_recipient: payments
CREATE OR REPLACE FUNCTION public.payout_wise_recipient(target_account uuid)
 RETURNS TABLE(recipient_type text, currency text, number_key text, account_number text, details jsonb, changed_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  a public.factory_payout_accounts;
begin
  if not public.is_platform_admin() then
    raise exception 'this is limited to platform staff' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');

  select * into a from public.factory_payout_accounts x where x.id = target_account;
  if not found then
    raise exception 'that account does not exist' using errcode = 'P0002';
  end if;

  if public.is_org_member(a.org_id) then
    raise exception 'you belong to this company, so someone else on the staff must pay it'
      using errcode = '42501', hint = 'payout_own_company';
  end if;
  if exists (
    select 1 from public.production_orders o
     where o.factory_org_id = a.org_id and public.is_org_member(o.brand_org_id)
  ) then
    raise exception 'your company has an order with this factory, so someone else on the staff must pay it'
      using errcode = '42501', hint = 'reveal_brand_side';
  end if;
  -- New: a withdrawal waiting on, or being paid by, staff to this account is owed too, whichever
  -- of the company's accounts it is.
  if exists (select 1 from public.factory_withdrawals w where w.account_id = a.id and w.status in ('requested', 'paying')) then
    null;
  elsif not a.is_primary or not exists (
    select 1
      from public.order_payments p
      join public.production_orders o on o.id = p.order_id
      left join public.stripe_connect_accounts s on s.org_id = o.factory_org_id
     where o.factory_org_id = a.org_id
       and p.state = 'confirmed'
       and p.release_requested_at is not null
       and not (public.uses_stripe_payout(o.factory_org_id) and p.stripe_payment_intent_id is not null)
  ) then
    raise exception 'TSC does not owe this company a payout by hand, so its number stays hidden'
      using errcode = '22023', hint = 'reveal_not_owed';
  end if;
  if a.wise_recipient_type is null then
    raise exception 'this bank account was not set up for Wise'
      using errcode = '22023', hint = 'wise_not_set_up';
  end if;
  if not exists (select 1 from public.payout_account_numbers n where n.account_id = a.id) then
    raise exception 'no full account number is on file'
      using errcode = '22023', hint = 'no_number';
  end if;

  insert into public.payout_number_reveals
    (account_id, org_id, org_name, bank_name, last4, staff_user_id, staff_email, how)
  select a.id, a.org_id, o.name, a.bank_name, a.account_number_last4, auth.uid(),
         (select u.email from auth.users u where u.id = auth.uid()), 'sent_to_wise'
    from public.orgs o where o.id = a.org_id;

  return query select a.wise_recipient_type, a.wise_currency::text, a.wise_number_key,
    public.payout_number_plain(a.id), a.wise_details, a.details_changed_at;
end;
$function$;

-- set_payout_provider: payments
CREATE OR REPLACE FUNCTION public.set_payout_provider(provider text, region text, enabled boolean)
 RETURNS payout_provider_settings
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  saved public.payout_provider_settings;
begin
  if not public.is_platform_admin() then
    raise exception 'only TSC staff can change payment providers' using errcode = '42501', hint = 'admin_only';
  end if;
  perform public.require_admin_permission('payments');
  if enabled is null then
    raise exception 'say on or off' using errcode = '22023', hint = 'provider_switch_invalid';
  end if;
  update public.payout_provider_settings s
     set enabled = set_payout_provider.enabled, updated_by = auth.uid(), updated_at = now()
   where s.provider = set_payout_provider.provider and s.region = set_payout_provider.region
  returning * into saved;
  if not found then
    raise exception 'no such provider or region' using errcode = '22023', hint = 'provider_switch_invalid';
  end if;
  return saved;
end;
$function$;

-- admin_complete_dispute: payments
CREATE OR REPLACE FUNCTION public.admin_complete_dispute(target_dispute uuid, note text)
 RETURNS order_disputes
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  d public.order_disputes;
  o public.production_orders;
  line text;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may do this' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found then
    raise exception 'case not found' using errcode = 'P0002';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  if public.is_org_member(o.brand_org_id) or public.is_org_member(o.factory_org_id) then
    raise exception 'staff cannot handle a case of a company they belong to' using errcode = '42501';
  end if;
  -- Pressed twice: the first one closed it.
  if d.status = 'resolved' then
    return d;
  end if;
  if d.resolution is null then
    raise exception 'Record a resolution before confirming completion.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(note, ''))) = 0 then
    raise exception 'Add a completion note and confirm that the agreed actions are complete.'
      using errcode = '22023', hint = 'dispute_note';
  end if;

  update public.order_disputes
     set status = 'resolved', completion_note = btrim(note), resolved_at = now(), resolved_by = auth.uid(),
         pending_org_ids = '{}', response_due_on = null, updated_at = now()
   where id = d.id
  returning * into d;
  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body)
  values (d.id, 'completed', null, auth.uid(), btrim(note));

  line := public.dispute_outcome_line(d.resolution, d.decision_amount_cents, o.currency);
  perform public.dispute_notify(o.brand_org_id, 'dispute_resolved', d,
    format('%s dispute resolved', o.order_number), line);
  perform public.dispute_notify(o.factory_org_id, 'dispute_resolved', d,
    format('%s dispute resolved', o.order_number), line);
  return d;
end;
$function$;

-- admin_record_dispute_resolution: payments
CREATE OR REPLACE FUNCTION public.admin_record_dispute_resolution(target_dispute uuid, outcome text, details text, amount_cents bigint DEFAULT NULL::bigint)
 RETURNS order_disputes
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  d public.order_disputes;
  o public.production_orders;
  total bigint;
  line text;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may do this' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found then
    raise exception 'case not found' using errcode = 'P0002';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  if public.is_org_member(o.brand_org_id) or public.is_org_member(o.factory_org_id) then
    raise exception 'staff cannot handle a case of a company they belong to' using errcode = '42501';
  end if;
  if d.status = 'resolved' or d.resolution is not null then
    raise exception '%', case when d.agreement_proposal_id is not null and d.status <> 'resolved'
      then 'This case already has an agreed solution.' else 'This case already has a recorded resolution.' end
      using errcode = '22023', hint = 'dispute_state';
  end if;
  if outcome is null or outcome not in ('Rework or replacement', 'Revised delivery date', 'Partial refund agreed',
       'Full refund agreed', 'Release payment agreed', 'Cancel order by agreement', 'No action required') then
    raise exception 'Choose an outcome.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(details, ''))) = 0 then
    raise exception 'Add the resolution details.' using errcode = '22023', hint = 'dispute_short';
  end if;
  select s.total_cents into total from public.production_order_summary s where s.id = o.id;
  if amount_cents is not null and (amount_cents <= 0 or amount_cents > coalesce(total, 0)) then
    raise exception 'Enter an amount between $0.01 and %.', public.format_money(coalesce(total, 0), o.currency)
      using errcode = '22023', hint = 'dispute_amount';
  end if;

  update public.order_dispute_proposals set status = 'closed_by_tsc'
   where dispute_id = d.id and status = 'pending';
  update public.order_disputes
     set status = 'awaiting_completion', resolution = admin_record_dispute_resolution.outcome,
         decision = btrim(admin_record_dispute_resolution.details),
         decision_amount_cents = admin_record_dispute_resolution.amount_cents,
         pending_org_ids = '{}', response_due_on = null,
         updated_at = now()
   where id = d.id
  returning * into d;
  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body, data)
  values (d.id, 'resolution', null, auth.uid(), btrim(details),
          jsonb_strip_nulls(jsonb_build_object('outcome', outcome, 'amount_cents', amount_cents)));

  line := public.dispute_outcome_line(outcome, amount_cents, o.currency);
  perform public.dispute_notify(o.brand_org_id, 'dispute_resolution_recorded', d,
    format('%s dispute: %s', o.order_number, line), 'Awaiting completion');
  perform public.dispute_notify(o.factory_org_id, 'dispute_resolution_recorded', d,
    format('%s dispute: %s', o.order_number, line), 'Awaiting completion');
  return d;
end;
$function$;

-- admin_dispute_request_response: payments
CREATE OR REPLACE FUNCTION public.admin_dispute_request_response(target_dispute uuid, recipients text, business_days integer, body text)
 RETURNS order_disputes
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  d public.order_disputes;
  o public.production_orders;
  orgs_asked uuid[];
  r uuid;
begin
  if not public.is_platform_admin() then
    raise exception 'only platform admins may do this' using errcode = '42501';
  end if;
  perform public.require_admin_permission('payments');
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found then
    raise exception 'case not found' using errcode = 'P0002';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  if public.is_org_member(o.brand_org_id) or public.is_org_member(o.factory_org_id) then
    raise exception 'staff cannot handle a case of a company they belong to' using errcode = '42501';
  end if;
  if d.status = 'resolved' then
    raise exception 'This case is resolved.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if business_days not in (2, 3, 5) then
    raise exception 'Choose a reply time.' using errcode = '22023', hint = 'dispute_state';
  end if;
  -- Once a solution is agreed or a resolution recorded, nothing is asked of
  -- the parties: asking would undo the agreement and hold the step again.
  if d.resolution is not null then
    raise exception '%', case when d.agreement_proposal_id is not null and d.status <> 'resolved'
      then 'This case already has an agreed solution.' else 'This case already has a recorded resolution.' end
      using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(body, ''))) = 0 then
    raise exception 'Describe what you need.' using errcode = '22023', hint = 'dispute_need';
  end if;
  orgs_asked := case recipients
    when 'both' then array[o.brand_org_id, o.factory_org_id]
    when 'brand' then array[o.brand_org_id]
    when 'factory' then array[o.factory_org_id] end;
  if orgs_asked is null then
    raise exception 'Choose who should respond.' using errcode = '22023', hint = 'dispute_state';
  end if;

  update public.order_disputes
     set pending_org_ids = orgs_asked,
         response_due_on = public.dispute_business_days_after(current_date, business_days),
         status = 'awaiting_response',
         updated_at = now()
   where id = d.id
  returning * into d;
  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body, data)
  values (d.id, 'request', null, auth.uid(), btrim(body),
          jsonb_build_object('recipients', to_jsonb(orgs_asked), 'due_on', d.response_due_on));
  foreach r in array orgs_asked loop
    perform public.dispute_notify(r, 'dispute_response_requested', d,
      format('Our team asked for your response on %s', o.order_number),
      format('Respond by %s', to_char(d.response_due_on, 'Mon FMDD')),
      jsonb_build_object('due_on', d.response_due_on));
  end loop;
  return d;
end;
$function$;

-- release_held_message: messages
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
  perform public.require_admin_permission('messages');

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

-- reject_held_message: messages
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
  perform public.require_admin_permission('messages');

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
