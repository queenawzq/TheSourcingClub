-- ============================================================================
-- Brands open a published vendor's certificates; its business registration
-- stays with TSC's staff.
-- ----------------------------------------------------------------------------
-- 20261108600000 (section 8) already keeps the registration from brands: it
-- can carry the owner's national ID. That stays (confirmed Dec 20, 2026). A
-- brand reads its status on the vendor's page, never the file.
--
-- What changes: a certificate staff rejected no longer opens. Both the
-- documents policy and the storage policy call this function, so the row, the
-- file and its signed link follow one rule.
--
-- Unchanged: the vendor must be published; the reader must belong to a brand;
-- anonymous visitors, other vendors and every other kind of document
-- (contracts, message attachments, photos of an order) stay private.
--
-- The privacy policy said certificates, too, are opened only by staff, which
-- has not been so since 20261104000500. Its next version replaces that one
-- sentence and its date, and nothing else. The edit refuses to run on text
-- that does not read as expected.
-- ============================================================================

create or replace function public.can_preview_vendor_document(target_document uuid)
returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists (
    select 1 from public.documents d
    join public.factory_profiles f on f.org_id = d.org_id
    where d.id = target_document and f.published_at is not null
      and d.kind = 'certificate'
      and d.status <> 'rejected'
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
  new_sentence constant text := 'Business registrations and certificates are stored privately. Business registrations are opened only by our staff during verification. Signed-in brands can view a published vendor''s certificates. Both are opened only through short-lived links.';
begin
  select d.version, d.full_en into current_version, current_text
    from public.legal_documents d
   where d.kind = 'privacy'
   order by d.version desc
   limit 1;
  if current_text is null then
    raise exception 'privacy policy is missing';
  end if;
  if position(old_sentence in current_text) = 0
     or position('Effective November 2026' in current_text) = 0 then
    raise exception 'privacy policy v% does not read as expected; write the next version by hand', current_version;
  end if;

  insert into public.legal_documents (kind, version, onboarding_en, onboarding_zh, full_en, full_zh)
  values ('privacy', current_version + 1, null, null,
    replace(replace(current_text, old_sentence, new_sentence),
      'Effective November 2026', 'Effective December 2026'),
    null);
end;
$$;

notify pgrst, 'reload schema';
