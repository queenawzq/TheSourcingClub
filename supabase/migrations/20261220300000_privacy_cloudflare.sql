-- ============================================================================
-- Privacy policy, next version: Cloudflare checks sign-ups.
-- ----------------------------------------------------------------------------
-- The sign-up form runs Cloudflare Turnstile, which receives the visitor's IP
-- address and browser details to tell a person from an automated program
-- (20261220310000_signup_security_check.sql). Cloudflare joins the list of
-- service providers; nothing else changes.
--
-- Only the provider list's "Zoom for video calls;" is edited, so this applies
-- in either order with another new version that edits a different sentence.
--
-- A new row; earlier versions stay. English only, like every earlier version;
-- nobody signs anything new. The edit refuses to run on text that does not
-- read as expected, so a changed policy is written by hand instead.
-- ============================================================================

do $$
declare
  current_version integer;
  current_text    text;
  zoom_old constant text := 'Zoom for video calls;';
  zoom_new constant text := 'Zoom for video calls; Cloudflare to check, when an account is created, that a person is signing up and not an automated program (Cloudflare Turnstile);';
begin
  select d.version, d.full_en into current_version, current_text
    from public.legal_documents d
   where d.kind = 'privacy'
   order by d.version desc
   limit 1;
  if current_text is null then
    raise exception 'privacy policy is missing';
  end if;
  if position(zoom_old in current_text) = 0
     or position(zoom_old in substr(current_text, position(zoom_old in current_text) + 1)) > 0
     or position('Cloudflare' in current_text) > 0 then
    raise exception 'privacy policy v% does not read as expected; write the next version by hand', current_version;
  end if;

  insert into public.legal_documents (kind, version, onboarding_en, onboarding_zh, full_en, full_zh)
  values ('privacy', current_version + 1, null, null, replace(current_text, zoom_old, zoom_new), null);
end;
$$;
