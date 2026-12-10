import { EMAIL_LOGO_URL } from "./_email-assets.js";
import { emailTransport, publicAppUrl, sendOneEmail } from "./_notification-sender.js";
import { supabaseServerEnv } from "./_supabase-env.js";
// Vercel compiles api/*.js as CommonJS; import the ESM email builder lazily.
const loadNotificationEmail = () => import("../scripts/generate-notification-email.mjs");

/**
 * Delivers what is due in admin_email_outbox: the emails to platform staff
 * (a new company, a profile sent for review, a request published, money
 * waiting on staff). Staff have no org, so the company outbox cannot reach
 * them; the database writes one row per admin per event
 * (20261210200000_admin_emails.sql) and this only sends, with the same
 * transport, frame and retries as the company emails.
 *
 * Run by the same callers as the company emails: api/notification-emails
 * (the browser's kick after any write) and api/cron-daily.
 */

const BATCH = 10;

// The live marketplace's project (PRODUCTION_REF in api/admin-test-data.js,
// not imported: that file is a route).
const PRODUCTION_REF = "wxzliajdtwekqdvwzqfb";

/**
 * Whether these emails are about real customers: a Vercel production deploy
 * on the live database. Local, previews and qa are test sites, and their
 * staff emails say so in the subject.
 */
export function isLiveMarketplace(env = process.env) {
  return env.VERCEL_ENV === "production" && String(supabaseServerEnv(env).supabaseUrl ?? "").includes(PRODUCTION_REF);
}
// Resend's free plan allows two requests a second.
const RESEND_SPACING_MS = 550;
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * Claims one batch and sends it.
 * @returns {{ sent, skipped, failed, more }} or throws when the queue can't be read
 */
export async function sendDueAdminEmails(service, request, mail = emailTransport()) {
  const result = { sent: 0, skipped: 0, failed: 0, more: false };
  if (!mail) return result;
  const { data: rows, error } = await service.rpc("claim_admin_emails", { max_rows: BATCH });
  if (error) throw new Error("the staff email queue could not be read");

  const { adminEmail } = await loadNotificationEmail();
  const env = {
    subjectPrefix: isLiveMarketplace() ? "" : "[Test] ",
    appUrl: publicAppUrl(request),
    logoUrl: EMAIL_LOGO_URL,
    supportEmail: process.env.SUPPORT_EMAIL ?? "operations@contact.sourcing-club.com",
    companyAddress: process.env.COMPANY_ADDRESS ?? "New York, USA",
  };

  for (const [index, row] of (rows ?? []).entries()) {
    try {
      // Built inside the try: a row the builder throws on is a failed try
      // (retried, then given up), never one left in `sending`.
      const message = adminEmail(row, env);
      if (!message) {
        await service.rpc("skip_admin_email", { outbox_id: row.id, reason: `no email for ${row.kind}` });
        result.skipped += 1;
        continue;
      }
      if (mail.name === "resend" && index > 0) await wait(RESEND_SPACING_MS);
      const delivery = await sendOneEmail({ key: `admin-${row.id}`, to: row.recipient_email, message }, mail);
      if (!delivery.sent) {
        await service.rpc("skip_admin_email", { outbox_id: row.id, reason: "reserved test address" });
        result.skipped += 1;
        continue;
      }
      await service.rpc("finish_admin_email", { outbox_id: row.id, delivered: true, provider: delivery.providerId ?? null, error_text: null });
      result.sent += 1;
    } catch (sendError) {
      await service.rpc("finish_admin_email", {
        outbox_id: row.id, delivered: false, provider: null, error_text: String(sendError?.message || sendError),
      });
      result.failed += 1;
    }
  }
  result.more = (rows?.length ?? 0) === BATCH;
  return result;
}
