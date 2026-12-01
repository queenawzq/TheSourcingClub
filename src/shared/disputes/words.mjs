/**
 * Order disputes: every word the case shows, from Queena's dispute preview
 * (origin/codex/dispute-solution-flow, dispute-preview-state.mjs and
 * dispute-design-preview.jsx), word for word, except that "TSC" reads
 * "The Sourcing Club" in every dispute line (Youssef, Nov 29). Shared by the live screens and
 * the domain module, so a status or a timeline title is written once.
 *
 * Amounts are always "$1,701.00" and dates "Dec 10, 2026" (one format
 * everywhere in a case). A `date` column is a day, never an instant: read it
 * with dateFrom() (src/lib/dates.js rule), here via dayText().
 */

export const DISPUTE_REASONS = [
  "Quality or workmanship", "Delivery delay", "Items missing or incorrect",
  "Payment or release issue", "Requirements or scope changed", "Communication breakdown", "Other",
];
export const DISPUTE_DESIRED = [
  "Rework or replacement", "Revised delivery date", "Partial refund", "Full refund",
  "Payment review", "Help reaching an agreement", "Other",
];
export const SOLUTION_OUTCOMES = [
  "Rework or replacement", "Revised delivery date", "Partial refund", "Full refund",
  "Payment release", "Cancel order by agreement", "Other",
];
export const RESOLUTION_OUTCOMES = [
  "Rework or replacement", "Revised delivery date", "Partial refund agreed", "Full refund agreed",
  "Release payment agreed", "Cancel order by agreement", "No action required",
];
export const REPLY_WITHIN = [["2 business days", 2], ["3 business days", 3], ["5 business days", 5]];

export const STATUS_WORDS = {
  awaiting_response: "Awaiting response",
  awaiting_solution_response: "Awaiting solution response",
  ready_for_review: "Ready for The Sourcing Club review",
  awaiting_completion: "Awaiting completion",
  resolved: "Resolved",
};
export const statusWord = (status) => STATUS_WORDS[status] ?? status;
/** Her queue tones: success for Resolved, info for Ready for The Sourcing Club review, else warning. */
export const statusTone = (status) => (status === "resolved" ? "success" : status === "ready_for_review" ? "info" : "warning");

/** "$1,701.00" from minor units (USD only today). */
export function moneyText(cents, currency = "USD") {
  if (cents === null || cents === undefined || cents === "") return "";
  return new Intl.NumberFormat("en-US", { style: "currency", currency: currency || "USD" }).format(Number(cents) / 100);
}

/** "Dec 10, 2026" from a `date` column ("2026-12-10"), read as the day it is. */
export function dayText(day) {
  if (!day) return "";
  const [y, m, d] = String(day).slice(0, 10).split("-").map(Number);
  return new Date(y, m - 1, d).toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" });
}

/** "Dec 10, 2026, 3:04 PM" for an instant (timeline, queue's Last update). */
export function momentText(at) {
  if (!at) return "";
  return new Date(at).toLocaleString("en-US", { month: "short", day: "numeric", year: "numeric", hour: "numeric", minute: "2-digit" });
}

/** "Enter an amount…" etc. stay the server's own sentences (her words). */

/**
 * A timeline entry, as her preview words it.
 * `names` maps org id → company name; a null actor is staff ("The Sourcing Club").
 * `proposals` maps proposal id → proposal (for "X accepted Y's solution").
 */
export function eventTitle(event, { names, proposals }) {
  const who = event.actor_org_id ? names[event.actor_org_id] ?? "" : "The Sourcing Club";
  const proposal = event.data?.proposal_id ? proposals[event.data.proposal_id] : null;
  const proposer = proposal ? names[proposal.by_org_id] ?? "" : "";
  switch (event.kind) {
    case "opened": return `Dispute submitted by ${who}`;
    case "response": return `${who} responded`;
    case "request": return "The Sourcing Club requested a response";
    case "proposal": return `${who} proposed a solution`;
    case "counter": return `${who} sent a counterproposal`;
    case "accepted": return `${who} accepted ${proposer}’s solution`;
    case "declined": return `${who} declined ${proposer}’s solution`;
    case "resolution": return "The Sourcing Club recorded the resolution";
    case "completed": return "The Sourcing Club confirmed completion";
    default: return "";
  }
}

export function eventDetail(event, { names, proposals, currency = "USD" }) {
  const data = event.data ?? {};
  switch (event.kind) {
    case "opened": return `${data.reason ?? ""} · ${data.step ?? ""}`;
    case "request": {
      const recipients = (data.recipients ?? []).map((id) => names[id] ?? "").join(" and ");
      return `${recipients} · Reply by ${dayText(data.due_on)}: ${event.body ?? ""}`;
    }
    case "proposal":
    case "counter":
      return `${data.outcome}: ${event.body ?? ""}${data.amount_cents ? ` · Amount: ${moneyText(data.amount_cents, currency)}` : ""}${data.due_on ? ` · Complete by ${dayText(data.due_on)}` : ""}`;
    case "accepted": return `${data.outcome} · Both parties agreed; completion still needs to be confirmed.`;
    case "resolution": return `${data.outcome}: ${event.body ?? ""}`;
    default: return event.body ?? "";
  }
}

/** Status line under a proposal that is no longer pending (G18; new strings). */
export function proposalStatusLine(proposal, names) {
  if (proposal.status === "declined") return `Declined by ${names[proposal.respondedByOrgId ?? proposal.responded_by_org_id] ?? ""}.`;
  if (proposal.status === "closed_by_tsc") return "Closed by The Sourcing Club.";
  return "";
}

/** Payment handling rows (staff case page; new labels). */
export const PAYMENT_ACTION_WORDS = {
  refund_recorded: "Refund recorded",
  released: "Released",
  order_cancelled: "Order cancelled",
};

/** The new error lines (G15): a response and resolution details may be any length, not empty. */
export const RESPONSE_REQUIRED = "Write your response.";
export const DETAILS_REQUIRED = "Add the resolution details.";
export const NEED_REQUEST = "Describe what you need.";

/** Order page (G13, from the call). */
export const ON_HOLD = "On hold";
export const DISPUTE_IN_PROGRESS = "Dispute in progress";
