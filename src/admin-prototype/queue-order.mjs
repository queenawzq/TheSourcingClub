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
 * Most blocking first: a reply staff are waiting on, then what the company
 * must still send or sign, then our own backlog.
 */
const REASON_ORDER = ["no_reply", "replied", "no_registration", "terms_unsigned", "not_reviewed"];

const dayWords = (value) => new Date(value).toLocaleDateString("en-US", { month: "short", day: "numeric" });

/**
 * Why a company is still waiting, from facts, never a guess. Each reason is
 * `{ key, label, tone }` in the status pill's tones. A row can have several.
 *
 * Facts read: `waiting.registrationExpected`, `waiting.hasRegistration`,
 * `waiting.termsSigned`, `waiting.reviewed` (staff have opened or decided it
 * before), `waiting.infoRequestedAt`, `waiting.repliedAt` (a resubmission or
 * a new document after the request). A row without `waiting` gets none.
 */
export function waitingReasons(profile) {
  const facts = profile?.waiting;
  if (!facts) return [];
  if (["Approved", "Declined"].includes(profile.status)) return [];
  const reasons = [];
  if (facts.registrationExpected !== false && facts.hasRegistration === false) {
    reasons.push({ key: "no_registration", label: "No business registration", tone: "warning" });
  }
  if (facts.termsSigned === false) {
    reasons.push({ key: "terms_unsigned", label: "Terms not signed", tone: "warning" });
  }
  if (profile.status === "Needs information" && facts.infoRequestedAt) {
    const asked = time(facts.infoRequestedAt);
    const replied = time(facts.repliedAt);
    reasons.push(replied != null && asked != null && replied > asked
      ? { key: "replied", label: `Replied ${dayWords(facts.repliedAt)}`, tone: "ready" }
      : { key: "no_reply", label: `No reply since ${dayWords(facts.infoRequestedAt)}`, tone: "warning" });
  } else if (profile.signupFinished !== false && facts.reviewed === false) {
    reasons.push({ key: "not_reviewed", label: "Not reviewed", tone: "neutral" });
  }
  return reasons.sort((a, b) => REASON_ORDER.indexOf(a.key) - REASON_ORDER.indexOf(b.key));
}

/**
 * The one pill a row shows: its most blocking reason, "+N" when there are
 * more, and every reason in the hover text. Null when there is none.
 */
export function waitingPill(profile) {
  const reasons = waitingReasons(profile);
  if (!reasons.length) return null;
  const [first, ...rest] = reasons;
  return {
    tone: first.tone,
    label: rest.length ? `${first.label} +${rest.length}` : first.label,
    title: reasons.map((reason) => reason.label).join(", "),
  };
}
