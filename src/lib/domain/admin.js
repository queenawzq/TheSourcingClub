/**
 * Platform administration.
 *
 * Deliberately thin. Everything privileged happens in review_document(),
 * which is security definer and already gated on is_platform_admin() — this
 * module only finds the queue and calls it.
 */
import { countedQueue } from "../../shared/payments-board-sections.mjs";
import { orgTypeRefusal } from "../../shared/org-type-words.mjs";
import { signupFinished } from "../../shared/signup-finished.mjs";
import { supabase, unwrap } from "../supabase.js";
import { readByIds, readEveryPage } from "../read-pages.js";
import { getColourSplits, getRfq } from "./rfq.js";
import { listQuotesForRfq } from "./quote.js";
import { listLinks, listTermsByKind } from "./taxonomy.js";
import { permissionLabel } from "./org.js";
export { updateCompanyProfile } from "./verification-score.js";

/** True when the signed-in user is on the platform_admins table. */
export async function isPlatformAdmin() {
  const { data, error } = await supabase.rpc("is_platform_admin");
  if (error) return false;
  return Boolean(data);
}

export async function deleteBrand(orgId, confirmName) {
  return staffRoute("/api/admin-delete-brand", {
    body: { orgId, confirmName }, failure: "The brand could not be deleted",
  });
}

export async function deleteFactory(orgId, confirmName) {
  return staffRoute("/api/admin-delete-factory", {
    body: { orgId, confirmName }, failure: "The factory could not be deleted",
  });
}

/**
 * Documents waiting on a decision.
 *
 * Only registrations and certificates are ever reviewed; everything else in
 * the documents table stays `unverified` and nobody looks at it.
 */
export async function pendingReviews() {
  return unwrap(
    await supabase
      .from("documents")
      .select("id, org_id, kind, bucket, storage_path, file_name, mime_type, size_bytes, status, created_at, orgs (name, type, slug)")
      .in("kind", ["business_registration", "certificate"])
      .in("status", ["pending", "unverified"])
      .order("created_at", { ascending: true }),
    "load the review queue",
  );
}

export async function recentlyReviewed(limit = 20) {
  return unwrap(
    await supabase
      .from("documents")
      .select("id, org_id, kind, file_name, status, reviewed_at, review_note, orgs (name, type)")
      .in("status", ["verified", "rejected"])
      .order("reviewed_at", { ascending: false })
      .limit(limit),
    "load recent decisions",
  );
}

/**
 * Approve or reject. Verifying a business registration verifies the org, which
 * is what lets a factory quote — so this one call is the gate for the entire
 * marketplace.
 */
export async function reviewDocument(documentId, decision, note = null) {
  return unwrap(
    await supabase.rpc("review_document", {
      document_id: documentId,
      decision,
      note,
    }),
    `record the ${decision} decision`,
  );
}

/**
 * ===========================================================================
 * Org-level review — the verification queue the admin design actually works in
 * ===========================================================================
 * review_document() above decides one file. These decide one *company*, which
 * is the unit a reviewer thinks in and the thing a factory is waiting on.
 * Both write the same verification_status column, so they cannot disagree.
 */

// admin_verification_queue()'s `order by` (20261026000700_admin_review_fixes.sql):
// undecided first, oldest submission first inside that. Keep the two in step.
// The queue is read a page at a time (PostgREST stops at 1,000 rows), by
// org_id, because a page boundary inside a tie of that order can skip or
// repeat a company.
const QUEUE_RANK = { ready_for_review: 0, in_review: 1, needs_information: 2 };
function queueOrder(a, b) {
  const rank = (QUEUE_RANK[a.state] ?? 3) - (QUEUE_RANK[b.state] ?? 3);
  if (rank) return rank;
  // Postgres sorts nulls last in ascending order.
  if (a.submitted_at == null || b.submitted_at == null) {
    if (a.submitted_at != null || b.submitted_at != null) return a.submitted_at == null ? 1 : -1;
  } else {
    const time = new Date(a.submitted_at) - new Date(b.submitted_at);
    if (time) return time;
  }
  return String(a.org_id).localeCompare(String(b.org_id));
}

/**
 * Every company waiting on, or already carrying, a decision, and every company
 * that sent its registration without finishing signup (`signupFinished` false).
 *
 * `verificationChecks` and `verificationScore` arrive on the row rather than
 * from a second call. The designed screen loads this queue once and hands the
 * review screen a member of the array — there is no detail fetch to hang them
 * off — and the queue is staff-sized.
 *
 * Nothing here is computed in JavaScript. The score is a weighted mean of the
 * checks and both come from SQL, because the same arithmetic in two places
 * drifts; see the capacity note in CLAUDE.md. This layer reshapes, it does not
 * calculate.
 */
export async function verificationQueue() {
  // A page at a time by org_id, then back in the queue's own order: see
  // queueOrder below.
  const [queueRows, activityRows] = await Promise.all([
    readEveryPage(
      () => supabase.rpc("admin_verification_queue_all").order("org_id"),
      "load the verification queue",
      "org_id",
    ),
    // What happened last and why each company is waiting. A database
    // without this function yet (a site live during the deploy) still
    // draws the queue, with the old dates and no reasons.
    readEveryPage(
      () => supabase.rpc("admin_verification_queue_activity").order("org_id"),
      "load the queue's activity",
      "org_id",
    ).catch(() => []),
  ]);
  const rows = queueRows.sort(queueOrder);
  const activityByOrg = new Map((activityRows ?? []).map((row) => [row.org_id, row]));

  const factoryIds = (rows ?? []).filter((row) => row.org_type === "factory").map((row) => row.org_id);
  const productionByOrg = new Map();
  const makesByOrg = new Map();
  const categoriesByOrg = new Map();
  const capabilitiesByOrg = new Map();
  if (factoryIds.length) {
    // In id batches: past ~195 factories one `in` list was longer than the
    // address allows (read-pages.js).
    const links = await readByIds(factoryIds, (batch) => supabase.from("taxonomy_links")
      .select("org_id, taxonomy_terms!inner(kind, label_en)")
      .in("org_id", batch)
      .eq("subject_type", "factory_profile")
      .order("org_id").order("term_id"), "load factory capabilities");
    for (const link of links ?? []) {
      const groups = capabilitiesByOrg.get(link.org_id) ?? {};
      (groups[link.taxonomy_terms.kind] ??= new Set()).add(link.taxonomy_terms.label_en);
      capabilitiesByOrg.set(link.org_id, groups);
      if (!["production_type", "make", "product_category"].includes(link.taxonomy_terms.kind)) continue;
      const target = link.taxonomy_terms.kind === "production_type" ? productionByOrg
        : link.taxonomy_terms.kind === "make" ? makesByOrg : categoriesByOrg;
      const labels = target.get(link.org_id) ?? new Set();
      labels.add(link.taxonomy_terms.label_en);
      target.set(link.org_id, labels);
    }
  }

  return (rows ?? []).map((row) => ({
    orgId: row.org_id,
    name: row.org_name,
    type: row.org_type,
    slug: row.org_slug,
    location: row.location,
    legalName: row.legal_name,
    websiteUrl: row.website_url,
    intro: row.intro,
    submittedAt: row.submitted_at,
    state: row.state,
    risk: row.risk,
    note: row.note,
    ownerUserId: row.owner_user_id,
    ownerName: row.owner_name,
    verificationStatus: row.verification_status,
    evidenceReceived: row.evidence_received,
    evidenceExpected: row.evidence_expected,
    vendorKind: row.vendor_kind,
    profileCompletion: row.profile_completion,
    verificationScore: row.verification_score,
    verificationChecks: row.verification_checks ?? [],
    capabilities: row.capabilities ?? [],
    productionTypes: [...(productionByOrg.get(row.org_id) ?? [])].sort(),
    makes: [...(makesByOrg.get(row.org_id) ?? categoriesByOrg.get(row.org_id) ?? [])].sort(),
    capabilityGroups: Object.entries(capabilitiesByOrg.get(row.org_id) ?? {}).map(([kind, labels]) => ({ kind, items: [...labels].sort() })),
    decidedAt: row.decided_at,
    // False for a company that sent its registration but has not finished
    // signup (signed the terms): its own queue tab, never Active.
    signupFinished: row.signup_finished !== false,
    activity: queueActivity(activityByOrg.get(row.org_id)),
  }));
}

/** The latest event that needs staff, and the facts a waiting reason reads. */
function queueActivity(row) {
  if (!row) return null;
  return {
    at: row.activity_at,
    kind: row.activity_kind,
    hasRegistration: row.has_registration,
    termsSigned: row.terms_signed,
    infoRequestedAt: row.info_requested_at,
    repliedAt: row.replied_at,
  };
}

/**
 * Calls `onChange` when anything the queue shows may have changed: a company
 * signed up, submitted, uploaded evidence or signed, or staff changed a
 * review (admin_queue_signals, staff-readable, in supabase_realtime). Returns
 * the unsubscribe. `onConnected(true|false)` follows the live connection.
 */
export function watchVerificationQueue(onChange, onConnected) {
  const channel = supabase
    .channel(`admin-queue:${Math.random().toString(36).slice(2)}`)
    .on("postgres_changes", { event: "INSERT", schema: "public", table: "admin_queue_signals" }, onChange)
    .on("postgres_changes", { event: "UPDATE", schema: "public", table: "admin_queue_signals" }, onChange)
    .subscribe((status) => onConnected?.(status === "SUBSCRIBED"));
  return () => { supabase.removeChannel(channel); };
}

/**
 * Everything a company submitted during onboarding.
 *
 * Whole rows rather than a picked list of columns: the review modal used a
 * curated six-entry list and looked up eight keys that were never in it, so
 * year founded, team size, MOQ, lead time and the rest all rendered as an em
 * dash. A field added to onboarding tomorrow arrives here on its own.
 */
export async function orgSubmission(orgId) {
  const [submissionResult, tierResult, teamResult] = await Promise.all([
    supabase.rpc("admin_verification_detail", { target_org: orgId }),
    supabase.rpc("admin_factory_tier_eligibility", { target_org: orgId }),
    // Read-only for staff: what each person may do (org_members_read lets
    // staff read memberships; nothing lets them change one).
    supabase.from("org_members").select("role, permissions, title, user_profiles (email), orgs (type)").eq("org_id", orgId),
  ]);
  const submission = unwrap(submissionResult, "load the submitted profile");
  const team = new Map((teamResult.data ?? []).map((row) => [row.user_profiles?.email, row]));
  const members = (submission?.members ?? []).map((member) => {
    const row = team.get(member.email);
    if (!row) return member;
    const kind = row.orgs?.type === "factory" ? "factory" : "brand";
    const held = row.role === "owner" ? ["Everything (owner)"] : (row.permissions ?? []).map((key) => permissionLabel(key, kind));
    return { ...member, title: row.title, permissionsText: held.length ? held.join(", ") : "No permissions" };
  });
  return { ...submission, members, trustEligibility: tierResult.error ? null : tierResult.data };
}

/**
 * The files a company uploaded about itself.
 *
 * Scoped by the RPC to what belongs to the company rather than to a deal, so
 * order, quote and message attachments stay out. Reading the rows and minting
 * a signed URL both work through ordinary RLS: `documents_own` and the
 * org-private storage read policy each end in `or is_platform_admin()`.
 */
export async function orgDocuments(orgId) {
  return unwrap(
    await supabase.rpc("admin_org_documents", { target_org: orgId }),
    "load the submitted documents",
  );
}

/**
 * The review's History tab, staff only: submissions, terms, uploads, staff
 * checks and decisions, newest first (admin_review_history, 20261210300000).
 */
export async function reviewHistory(orgId) {
  return unwrap(
    await supabase.rpc("admin_review_history", { target_org: orgId }),
    "load the review history",
  ) ?? [];
}

/** Take a review, or hand it to another admin. */
export async function claimReview(orgId, assignTo = null) {
  return unwrap(
    await supabase.rpc("admin_claim_review", { target_org: orgId, assign_to: assignTo }),
    "claim the review",
  );
}

/**
 * The three states the company hears about. 'in_review' and
 * 'ready_for_review' are internal movements and deliberately send nothing —
 * telling a factory "someone opened your file" is noise.
 */
const NOTIFIES_COMPANY = new Set(["approved", "needs_information", "declined"]);

/**
 * Approve, decline, or send it back.
 *
 * `needs_information` requires a note and the database enforces that — a
 * factory told only "Needs information" has nothing to act on. The note
 * reaches them as a notification written in the same transaction, and as an
 * email: a company that never opens the app would otherwise never learn its
 * review moved, which defeats the one decision that asks them to act.
 */
export async function decideReview(orgId, decision, note = null, risk = null, tier = null, expectedType = null) {
  const review = unwrap(
    await supabase.rpc("admin_review_decision_with_tier", {
      target_org: orgId,
      decision,
      note,
      risk,
      tier,
      expected_type: expectedType,
    }),
    `record the ${decision.replace(/_/g, " ")} decision`,
  );

  if (!NOTIFIES_COMPANY.has(decision)) return review;
  return { ...review, decisionEmail: await sendReviewEmails(orgId, { decision }) };
}

/**
 * Sends the company's due review emails and says what happened
 * (api/send-review-decision.js lists the outcomes). Never throws: the decision
 * is recorded either way, and a failure here is an outcome to report.
 */
async function sendReviewEmails(orgId, { decision = null, resend = false } = {}) {
  try {
    const { data: { session } } = await supabase.auth.getSession();
    const response = await fetch("/api/send-review-decision", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${session?.access_token ?? ""}`,
      },
      body: JSON.stringify({ orgId, decision, resend }),
    });
    const result = await response.json().catch(() => ({}));
    if (!response.ok || !result.outcome) {
      return { outcome: "error", error: result.error || "The email could not be sent. The daily job will try again." };
    }
    return result;
  } catch {
    return { outcome: "error", error: "The email service could not be reached. The daily job will try again." };
  }
}

/** Staff: switch a company between brand and factory, before approval. */
export { orgTypeRefusal };

export async function setOrgType(orgId, type) {
  const result = await supabase.rpc("admin_set_org_type", { target_org: orgId, new_type: type });
  const words = result.error ? orgTypeRefusal(result.error.message) : null;
  if (words) throw new Error(words);
  return unwrap(result, "change the type");
}

/** "Resend email" on the review page: the current decision's failed or unsent emails. */
export function resendReviewEmails(orgId) {
  return sendReviewEmails(orgId, { resend: true });
}

/**
 * Who the company's current review emails went to, and how each went:
 * { decision, current, recipients: [{ email, name, status, attempts, reason, sent_at }], members_without_email }.
 */
export async function reviewEmailStatus(orgId) {
  return unwrap(
    await supabase.rpc("admin_review_email_status", { target_org: orgId }),
    "read the review emails",
  );
}

/**
 * Draft the note for a needs-information decision. The model only suggests
 * copy: the reviewer can edit it, and decideReview is still the only action
 * that records or sends anything. Without the model the note is built from
 * the incomplete checks, and `notice` says so and why.
 */
export async function suggestReviewRequest({ orgId, companyName, entityType, gaps, reader = null }) {
  try {
    const { data: { session } } = await supabase.auth.getSession();
    const response = await fetch("/api/suggest-review-request", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${session?.access_token ?? ""}`,
      },
      body: JSON.stringify({ orgId, companyName, entityType, gaps, reader }),
    });
    const result = await response.json();
    return {
      message: typeof result.message === "string" ? result.message.trim() : "",
      error: result.error ?? (response.ok ? null : "The suggestion could not be generated."),
      notice: result.notice ?? null,
    };
  } catch (error) {
    return { message: "", error: error.message };
  }
}

/**
 * ===========================================================================
 * Marketplace oversight
 * ===========================================================================
 * The rfq and quote policies already let staff read both tables. What they
 * could not do is read them across every org at once with the counts
 * attached, which is what the admin RFQ and quote tables show.
 */

// The queues' own `row_limit` cut the tables at 200 without saying so, and
// PostgREST stops any read at 1,000. So every row is asked for and read a
// page at a time, by its unique id (the functions' order has ties, and a page
// boundary inside a tie can skip or repeat a row), then put back newest first
// as the functions order them (20260912000100, 20261022000400).
const ALL_ROWS = 2147483647;
const newestFirst = (when) => (a, b) => String(when(b)).localeCompare(String(when(a)));

/** Whether a request is on staff's RFQ list (admin_rfq_queue: every request but drafts). */
export async function rfqIsListed(rfqId) {
  const { data, error } = await supabase.rpc("admin_rfq_queue", { row_limit: ALL_ROWS }).select("rfq_id").eq("rfq_id", rfqId);
  // Unknown is not "missing": the link is left as it is.
  if (error) return true;
  return (data ?? []).length > 0;
}

export async function rfqQueue() {
  const rows = (await readEveryPage(
    () => supabase.rpc("admin_rfq_queue", { row_limit: ALL_ROWS }).order("rfq_id"),
    "load marketplace requests",
    "rfq_id",
  )).sort(newestFirst((row) => row.published_at ?? row.created_at));

  return (rows ?? []).map((row) => ({
    id: row.rfq_id,
    title: row.title,
    brandOrgId: row.brand_org_id,
    brandName: row.brand_name,
    status: row.status,
    visibility: row.visibility,
    quantityTotal: row.quantity_total,
    currency: row.currency,
    invitedCount: row.invited_count,
    quoteCount: row.quote_count,
    latestQuoteAt: row.latest_quote_at,
    quoteDeadline: row.quote_deadline,
    publishedAt: row.published_at,
    awardedAt: row.awarded_at,
    createdAt: row.created_at,
  }));
}

// The function sorts a quote with no submitted_at by its created_at, which it
// does not return: those go last.
export async function quoteQueue() {
  const rows = (await readEveryPage(
    () => supabase.rpc("admin_quote_queue", { row_limit: ALL_ROWS }).order("quote_id"),
    "load marketplace quotes",
    "quote_id",
  )).sort((a, b) => (a.submitted_at == null) - (b.submitted_at == null) || newestFirst((row) => row.submitted_at)(a, b));

  return (rows ?? []).map((row) => ({
    id: row.quote_id,
    rfqId: row.rfq_id,
    rfqTitle: row.rfq_title,
    brandOrgId: row.brand_org_id,
    brandName: row.brand_name,
    factoryOrgId: row.factory_org_id,
    factoryName: row.factory_name,
    status: row.status,
    version: row.version,
    // Already production + samples, summed in SQL. JavaScript never adds money.
    totalCents: row.total_cents,
    currency: row.currency,
    submittedAt: row.submitted_at,
    decidedAt: row.decided_at,
  }));
}

/**
 * One request as staff open it: the brief, and every quote on it that the
 * quote list shows (everything but drafts, revisions and withdrawals
 * included). Read through the same readers the brand's screens use, so staff
 * see the brand's figures; the rfqs and quotes read policies already end in
 * `or is_platform_admin()`.
 */
export async function rfqDetail(rfqId) {
  const [rfq, termIds, terms, colourSplits, quotes] = await Promise.all([
    getRfq(rfqId),
    listLinks("rfq", rfqId),
    listTermsByKind(["product_category", "incoterm"]),
    getColourSplits(rfqId),
    listQuotesForRfq(rfqId, { statuses: ["submitted", "accepted", "declined", "superseded", "withdrawn"] }),
  ]);
  const linked = new Set(termIds);
  return {
    rfq,
    categories: (terms.product_category ?? []).filter((term) => linked.has(term.id)),
    incoterms: terms.incoterm ?? [],
    colourSplits,
    quotes,
  };
}

/**
 * The four numbers on the overview.
 *
 * `paymentsAwaitingConfirmation` stands where the design puts "low-confidence
 * checks". It is a real figure and a more urgent one: platform staff have no
 * org and so cannot be notified of anything. It counts the payments only a
 * person can move: payouts owed that Stripe did not make (a factory it cannot
 * pay, paid by bank, Wise or PayPal) and a cancelled order's refund Stripe
 * refused (held money is otherwise refunded automatically). It
 * no longer counts bank-wire claims (20261108309000). This count is the only
 * prompt there is.
 */
export async function overviewMetrics() {
  const rows = await unwrap(
    await supabase.rpc("admin_overview_metrics"),
    "load the marketplace overview",
  );
  const row = rows?.[0] ?? {};
  const paymentsHref = await paymentsQueueHref();

  return {
    profilesAwaitingReview: row.profiles_awaiting_review ?? 0,
    profilesSubmittedToday: row.profiles_submitted_today ?? 0,
    rfqsSubmittedToday: row.rfqs_submitted_today ?? 0,
    quotesSubmittedToday: row.quotes_submitted_today ?? 0,
    paymentsAwaitingConfirmation: row.payments_awaiting_confirmation ?? 0,
    // The payments board is the app's, not the console's.
    paymentsHref,
  };
}

/**
 * paymentsQueueHref(): where "Payments owed" opens, the board's tab that holds
 * what it counts, by the board's own rule (countedQueue,
 * src/shared/payments-board-sections.mjs): Payout owed, else Failed, else
 * Processing, else Withdrawals (waiting or being paid), else Needs checking.
 * Never throws: the plain board is the fallback.
 */
export async function paymentsQueueHref() {
  const board = "/app.html/admin/payments";
  try {
    const [rows, tried, asked, attention] = await Promise.all([
      supabase.rpc("admin_payment_board"),
      supabase.rpc("admin_provider_attempts"),
      supabase.rpc("admin_withdrawals"),
      supabase.rpc("admin_balance_attention"),
    ]);
    if (rows.error || tried.error || asked.error || attention.error) return board;
    const attempts = new Map((tried.data ?? []).map((attempt) => [attempt.payment_id, attempt]));
    const pool = new Set(asked.data?.pool_payment_ids ?? []);
    const queue = countedQueue(rows.data ?? [], attempts, pool);
    if (queue === "payout") return board;
    if (queue === "failed") return `${board}?tab=failed`;
    if (queue === "clearing") return `${board}?tab=processing`;
    if ((asked.data?.withdrawals ?? []).some((w) => ["requested", "paying"].includes(w.status))) return `${board}?tab=withdrawals`;
    if ((attention.data?.disputed?.length ?? 0) + (attention.data?.stuck?.length ?? 0) > 0) return `${board}?tab=needs_checking`;
    return board;
  } catch {
    return board;
  }
}

async function adminUserRequest(options = {}) {
  const { data: { session } } = await supabase.auth.getSession();
  const response = await fetch("/api/admin-users", {
    ...options,
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${session?.access_token ?? ""}`,
      ...options.headers,
    },
  });
  const result = await response.json();
  if (!response.ok) throw new Error(result.error || "the user directory could not be loaded");
  return result;
}

/** The companies that finished signup (onboarding_completed_at set), from their profile rows. */
export function finishedSignups(factories = [], brands = []) {
  return new Set([...(factories ?? []), ...(brands ?? [])].filter((row) => row.onboarding_completed_at).map((row) => row.org_id));
}

// Whether a person's company finished signup: the same rule as api/admin-users.js (R11).
export { signupFinished };

async function directUserDirectory() {
  // Each a page at a time: one read stops at 1,000 rows without saying so,
  // and the users past it showed no name and "No company".
  const [{ data: auth }, ...lists] = await Promise.all([
    supabase.auth.getUser(),
    readEveryPage(() => supabase.from("user_profiles").select("id, email, full_name, created_at").order("id"), "load users"),
    readEveryPage(() => supabase.from("org_members").select("user_id, org_id, created_at, orgs (name, type)").order("created_at").order("user_id").order("org_id"), "load users", (row) => `${row.user_id}:${row.org_id}`),
    readEveryPage(() => supabase.from("platform_admins").select("user_id").order("user_id"), "load users", "user_id"),
    readEveryPage(() => supabase.from("factory_profiles").select("org_id, vendor_kind, onboarding_completed_at").order("org_id"), "load users", "org_id"),
    readEveryPage(() => supabase.from("brand_profiles").select("org_id, onboarding_completed_at").order("org_id"), "load users", "org_id"),
  ]);
  const [profiles, members, admins, factories, brands] = lists.map((data) => ({ data }));

  const memberships = new Map();
  for (const membership of members.data ?? []) {
    if (!memberships.has(membership.user_id)) memberships.set(membership.user_id, membership);
  }
  const adminIds = new Set((admins.data ?? []).map((admin) => admin.user_id));
  const vendorKinds = new Map((factories.data ?? []).map((profile) => [profile.org_id, profile.vendor_kind]));
  const finished = finishedSignups(factories.data, brands.data);

  return (profiles.data ?? []).map((profile) => {
    const membership = memberships.get(profile.id);
    const org = Array.isArray(membership?.orgs) ? membership.orgs[0] : membership?.orgs;
    const isAdmin = adminIds.has(profile.id);
    return {
      id: profile.id,
      email: profile.email || "",
      name: profile.full_name || profile.email?.split("@")[0] || "Unnamed user",
      company: isAdmin ? "The Sourcing Club" : org?.name || "No company",
      orgType: isAdmin ? "admin" : org?.type || null,
      vendorKind: membership?.org_id ? vendorKinds.get(membership.org_id) ?? null : null,
      ...signupFinished(isAdmin, membership?.org_id, finished),
      createdAt: profile.created_at,
      lastActiveAt: null,
      disabled: false,
      protected: profile.id === auth?.user?.id,
    };
  });
}

/** Real Supabase Auth users, visible only to platform staff. */
export async function userDirectory() {
  try {
    const result = await adminUserRequest();
    return result.users ?? [];
  } catch {
    // Vite serves the app locally without Vercel's api/ functions. The same
    // signed-in admin can still read the real directory through RLS; only
    // Auth-only fields such as last sign-in and ban state are unavailable.
    return directUserDirectory();
  }
}

/** Disable or restore a real Supabase Auth account. */
export async function setUserDisabled(userId, disabled) {
  return adminUserRequest({
    method: "PATCH",
    body: JSON.stringify({ userId, disabled }),
  });
}

/**
 * Send one of the product's emails, with sample data, to the signed-in
 * admin's own address. The server builds it with the same code as the real
 * send and refuses anyone who is not staff.
 */
export async function sendTestEmail(template, locale = "en") {
  const { data: { session } } = await supabase.auth.getSession();
  const response = await fetch("/api/send-test-email", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${session?.access_token ?? ""}`,
    },
    body: JSON.stringify({ template, locale }),
  });
  const result = await response.json().catch(() => ({}));
  if (!response.ok || !result.sent) throw new Error(result.error || "the test email could not be sent");
  return result;
}

/**
 * Run the daily job now: capacity reminders, steps due soon, then every
 * queued email. Test sites have no crons, so staff run it from here; running
 * it twice sends nothing twice.
 */
export async function runDailyJobs() {
  const { data: { session } } = await supabase.auth.getSession();
  const response = await fetch("/api/cron-daily", {
    method: "POST",
    headers: { Authorization: `Bearer ${session?.access_token ?? ""}` },
  });
  const result = await response.json().catch(() => ({}));
  if (!response.ok || result.error) throw new Error(result.error || "the daily jobs could not run");
  return result;
}

/** POST/GET to one of our own staff routes with the session, and say why it failed. */
async function staffRoute(path, { method = "POST", body, failure }) {
  const { data: { session } } = await supabase.auth.getSession();
  const response = await fetch(path, {
    method,
    headers: {
      ...(body ? { "Content-Type": "application/json" } : {}),
      Authorization: `Bearer ${session?.access_token ?? ""}`,
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const result = await response.json().catch(() => ({}));
  if (!response.ok || result.error) throw new Error(result.error || failure);
  return result;
}

/**
 * Ask the AI for review suggestions ("check") or a draft "needs more
 * information" note ("draft"). Suggestions are text a person reads, never a
 * score; a draft only fills the text box, and staff send it.
 */
export async function reviewAssist(action, orgId, { topics = [], hint = "" } = {}) {
  return staffRoute("/api/admin-review-assist", {
    body: { action, orgId, topics, hint },
    failure: action === "draft" ? "the note could not be drafted" : "the suggestions could not be loaded",
  });
}

/** Starts the automatic review of the company's latest submission: { state: 'done' | 'busy' | 'failed' | 'capped' }. Never throws. */
export async function autoReview(orgId) {
  try {
    return await staffRoute("/api/admin-review-assist", { body: { action: "auto", orgId }, failure: "the suggestions could not be loaded" });
  } catch {
    return { state: "failed" };
  }
}

/** The stored suggestions for this company's latest submission, and where its run stands: { check, run }. */
export async function latestReviewAssists(orgId) {
  return unwrap(
    await supabase.rpc("admin_review_assists", { target_org: orgId }),
    "load the last suggestions",
  );
}

/** Exactly what the AI reads about a company: shown under the suggestions. */
export async function reviewAssistInput(orgId) {
  return unwrap(
    await supabase.rpc("admin_review_assist_input", { target_org: orgId }),
    "load what the AI reads",
  );
}

/** What a test-data cleanup would delete. Test sites only; never production. */
export async function testDataPreview() {
  return staffRoute("/api/admin-test-data", { method: "GET", failure: "the test data could not be listed" });
}

/** Delete the confirmed test companies and users; the database re-checks each. */
export async function purgeTestData(orgIds, userIds) {
  return staffRoute("/api/admin-test-data", {
    body: { orgIds, userIds },
    failure: "the test data could not be deleted",
  });
}

/**
 * PayPal and Wise, switched on or off per region by staff (20261117200000).
 * Rows are { provider, region, enabled, updated_at }.
 */
export async function listPayoutProviders() {
  return unwrap(
    await supabase.from("payout_provider_settings").select("provider, region, enabled, updated_at").order("provider").order("region"),
    "load the payment providers",
  ) ?? [];
}

/** Staff only: the database refuses anyone else. */
export async function setPayoutProvider(provider, region, enabled) {
  return unwrap(
    await supabase.rpc("set_payout_provider", { provider, region, enabled }),
    "change the payment provider",
  );
}
