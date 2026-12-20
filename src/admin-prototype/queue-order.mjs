// The verification queue's order and the reasons a company is still in it.
// Shared by the prototype (mock rows) and the live adapter, so both draw the
// same words from the same facts.

/** What happened last that needs staff, as the row says it. */
export const ACTIVITY_WORDS = {
  signed_up: "Signed up",
  submitted: "Submitted",
  resubmitted: "Resubmitted",
  document: "New document",
};

export const SORT_OPTIONS = [
  { key: "latest", label: "Latest activity" },
  { key: "oldest", label: "Oldest first" },
  { key: "az", label: "A–Z" },
];

const time = (value) => {
  const ms = value == null ? NaN : new Date(value).getTime();
  return Number.isFinite(ms) ? ms : null;
};

/** A copy of `profiles` in the chosen order. Rows with no time go last. */
export function sortProfiles(profiles, mode = "latest") {
  const rows = [...profiles];
  if (mode === "az") {
    return rows.sort((a, b) => String(a.name ?? "").localeCompare(String(b.name ?? ""), undefined, { sensitivity: "base" }));
  }
  const sign = mode === "oldest" ? 1 : -1;
  return rows.sort((a, b) => {
    const ta = time(a.activityAt);
    const tb = time(b.activityAt);
    if (ta == null && tb == null) return String(a.name ?? "").localeCompare(String(b.name ?? ""));
    if (ta == null) return 1;
    if (tb == null) return -1;
    return sign * (ta - tb);
  });
}

/**
 * Most blocking first, and only what the row doesn't already say: a reply
 * staff are waiting on, then a missing registration, then the terms.
 */
const REASON_ORDER = ["no_reply", "replied", "no_registration", "terms_unsigned"];

/** "Dec 12", with the year when it is not this year: "Dec 12, 2025". */
export function dayWords(value, now = new Date()) {
  const date = new Date(value);
  const options = { month: "short", day: "numeric" };
  if (date.getFullYear() !== now.getFullYear()) options.year = "numeric";
  return date.toLocaleDateString("en-US", options);
}

/**
 * A registration is required of factories and trading companies, and optional
 * for brands (src/shared/brand-verification.mjs), so a brand never reads "No
 * business registration". Decided here, by the row's type, for the prototype
 * and the live console alike.
 */
export const registrationExpected = (profile) => profile?.entityType !== "Brand";

/**
 * Why a company is still waiting, from facts, never a guess. Each reason is
 * `{ key, label, tone }` in the status pill's tones. A row can have several.
 *
 * Facts read: the row's `entityType`, `waiting.hasRegistration`,
 * `waiting.termsSigned`, `waiting.infoRequestedAt`, `waiting.repliedAt` (a resubmission or
 * a new document after the request). A row without `waiting` gets none.
 */
export function waitingReasons(profile) {
  const facts = profile?.waiting;
  if (!facts) return [];
  if (["Approved", "Declined"].includes(profile.status)) return [];
  const reasons = [];
  if (registrationExpected(profile) && facts.hasRegistration === false) {
    reasons.push({ key: "no_registration", label: "No business registration", tone: "warning" });
  }
  if (facts.termsSigned === false) {
    reasons.push({ key: "terms_unsigned", label: "Terms not signed", tone: "warning" });
  }
  if (profile.status === "Needs information" && facts.infoRequestedAt) {
    const asked = time(facts.infoRequestedAt);
    const replied = time(facts.repliedAt);
    reasons.push(replied != null && asked != null && replied > asked
      ? { key: "replied", label: `Replied ${dayWords(facts.repliedAt)}`, tone: "info" }
      : { key: "no_reply", label: `No reply since ${dayWords(facts.infoRequestedAt)}`, tone: "warning" });
  }
  return reasons.sort((a, b) => REASON_ORDER.indexOf(a.key) - REASON_ORDER.indexOf(b.key));
}

/**
 * The one pill a row shows: its most blocking reason. Staff open Review for
 * the rest, which lists everything. Null when there is none.
 */
export function waitingPill(profile) {
  const [first] = waitingReasons(profile);
  return first ?? null;
}
