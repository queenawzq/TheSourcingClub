/**
 * Order disputes (migration 20261129300000). The interface the screens use;
 * every write is a database function that checks the caller first.
 *
 * A case belongs to an order. Both companies on the order and staff read it
 * (RLS); a person in both companies names which one it acts for (`orgId`).
 * Only the disputed money is held: the step the case names, or every step
 * of the order for "Whole order", while still with TSC, until staff mark the
 * case resolved.
 */
import { supabase, unwrap } from "../supabase.js";
import { uploadDocument, urlFor } from "./documents.js";
import { eventDetail, eventTitle, statusWord } from "../../shared/disputes/words.mjs";

const DISPUTE_COLUMNS = `
  id, case_number, order_id, milestone_id, opened_by_org_id, reason, details, desired,
  amount_cents, currency, status, pending_org_ids, response_due_on, resolution, decision,
  decision_amount_cents, agreed_due_on, agreement_proposal_id, completion_note, resolved_at,
  created_at, updated_at,
  order_milestones (title)
`;

/**
 * The database's own sentences for the case's rules are Queena's words
 * ("A dispute is already open on this order.", "Write at least 20
 * characters.", …), so they are shown as they are. Anything else goes
 * through the usual unwrap().
 */
function shown(result, context) {
  const { error } = result;
  if (error && (error.code === "22023" || (error.code === "42501" && /^(dispute_|missing_permission)/.test(error.hint ?? "")))) {
    const message = error.message.charAt(0).toUpperCase() + error.message.slice(1);
    const refused = new Error(message);
    refused.cause = error;
    refused.code = error.code;
    refused.hint = error.hint;
    throw refused;
  }
  return unwrap(result, context);
}

async function uploadEvidence(orgId, orderId, files) {
  const ids = [];
  for (const file of files ?? []) {
    const doc = await uploadDocument({ orgId, kind: "milestone_update", file, scopeId: orderId });
    ids.push(doc.id);
  }
  return ids;
}

const cents = (amount) => {
  if (amount === null || amount === undefined || String(amount).trim() === "") return null;
  return Math.round(Number(amount) * 100);
};

/**
 * Every case on an order, newest first, shaped for the screens.
 * `names` maps org id → company name (brand and factory of the order).
 *
 * → [{ id, caseNumber, status, statusWord, milestoneId, stepTitle, reason, details, desired,
 *      amountCents, currency, openedByOrgId, openedByName, pendingOrgIds, pendingNames,
 *      responseDueOn, resolution, decision, decisionAmountCents, agreedDueOn, agreementProposalId,
 *      completionNote, resolvedAt, createdAt, updatedAt, open,
 *      files: [{ id, name, size, byName, onOpen }],
 *      events: [{ id, kind, title, detail, at, files: [...] }],
 *      proposals: [{ id, seq, byOrgId, byName, toOrgId, toName, outcome, details, amountCents,
 *                    dueOn, status, responseNote, respondedByOrgId, respondedByName }] }]
 */
export async function listOrderDisputes(orderId, names = {}) {
  const disputes = unwrap(
    await supabase.from("order_disputes").select(DISPUTE_COLUMNS).eq("order_id", orderId).order("created_at", { ascending: false }),
    "read the dispute",
  ) ?? [];
  if (!disputes.length) return [];
  const ids = disputes.map((d) => d.id);
  const [events, proposals] = await Promise.all([
    supabase.from("order_dispute_events")
      .select("id, dispute_id, kind, actor_org_id, body, data, created_at, documents!documents_dispute_event_id_fkey (id, org_id, bucket, storage_path, file_name, size_bytes)")
      .in("dispute_id", ids).order("created_at"),
    supabase.from("order_dispute_proposals")
      .select("id, dispute_id, seq, by_org_id, to_org_id, outcome, details, amount_cents, due_on, status, response_note, responded_by_org_id, responded_at, created_at")
      .in("dispute_id", ids).order("seq"),
  ]);
  const eventRows = unwrap(events, "read the dispute") ?? [];
  const proposalRows = unwrap(proposals, "read the dispute") ?? [];
  return disputes.map((d) => shapeDispute(d, eventRows.filter((e) => e.dispute_id === d.id),
    proposalRows.filter((p) => p.dispute_id === d.id), names));
}

export function shapeDispute(d, eventRows, proposalRows, names) {
  const byId = Object.fromEntries(proposalRows.map((p) => [p.id, p]));
  const fileOf = (doc, orgId) => ({
    id: doc.id, name: doc.file_name, size: doc.size_bytes, byName: names[doc.org_id ?? orgId] ?? "",
    onOpen: async () => { const url = await urlFor(doc); if (url) window.open(url, "_blank", "noopener"); },
  });
  const events = eventRows.map((e) => ({
    id: e.id, kind: e.kind, at: e.created_at,
    title: eventTitle(e, { names, proposals: byId }),
    detail: eventDetail(e, { names, proposals: byId, currency: d.currency }),
    files: (e.documents ?? []).map((doc) => fileOf(doc, e.actor_org_id)),
  }));
  return {
    id: d.id, caseNumber: d.case_number, status: d.status, statusWord: statusWord(d.status),
    open: d.status !== "resolved",
    milestoneId: d.milestone_id, stepTitle: d.milestone_id ? d.order_milestones?.title ?? "" : "Whole order",
    reason: d.reason, details: d.details, desired: d.desired, amountCents: d.amount_cents, currency: d.currency,
    openedByOrgId: d.opened_by_org_id, openedByName: names[d.opened_by_org_id] ?? "",
    pendingOrgIds: d.pending_org_ids ?? [], pendingNames: (d.pending_org_ids ?? []).map((id) => names[id] ?? ""),
    responseDueOn: d.response_due_on, resolution: d.resolution, decision: d.decision,
    decisionAmountCents: d.decision_amount_cents, agreedDueOn: d.agreed_due_on,
    agreementProposalId: d.agreement_proposal_id, completionNote: d.completion_note,
    resolvedAt: d.resolved_at, createdAt: d.created_at, updatedAt: d.updated_at,
    files: events.flatMap((e) => e.files),
    events,
    proposals: proposalRows.map((p) => ({
      id: p.id, seq: p.seq, byOrgId: p.by_org_id, byName: names[p.by_org_id] ?? "", toOrgId: p.to_org_id,
      toName: names[p.to_org_id] ?? "", outcome: p.outcome, details: p.details, amountCents: p.amount_cents,
      dueOn: p.due_on, status: p.status, responseNote: p.response_note,
      respondedByOrgId: p.responded_by_org_id, respondedByName: names[p.responded_by_org_id] ?? "",
    })),
  };
}

/** The open case per order, for the order lists: { [orderId]: { id, caseNumber, status, milestoneId } }. */
export async function openDisputesByOrder(orderIds) {
  if (!orderIds?.length) return {};
  const rows = unwrap(
    await supabase.from("order_disputes").select("id, case_number, order_id, status, milestone_id, reason")
      .in("order_id", orderIds).order("created_at", { ascending: false }),
    "read the disputes",
  ) ?? [];
  const out = {};
  for (const r of rows) {
    // The newest case per order (open, or the last resolved one for "Dispute resolved").
    if (!out[r.order_id]) out[r.order_id] = { id: r.id, caseNumber: r.case_number, status: r.status, statusWord: statusWord(r.status), milestoneId: r.milestone_id, reason: r.reason, open: r.status !== "resolved" };
  }
  return out;
}

/** Is this step on hold (an open case on it, or on the whole order)? */
export function stepOnHold(dispute, milestoneId) {
  return Boolean(dispute?.open && (dispute.milestoneId === null || dispute.milestoneId === milestoneId));
}

export async function openDispute({ orderId, orgId, milestoneId = null, reason, details, desired, amount = null, files = [] }) {
  const documentIds = await uploadEvidence(orgId, orderId, files);
  return shown(await supabase.rpc("open_order_dispute", {
    target_order: orderId, acting_org: orgId, target_milestone: milestoneId, reason, details, desired,
    amount_cents: cents(amount), document_ids: documentIds,
  }), "open the dispute");
}

export async function respondToDispute({ disputeId, orderId, orgId, body, files = [] }) {
  const documentIds = await uploadEvidence(orgId, orderId, files);
  return shown(await supabase.rpc("respond_to_order_dispute", {
    target_dispute: disputeId, acting_org: orgId, body, document_ids: documentIds,
  }), "send the response");
}

export async function proposeSolution({ disputeId, orgId, outcome, details, amount = null, dueOn = null }) {
  return shown(await supabase.rpc("propose_dispute_solution", {
    target_dispute: disputeId, acting_org: orgId, outcome, details, amount_cents: cents(amount), due_on: dueOn || null,
  }), "send the proposal");
}

/** answer: "accepted" | "declined" */
export async function answerSolution({ proposalId, orgId, answer, reason = null }) {
  return shown(await supabase.rpc("answer_dispute_solution", {
    target_proposal: proposalId, acting_org: orgId, answer, reason,
  }), "answer the proposal");
}

// ----- Staff -----

/** → [{ id, caseNumber, status, statusWord, orderId, orderNumber, orderTitle, brandName, factoryName, reason, stepTitle, updatedAt }] */
export async function adminDisputeQueue() {
  const rows = unwrap(await supabase.rpc("admin_dispute_queue"), "read the disputes") ?? [];
  return rows.map((r) => ({
    id: r.id, caseNumber: r.case_number, status: r.status, statusWord: statusWord(r.status), orderId: r.order_id,
    orderNumber: r.order_number, orderTitle: r.order_title, brandName: r.brand_name, factoryName: r.factory_name,
    reason: r.reason, stepTitle: r.step_title, updatedAt: r.updated_at,
  }));
}

/**
 * One case for the staff page: the shaped case plus the order's figures and
 * the money actions recorded since it opened.
 * → { dispute, order: { id, orderNumber, title, brandOrgId, factoryOrgId, brandName, factoryName, totalCents, currency },
 *     paymentActions: [{ kind, stepTitle, amountCents, currency, at }] }
 */
export async function adminDisputeCase(disputeId) {
  const d = unwrap(await supabase.from("order_disputes").select(DISPUTE_COLUMNS).eq("id", disputeId).single(), "read the dispute");
  const order = unwrap(await supabase.from("production_order_summary")
    .select("id, order_number, brand_org_id, factory_org_id, total_cents, currency, rfqs (title)")
    .eq("id", d.order_id).single(), "read the order");
  const orgs = unwrap(await supabase.from("orgs").select("id, name").in("id", [order.brand_org_id, order.factory_org_id]), "read the companies") ?? [];
  const names = Object.fromEntries(orgs.map((o) => [o.id, o.name]));
  const [events, proposals, actions] = await Promise.all([
    supabase.from("order_dispute_events")
      .select("id, dispute_id, kind, actor_org_id, body, data, created_at, documents!documents_dispute_event_id_fkey (id, org_id, bucket, storage_path, file_name, size_bytes)")
      .eq("dispute_id", disputeId).order("created_at"),
    supabase.from("order_dispute_proposals")
      .select("id, dispute_id, seq, by_org_id, to_org_id, outcome, details, amount_cents, due_on, status, response_note, responded_by_org_id, responded_at, created_at")
      .eq("dispute_id", disputeId).order("seq"),
    supabase.rpc("admin_dispute_payment_actions", { target_dispute: disputeId }),
  ]);
  return {
    dispute: shapeDispute(d, unwrap(events, "read the dispute") ?? [], unwrap(proposals, "read the dispute") ?? [], names),
    order: {
      id: order.id, orderNumber: order.order_number, title: order.rfqs?.title ?? order.order_number,
      brandOrgId: order.brand_org_id, factoryOrgId: order.factory_org_id,
      brandName: names[order.brand_org_id] ?? "", factoryName: names[order.factory_org_id] ?? "",
      totalCents: order.total_cents, currency: order.currency,
    },
    paymentActions: (unwrap(actions, "read the payments") ?? []).map((a) => ({
      kind: a.kind, stepTitle: a.step_title, amountCents: a.amount_cents, currency: a.currency, at: a.at,
    })),
  };
}

/** recipients: "both" | "brand" | "factory"; businessDays: 2 | 3 | 5 */
export async function adminRequestResponse({ disputeId, recipients, businessDays, body }) {
  return shown(await supabase.rpc("admin_dispute_request_response", {
    target_dispute: disputeId, recipients, business_days: businessDays, body,
  }), "send the request");
}

export async function adminRecordResolution({ disputeId, outcome, details, amount = null }) {
  return shown(await supabase.rpc("admin_record_dispute_resolution", {
    target_dispute: disputeId, outcome, details, amount_cents: cents(amount),
  }), "record the resolution");
}

export async function adminCompleteDispute({ disputeId, note }) {
  return shown(await supabase.rpc("admin_complete_dispute", { target_dispute: disputeId, note }), "confirm completion");
}

/** Re-read when a case changes (Realtime; the three tables are published). */
export function subscribeToDisputes(orderId, onChange) {
  const channel = supabase.channel(`disputes-${orderId ?? "all"}-${Math.random().toString(36).slice(2)}`);
  for (const table of ["order_disputes", "order_dispute_events", "order_dispute_proposals"]) {
    channel.on("postgres_changes", { event: "*", schema: "public", table, ...(table === "order_disputes" && orderId ? { filter: `order_id=eq.${orderId}` } : {}) }, onChange);
  }
  channel.subscribe();
  return () => supabase.removeChannel(channel);
}
