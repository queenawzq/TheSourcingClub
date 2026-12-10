/**
 * The verification History tab, live: admin_review_history()'s records in the
 * shape Queena's `VerificationDetail` draws, newest first:
 *   { id, title, when, at, actor, details: [line] }
 *
 * Uploads go with the submission that sent them; staff checks and staff
 * corrections made one after another by the same person on the same day are
 * one event, the way her design shows "Verification checks recorded".
 * Staff lines reuse the review page's own words (`changeWords`). A decision's
 * note is one line, kept exactly as it was sent (line breaks included).
 */
import { createElement } from "react";
import { changeWords } from "../../admin-prototype/CompanyOverride.jsx";
import { registrySourceLabel } from "../../shared/registration-number.mjs";

const CHECK_CHANGES = new Set(["registry_check", "certificate_check", "address_check", "scope_check", "licence_check"]);
const CHECK_KINDS = new Set(["photo_check", "check_reason", "file_review", "registry_auto"]);
const DETAIL_KINDS = new Set(["field_edit", "type_change"]);

const FILE_WORDS = {
  business_registration: ["Business registration", "Business registration"],
  certificate: ["Certificate", "Certificates"],
  authorisation: ["Authorisation", "Authorisations"],
  factory_photo: ["Factory photo", "Factory photos"],
  walkthrough: ["Factory walkthrough", "Factory walkthroughs"],
};
const PHOTO_WORDS = { own: "Own", found_elsewhere: "Found elsewhere", could_not_check: "Couldn't check" };
const FILE_REVIEW_WORDS = { verified: "Verified", rejected: "Rejected", pending: "Pending", unverified: "Not verified" };
// The review page's labels for each check (verification-score.mjs).
const REASON_WORDS = {
  license_read: "Licence", registry: "Official registry", trading_scope: "Factory or trader",
  address_owner: "Address", address_site: "Address", photos: "Photos", video: "Factory walkthrough", certificate: "Certificates",
};
const FIELD_WORDS = {
  number: "Registration number", legalName: "Legal name", documentDate: "Document date", address: "Address",
  companyName: "Company name", year: "Year founded", location: "Location", holder: "Certificate holder",
};
const REGISTRY_WORDS = {
  found: "Found", not_found: "Not found", could_not_check: "Couldn't check",
  mismatch: "Doesn't match", registered: "Registered",
};
const TYPE_WORDS = { brand: "Brand", factory: "Factory" };
const TIER_WORDS = { basic: "Basic", verified: "Verified", trusted: "Trusted" };
const DECISION_TITLES = {
  approved: "Profile approved",
  declined: "Profile declined",
  needs_information: "More information requested",
};

const withNote = (line, note) => (note ? `${line} · ${note}` : line);
const humanise = (key) => String(key ?? "").replace(/([a-z])([A-Z])/g, "$1 $2").replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());

/** "Dec 5, 2026 · 2:40 PM", in the reader's zone (an instant, never a date column). */
export function historyWhen(at, timeZone = undefined) {
  const date = new Date(at);
  if (Number.isNaN(date.getTime())) return "";
  const day = date.toLocaleDateString("en-US", { timeZone, month: "short", day: "numeric", year: "numeric" });
  const time = date.toLocaleTimeString("en-US", { timeZone, hour: "numeric", minute: "2-digit" });
  return `${day} · ${time}`;
}

const dayOf = (at, timeZone) => new Date(at).toLocaleDateString("en-CA", { timeZone });

function uploadLines(uploads) {
  const byKind = new Map();
  for (const upload of uploads) {
    const kind = upload.data?.documentKind;
    (byKind.get(kind) ?? byKind.set(kind, []).get(kind)).push(upload.data?.fileName);
  }
  return [...byKind].map(([kind, names]) => {
    const [one, many] = FILE_WORDS[kind] ?? [humanise(kind), humanise(kind)];
    return names.length === 1 ? `${one}: ${names[0]}` : `${many}: ${names.length} files`;
  });
}

function removalLines(removals) {
  const byKind = new Map();
  for (const removal of removals) {
    const kind = removal.data?.documentKind;
    (byKind.get(kind) ?? byKind.set(kind, []).get(kind)).push(removal.data?.fileName);
  }
  return [...byKind].map(([kind, names]) => {
    const [one, many] = FILE_WORDS[kind] ?? [humanise(kind), humanise(kind)];
    return `${names.length === 1 ? one : many}: ${names.join(", ")}`;
  });
}

/** The note as sent: one line of the list, its own line breaks kept (ai-review.css). */
const noteLine = (note) => (note ? createElement("span", { className: "admin-history-note" }, note) : null);

function lineFor(row) {
  const d = row.data ?? {};
  if (row.kind === "change") return changeWords({ kind: d.kind, details: d.details });
  if (row.kind === "photo_check") return withNote(`Photo check: ${PHOTO_WORDS[d.result] ?? humanise(d.result)}${d.fileName ? ` · ${d.fileName}` : ""}`, d.note);
  if (row.kind === "check_reason") return `${d.certificate || REASON_WORDS[d.check] || humanise(d.check)} · Reason: ${d.note}`;
  if (row.kind === "file_review") return withNote(`File review: ${d.fileName} · ${FILE_REVIEW_WORDS[d.status] ?? humanise(d.status)}`, d.note);
  if (row.kind === "registry_auto") {
    return `${registrySourceLabel(d.country ?? null, d.source)}: ${REGISTRY_WORDS[d.result] ?? "Recorded"}`;
  }
  if (row.kind === "field_edit") return `${FIELD_WORDS[d.field] ?? humanise(d.field)} corrected to ${d.to ?? ""}`.trim();
  if (row.kind === "type_change") return `Type changed to ${TYPE_WORDS[d.to] ?? humanise(d.to)}`;
  return "";
}

/** Which run a staff row belongs to: verification checks, or the company's details. */
function runOf(row) {
  if (row.kind === "change") return CHECK_CHANGES.has(row.data?.kind) ? "checks" : "details";
  if (CHECK_KINDS.has(row.kind)) return "checks";
  if (DETAIL_KINDS.has(row.kind)) return "details";
  return null;
}

/**
 * rows: admin_review_history()'s array (newest first).
 * companyName: named as the actor where the person was not recorded.
 */
export function historyEvents(rows, { companyName = "", timeZone = undefined } = {}) {
  const actorOf = (row) => {
    if (row.actorRole === "system") return "Automatic check";
    if (row.actorRole === "staff") return row.actorName ? `${row.actorName} · Administrator` : "Administrator";
    return `${row.actorName || companyName || "The company"} · Company`;
  };
  const ordered = [...(rows ?? [])].sort((a, b) => new Date(a.at) - new Date(b.at));
  const events = [];
  let uploads = [];
  let removals = [];
  let run = null;

  const event = (row, title, details = []) => ({
    id: row.id, title, at: row.at, when: historyWhen(row.at, timeZone), actor: actorOf(row), details: details.filter(Boolean),
  });
  const flushUploads = () => {
    if (!uploads.length) return;
    const last = uploads[uploads.length - 1];
    events.push({ ...event(last, "Files uploaded", uploadLines(uploads)), id: uploads[0].id });
    uploads = [];
  };
  const flushRemovals = () => {
    if (!removals.length) return;
    const last = removals[removals.length - 1];
    events.push({ ...event(last, "Files removed", removalLines(removals)), id: removals[0].id });
    removals = [];
  };

  for (const row of ordered) {
    const kind = runOf(row);
    if (kind) {
      if (run && run.kind === kind && actorOf(row) === run.actor && dayOf(row.at, timeZone) === run.day) {
        run.rows.push(row);
        Object.assign(run.event, { at: row.at, when: historyWhen(row.at, timeZone) });
        run.event.details.push(lineFor(row));
        continue;
      }
      flushUploads();
      flushRemovals();
      const title = kind === "checks" ? "Verification checks recorded" : "Company details updated";
      run = { kind, actor: actorOf(row), day: dayOf(row.at, timeZone), rows: [row], event: event(row, title, [lineFor(row)]) };
      events.push(run.event);
      continue;
    }
    run = null;
    if (row.kind === "upload") { flushRemovals(); uploads.push(row); continue; }
    if (row.kind === "removal") {
      if (removals.length && actorOf(row) !== actorOf(removals[0])) flushRemovals();
      removals.push(row);
      continue;
    }
    flushRemovals();
    if (row.kind === "submitted" || row.kind === "resubmitted") {
      events.push(event(row, row.kind === "submitted" ? "Profile submitted for review" : "Updated profile submitted", uploadLines(uploads)));
      uploads = [];
      continue;
    }
    flushUploads();
    if (row.kind === "terms") events.push(event(row, "Terms signed"));
    else if (row.kind === "decision") {
      const d = row.data ?? {};
      const title = d.state === "approved" && TIER_WORDS[d.tier] ? `Profile approved as ${TIER_WORDS[d.tier]}` : DECISION_TITLES[d.state] ?? "Review decided";
      events.push(event(row, title, [noteLine(d.note)]));
    }
  }
  flushUploads();
  flushRemovals();
  return events.reverse();
}
