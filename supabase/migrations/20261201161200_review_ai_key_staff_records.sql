-- The automatic AI review's key (20261201161100), reviewed:
--
--   * A registry check staff record ("Record check") and a staff edit (Edit
--     details, Change type, an address) are staff checks too, so each moves the
--     key: the staff rows of registry_checks (not automatic) and every
--     org_review_changes row a person wrote (changed_by set). Before this the
--     suggestions kept "Official registry check has not been run" beside the
--     card's "Checks passed".
--   * The photo check is not a staff check. It runs on its own when the page
--     opens (and again after a staff mark, which is in verification_signals and
--     already moves the key), so photo_checks no longer moves the key: it paid
--     for runs no person asked for.
-- Same signature.

create or replace function public.review_submission_key(target_org uuid)
returns timestamptz
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select greatest(
    coalesce(
      (select coalesce(f.onboarding_completed_at, f.created_at) from public.factory_profiles f where f.org_id = target_org),
      (select coalesce(b.onboarding_completed_at, b.created_at) from public.brand_profiles b where b.org_id = target_org)
    ),
    (select max(x.resubmitted_at) from public.review_resubmission_email_outbox x where x.org_id = target_org),
    (select max(s.checked_at) from public.verification_signals s where s.org_id = target_org and not s.automatic),
    (select max(r.reasoned_at) from public.verification_check_reasons r where r.org_id = target_org),
    (select max(c.recorded_at) from public.company_facts c where c.org_id = target_org),
    (select max(e.edited_at) from public.verification_field_edits e where e.org_id = target_org),
    (select max(n.entered_at) from public.registration_number_entries n where n.org_id = target_org),
    (select max(t.reviewed_at) from public.registry_trader_reviews t where t.org_id = target_org),
    (select max(g.checked_at) from public.registry_checks g where g.org_id = target_org and not g.automatic),
    (select max(h.changed_at) from public.org_review_changes h where h.org_id = target_org and h.changed_by is not null)
  );
$$;
revoke all on function public.review_submission_key(uuid) from public, anon, authenticated;
grant execute on function public.review_submission_key(uuid) to service_role;
