import { createClient } from "@supabase/supabase-js";
import { supabaseServerEnv } from "./_supabase-env.js";
import { emailTransport, sendDueNotificationEmails, serviceClient } from "./_notification-sender.js";
import { sendDueAdminEmails } from "./_admin-email-sender.js";
import { sendResubmissionAlerts, sendReviewDecisionEmails } from "./_review-decision-sender.js";
import { refundCancelledOrders, stripeFrom } from "./_stripe.js";
import { sweepProviderPayouts } from "./payout-sync.js";
import { sweepCheckingMessages } from "./_message-sweep.js";

/**
 * The daily job: capacity reminders and steps due soon
 * (run_daily_notifications), then every email still queued: notifications,
 * review decisions that failed or never went (at most five attempts each, the
 * company's current decision only), staff alerts for profiles sent back, and
 * the emails to every platform admin (api/_admin-email-sender.js).
 *
 * Vercel's cron calls it once a day (vercel.json) with GET and
 * `Authorization: Bearer $CRON_SECRET`. Test sites have no crons, so platform
 * staff can also run it from Admin → Settings ("Run daily jobs now") with a
 * POST carrying their own session. Running it twice sends nothing twice:
 * notification_reminders records every reminder that went out.
 *
 * It also refunds held money on cancelled orders that is still held (a page
 * closed before it asked, Stripe down, a refusal): nothing waits on staff.
 * Each refund is claimed first, so this never refunds twice.
 *
 * And it screens messages a closed page left `checking` (api/_message-sweep.js),
 * as the server, the same way a send is screened.
 */

// Leaves room under Vercel's function time limit.
const DRAIN_BUDGET_MS = 40_000;

async function isStaff(authorization, supabaseUrl, anonKey) {
  if (!authorization.startsWith("Bearer ")) return false;
  const caller = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: authorization } },
  });
  const { data, error } = await caller.rpc("is_platform_admin");
  return !error && data === true;
}

export default async function handler(request, response) {
  if (request.method !== "GET" && request.method !== "POST") {
    response.status(405).json({ error: "method not allowed" });
    return;
  }
  const { supabaseUrl, anonKey, serviceKey } = supabaseServerEnv();
  if (!supabaseUrl || !anonKey || !serviceKey) {
    response.status(503).json({ error: "the daily job is not configured on the server" });
    return;
  }

  const authorization = request.headers.authorization ?? "";
  const cronSecret = process.env.CRON_SECRET;
  const isCron = request.method === "GET" && Boolean(cronSecret) && authorization === `Bearer ${cronSecret}`;
  if (!isCron && !(request.method === "POST" && (await isStaff(authorization, supabaseUrl, anonKey)))) {
    response.status(401).json({ error: "platform staff access is required" });
    return;
  }

  const service = serviceClient(supabaseUrl, serviceKey);
  const { data: reminders, error: runError } = await service.rpc("run_daily_notifications");
  if (runError) {
    response.status(500).json({ error: "the daily reminders could not be written" });
    return;
  }

  // Before the emails, so the refund's notifications go out in this run.
  let refunds = null;
  try {
    const stripe = stripeFrom();
    if (stripe) refunds = await refundCancelledOrders({ stripe, db: service });
  } catch (error) {
    console.error("cron-daily: cancelled-order refunds", error?.message);
    refunds = { error: "the cancelled-order refunds could not be checked" };
  }

  // Messages a closed page left `checking` (api/_message-sweep.js). Before the
  // emails, so a message delivered here is emailed in this run. Never fails the job.
  // Its time comes out of the emails' budget, not on top of it, so the job
  // takes no longer than it did before.
  const drainStarted = Date.now();
  let messages = null;
  try {
    messages = await sweepCheckingMessages(service);
  } catch (error) {
    console.error("cron-daily: message sweep", error?.message);
    messages = { error: "the messages left checking could not be read" };
  }

  // Reminders are written either way; without a provider they wait queued.
  const emails = { sent: 0, skipped: 0, failed: 0, more: false, configured: false };
  const mail = emailTransport();
  if (mail) {
    emails.configured = true;
    const started = drainStarted;
    try {
      do {
        const batch = await sendDueNotificationEmails(service, request, mail);
        emails.sent += batch.sent;
        emails.skipped += batch.skipped;
        emails.failed += batch.failed;
        emails.more = batch.more;
      } while (emails.more && Date.now() - started < DRAIN_BUDGET_MS);
    } catch (error) {
      response.status(500).json({ reminders, refunds, messages, emails, error: error.message });
      return;
    }
  }

  // Staff's own emails (api/_admin-email-sender.js), and what is newly
  // waiting on staff for money. Never fails the job.
  const staff = { sent: 0, skipped: 0, failed: 0, more: false };
  if (mail) {
    // Same budget as the company emails, not on top of it.
    try {
      do {
        const batch = await sendDueAdminEmails(service, request, mail);
        staff.sent += batch.sent;
        staff.skipped += batch.skipped;
        staff.failed += batch.failed;
        staff.more = batch.more;
      } while (staff.more && Date.now() - drainStarted < DRAIN_BUDGET_MS);
    } catch (error) {
      console.error("cron-daily: staff emails", error?.message);
      staff.error = "the staff email queue could not be read";
    }
  }

  // Review emails retry here; staff can also resend one from the review page.
  const reviews = { sent: 0, skipped: 0, failed: 0, unconfirmed: 0, alerts: 0 };
  if (mail) {
    try {
      const decisions = await sendReviewDecisionEmails(service, request, { max: 50 });
      reviews.sent = decisions.sent.length;
      reviews.skipped = decisions.skipped.length;
      reviews.failed = decisions.failed.length;
      reviews.unconfirmed = decisions.unconfirmed.length;
      const alerts = await sendResubmissionAlerts(service, request, { max: 50 });
      reviews.alerts = alerts.sent;
      reviews.failed += alerts.failed;
      reviews.unconfirmed += alerts.unconfirmed;
    } catch (error) {
      response.status(500).json({ reminders, refunds, messages, emails, reviews, error: error.message });
      return;
    }
  }

  // Wise and PayPal payouts nobody read back (api/payout-sync.js). Never fails the job.
  try {
    console.log("payout sweep:", JSON.stringify(await sweepProviderPayouts(service)));
  } catch (error) {
    console.error("payout sweep:", error.message);
  }

  response.status(200).json({ reminders, refunds, messages, emails, staff, reviews, error: null });
}
