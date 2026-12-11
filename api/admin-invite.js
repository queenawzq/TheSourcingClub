import { createClient } from "@supabase/supabase-js";
import { EMAIL_LOGO_URL } from "./_email-assets.js";
import { supabaseServerEnv } from "./_supabase-env.js";
import { publicAppUrl, sendOneEmail, serviceClient } from "./_notification-sender.js";
import { isLiveMarketplace } from "./_admin-email-sender.js";
// Vercel compiles api/*.js as CommonJS; import the ESM email builder lazily.
const loadEmails = () => import("../scripts/generate-notification-email.mjs");

/**
 * Admin Settings → Admins: inviting an admin, sending the invitation again,
 * and what the invitation link's page may say before anyone signs in.
 *
 *   invite   { email, permissions }  the caller's token runs invite_admin()
 *   resend   { id }                  resend_admin_invitation(): a new link
 *   preview  { token }               no sign-in: the address and whether the
 *                                    invitation is still open
 *
 * The database decides everything (is_platform_admin, the `admins`
 * permission, an open invitation per address). It hands back the link's
 * token once; it is put in the email and nowhere else. An invitation that is
 * saved but not emailed is answered with the reason, and can be resent.
 */
export default async function handler(request, response) {
  if (request.method !== "POST") {
    response.status(405).json({ error: "method not allowed" });
    return;
  }
  const { supabaseUrl, anonKey, serviceKey } = supabaseServerEnv();
  if (!supabaseUrl || !anonKey || !serviceKey) {
    response.status(503).json({ error: "Invitations are not set up on this server.", code: "not_set_up" });
    return;
  }
  let body;
  try {
    body = typeof request.body === "string" ? JSON.parse(request.body || "{}") : request.body ?? {};
  } catch {
    body = null;
  }
  if (!body || typeof body !== "object") {
    response.status(400).json({ error: "That request couldn't be read. Reload the page and try again.", code: "bad_request" });
    return;
  }
  const service = serviceClient(supabaseUrl, serviceKey);

  if (body.action === "preview") {
    const token = String(body.token ?? "");
    if (!/^[0-9a-f]{64}$/.test(token)) {
      response.status(200).json({ state: "unknown", email: null });
      return;
    }
    const { data, error } = await service.rpc("admin_invitation_preview", { token });
    if (error) {
      response.status(502).json({ error: "The invitation could not be read. Try again." });
      return;
    }
    const row = (data ?? [])[0];
    response.status(200).json({ state: row?.state ?? "unknown", email: row?.email ?? null });
    return;
  }

  const authorization = request.headers.authorization ?? "";
  if (!authorization.startsWith("Bearer ")) {
    response.status(401).json({ error: "Your sign-in has expired. Sign in again.", code: "signed_out" });
    return;
  }
  const caller = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: authorization } },
  });

  let result;
  if (body.action === "resend") {
    result = await caller.rpc("resend_admin_invitation", { target_invitation: String(body.id ?? "") });
  } else if (body.action === "invite") {
    const permissions = Array.isArray(body.permissions) ? body.permissions.map(String) : [];
    result = await caller.rpc("invite_admin", { invite_email: String(body.email ?? ""), invite_permissions: permissions });
  } else {
    response.status(400).json({ error: "unknown action" });
    return;
  }

  const { data, error } = result;
  if (error && /^PGRST30/.test(error.code ?? "")) {
    response.status(401).json({ error: "Your sign-in has expired. Sign in again.", code: "signed_out" });
    return;
  }
  // Two invitations to one address at the same moment: the second reads as
  // the open invitation it ran into, not as the unique index.
  if (error?.code === "23505" && !error.hint) {
    response.status(409).json({ error: "This address already has an open invitation. Resend it from Invited.", code: "already_invited" });
    return;
  }
  if (error) {
    const status = { 42501: 403, 23505: 409, 54000: 429, 22023: 400, P0002: 404 }[error.code] ?? 400;
    response.status(status).json({ error: error.message, code: error.hint || "refused" });
    return;
  }
  const invite = (data ?? [])[0];
  if (!invite) {
    response.status(502).json({ error: "The invitation could not be saved. Try again." });
    return;
  }

  // Who sent it, for the email's title, read with the service key.
  const { data: saved } = await service.from("admin_invitations").select("invited_by").eq("id", invite.id).maybeSingle();
  const { data: inviter } = saved?.invited_by
    ? await service.from("user_profiles").select("full_name").eq("id", saved.invited_by).maybeSingle()
    : { data: null };

  let delivery = { sent: false, reason: "email_not_set_up" };
  try {
    const { adminInviteEmail } = await loadEmails();
    const env = {
      // Test sites say so in the subject, as every staff email does.
      subjectPrefix: isLiveMarketplace() ? "" : "[Test] ",
      appUrl: publicAppUrl(request),
      logoUrl: EMAIL_LOGO_URL,
      supportEmail: process.env.SUPPORT_EMAIL ?? "operations@contact.sourcing-club.com",
      companyAddress: process.env.COMPANY_ADDRESS ?? "New York, USA",
    };
    delivery = await sendOneEmail({
      // A new token each time: each send is a new email.
      key: `admin-invite-${invite.id}-${invite.token.slice(0, 12)}`,
      to: invite.email,
      message: adminInviteEmail({
        token: invite.token,
        inviterName: inviter?.full_name,
        permissions: invite.permissions,
        email: invite.email,
        expiresAt: invite.expires_at,
      }, env),
    });
  } catch (failure) {
    console.error("admin-invite: the email did not go out", failure?.message ?? failure);
    delivery = { sent: false, reason: "email_failed" };
  }
  if (delivery.sent) console.log(`admin-invite: emailed ${delivery.providerId ?? "(no id)"} to @${invite.email.split("@")[1]}`);

  response.status(200).json({ id: invite.id, email: invite.email, emailed: delivery.sent, reason: delivery.sent ? null : delivery.reason });
}
