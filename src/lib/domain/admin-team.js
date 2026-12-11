/**
 * Admin Settings: the admin team and each admin's email switches
 * (20261211100000).
 *
 * Every write is a function the database guards: is_platform_admin() and
 * then the `admins` permission. Inviting and resending go through
 * /api/admin-invite, which runs the same functions with the caller's token
 * and emails the link. A refusal reaches the screen as the database's own
 * sentence.
 */
import { supabase, unwrap } from "../supabase.js";

export const ADMIN_PERMISSIONS = ["reviews", "payments", "admins"];

// The database's staff check speaks in lower case for logs; an admin removed
// while the page was open reads this instead.
const NO_LONGER_STAFF = "Your account is no longer on the admin team. Reload the page.";
function teamResult(result) {
  if (result.error?.code === "42501" && /limited to platform staff/i.test(result.error.message ?? "")) {
    throw new Error(NO_LONGER_STAFF);
  }
  return unwrap(result);
}

/** { me: { user_id, permissions }, admins: [...], invitations: [...] } */
export async function adminTeam() {
  return teamResult(await supabase.rpc("admin_team"));
}

async function inviteRoute(body, { signedIn = true } = {}) {
  const headers = { "Content-Type": "application/json" };
  if (signedIn) {
    const { data: { session } } = await supabase.auth.getSession();
    headers.Authorization = `Bearer ${session?.access_token ?? ""}`;
  }
  let response;
  try {
    response = await fetch("/api/admin-invite", { method: "POST", headers, body: JSON.stringify(body) });
  } catch {
    throw new Error("No connection. Check your internet and try again.");
  }
  const result = await response.json().catch(() => ({}));
  if (!response.ok || result.error) {
    const failure = new Error(response.status === 403 && /limited to platform staff/i.test(result.error ?? "")
      ? NO_LONGER_STAFF : result.error || "That didn't go through. Try again.");
    failure.code = result.code ?? null;
    throw failure;
  }
  return result;
}

/** Saves the invitation and emails the link: { id, email, emailed, reason }. */
export function inviteAdmin(email, permissions) {
  return inviteRoute({ action: "invite", email, permissions });
}

/** A new link, open for seven more days. */
export function resendAdminInvitation(id) {
  return inviteRoute({ action: "resend", id });
}

export async function revokeAdminInvitation(id) {
  return teamResult(await supabase.rpc("revoke_admin_invitation", { target_invitation: id }));
}

export async function setAdminPermissions(userId, permissions) {
  return teamResult(await supabase.rpc("set_admin_permissions", { target_user: userId, new_permissions: permissions }));
}

export async function removeAdmin(userId) {
  return teamResult(await supabase.rpc("remove_admin", { target_user: userId }));
}

/** { reviews, rfqs, money, permissions } for the signed-in admin (signups is still returned, unused). */
export async function myAdminEmails() {
  return teamResult(await supabase.rpc("my_admin_email_preferences"));
}

/** category: "reviews" (sign-ups and profiles) | "rfqs" | "money" */
export async function setAdminEmail(category, enabled) {
  return teamResult(await supabase.rpc("set_admin_email_preference", { category, enabled }));
}

/** What an invitation link's page may say before sign-in: { state, email }. */
export function adminInvitationPreview(token) {
  return inviteRoute({ action: "preview", token }, { signedIn: false });
}

/** The signed-in person joins the admin team: { permissions }. */
export async function acceptAdminInvitation(token) {
  return unwrap(await supabase.rpc("accept_admin_invitation", { token }));
}
