-- ============================================================================
-- Brands open a published vendor's business registration again, as well as its
-- certificates.
-- ----------------------------------------------------------------------------
-- 20261108600000 (section 8) narrowed can_preview_vendor_document() to
-- certificates only. Reversing that is a product decision: a signed-in brand
-- may now view, in a view-only pop-up on the vendor's profile, both the
-- registration and the certificates of any published vendor, as the
-- 20261104000500 version allowed. Both the documents policy and the storage
-- policy call this function, so this one change opens both.
--
-- Unchanged: the vendor must be published; the reader must belong to a brand;
-- anonymous visitors, other vendors and every other kind of document
-- (contracts, message attachments, photos of an order) stay private.
--
-- The privacy policy said these files are opened only by staff. Its next
-- version replaces that one sentence and nothing else. The edit refuses to
-- run on text that does not read as expected.
-- ============================================================================

create or replace function public.can_preview_vendor_document(target_document uuid)
returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists (
    select 1 from public.documents d
    join public.factory_profiles f on f.org_id = d.org_id
    where d.id = target_document and f.published_at is not null
      and d.kind in ('business_registration', 'certificate')
      and exists (select 1 from public.org_members m join public.orgs o on o.id = m.org_id
                  where m.user_id = auth.uid() and o.type = 'brand')
  );
$$;

revoke all on function public.can_preview_vendor_document(uuid) from public, anon;
grant execute on function public.can_preview_vendor_document(uuid) to authenticated;

do $$
declare
  current_version integer;
  current_text    text;
  old_sentence constant text := 'Business registrations and certificates are stored privately and are opened only by our staff during verification, through short-lived links.';
  new_sentence constant text := 'Business registrations and certificates are stored privately. Brands signed in to the platform can view a published vendor''s business registration and certificates, and our staff open them during verification, always through short-lived links.';
begin
  select d.version, d.full_en into current_version, current_text
    from public.legal_documents d
   where d.kind = 'privacy'
   order by d.version desc
   limit 1;
  if current_text is null then
    raise exception 'privacy policy is missing';
  end if;
  if position(old_sentence in current_text) = 0 then
    raise exception 'privacy policy v% does not read as expected; write the next version by hand', current_version;
  end if;

  insert into public.legal_documents (kind, version, onboarding_en, onboarding_zh, full_en, full_zh)
  values ('privacy', current_version + 1, null, null, replace(current_text, old_sentence, new_sentence), null);
end;
$$;

notify pgrst, 'reload schema';
