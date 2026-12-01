/**
 * The arithmetic of the staff verification score (Nov 12 design), shared by
 * the prototype's mock and the live review page. Pure functions only: no
 * data, so importing it never brings the mock profiles into the live app.
 *
 * Business registration 75 (licence, registry, address) + Company information 25 (factory or trader,
 * photos); the overall keeps the split from before the address moved (Nov 25). Certification
 * evidence is shown but not counted. A check not done yet scores 0 and says
 * so, so an unchecked registry never looks like a passed one.
 */
import { overallByShares, siteRecord, siteSummary, siteVerdict } from "../shared/verification-score.mjs";

export const GROUP_WEIGHTS = { business_registration: 75, company_information: 25 };

/**
 * How much a group counts: its own `weight` when it carries one (a brand's groups, Nov 13), else the
 * factory's split. 0 or none: shown, not counted.
 */
export const groupWeight = (group) => group?.weight ?? GROUP_WEIGHTS[group?.key] ?? 0;

/** The row's info tip: the group's own `tip` when it carries one (a brand's), else the factory's. */
export const groupTip = (group) => group?.tip ?? GROUP_TIPS[group?.key] ?? null;

export function scoreGroup(group) {
  if (!group?.checks?.length) return null;
  const counted = group.checks.filter((check) => check.weight);
  if (!counted.length) return group.checks[0]?.score ?? null;
  // Nothing in the group checked yet: "Not checked", not 0%.
  if (!counted.some((check) => check.score != null)) return null;
  const total = counted.reduce((sum, check) => sum + check.weight, 0);
  // `counts`: an unscored check that still counts as something ("Couldn't check" counts as Not found, never below it).
  return Math.round(counted.reduce((sum, check) => sum + (check.score ?? check.counts ?? 0) * check.weight, 0) / total);
}

export function scoreOverall(groups) {
  const byShares = overallByShares(groups, groupWeight, scoreGroup);
  if (byShares !== undefined) return byShares;
  let sum = 0;
  let weight = 0;
  let scored = false;
  for (const group of groups) {
    const w = groupWeight(group);
    if (!w) continue;
    if ((group.checks ?? []).some((check) => check.weight && check.score != null)) scored = true;
    sum += (scoreGroup(group) ?? 0) * w;
    weight += w;
  }
  // Nothing counted has been checked yet: "Not checked", never a 0% that reads as a failure.
  return weight && scored ? Math.round(sum / weight) : null;
}

/**
 * The lowest counted check that has been done: the overall line names it. A check not done yet is a to-do, not evidence,
 * and a check at 75 or above is never named the weakest: a full match is not a weakness (fix round, Nov 24).
 */
export function weakestCheck(groups) {
  return groups
    .filter((group) => groupWeight(group))
    .flatMap((group) => group.checks.filter((check) => check.weight && check.score != null && check.score < 75).map((check) => ({ ...check, group: group.label })))
    .sort((a, b) => (a.score ?? 0) - (b.score ?? 0))[0];
}

/** Fit tiers from TSC_DESIGN_SYSTEM.md, plus "tradeoff" for a low score. */
export function tierFor(score) {
  if (score == null) return "none";
  if (score >= 90) return "strong";
  if (score >= 75) return "good";
  if (score >= 60) return "potential";
  return "low";
}

/** A counted check in the red (under 60), with its number kept: the standing is at most "Needs a look". */
export function redCheck(groups) {
  return (groups ?? []).filter((group) => groupWeight(group))
    .flatMap((group) => group.checks ?? []).find((check) => check.weight && check.score != null && check.score < 60) ?? null;
}

export function standingFor(score, groups = null) {
  if (score == null) return { word: "Not checked", tone: "none" };
  if (score >= 85 && !redCheck(groups)) return { word: "Checks passed", tone: "strong" };
  if (score >= 60) return { word: "Needs review", tone: "potential" };
  return { word: "Issue identified", tone: "low" };
}

/* ------------------------------------------------------------ photos */

const PHOTO_POINTS = { own: 100, unchecked: 50, could_not: 50, elsewhere: 0 };
const FLAG_POINTS = { stock: 10, office: 40, tsc: 0 };

export function photoCaption(photo) {
  if (photo.flag === "stock") return "Stock photo";
  if (photo.flag === "office") return "Office, not a factory";
  if (photo.flag === "tsc") return `On ${photo.others} other TSC companies`;
  if (photo.result === "elsewhere") return photo.where ? `On ${photo.where}` : "Found elsewhere";
  if (photo.result === "unchecked") return "Not checked";
  if (photo.result === "could_not") return "Couldn't check";
  return null; // their own: no caption, only a mark
}

/** The Photos check, from the tiles: what staff record on a tile moves it. */
export function photoCheck(photos) {
  const n = photos.length;
  const points = photos.map((photo) => (photo.flag ? FLAG_POINTS[photo.flag] : PHOTO_POINTS[photo.result]));
  const score = n ? Math.round(points.reduce((sum, value) => sum + value, 0) / n) : null;
  const count = (test) => photos.filter(test).length;
  const own = count((photo) => photo.result === "own" && !photo.flag);
  const elsewhere = count((photo) => photo.flag === "tsc" || (!photo.flag && photo.result === "elsewhere"));
  const stock = count((photo) => photo.flag === "stock");
  const office = count((photo) => photo.flag === "office");
  const open = count((photo) => !photo.flag && (photo.result === "unchecked" || photo.result === "could_not"));
  let verdict;
  if (own === n) verdict = `All ${n} are their own`;
  else if (own === 0 && open === 0) verdict = `None of the ${n} is their own`;
  else {
    const parts = [`${own} of ${n} their own`];
    if (elsewhere) parts.push(`${elsewhere} found elsewhere`);
    if (stock) parts.push(`${stock} stock`);
    if (office) parts.push(`${office} office`);
    if (open) parts.push(`${open} not checked yet`);
    verdict = parts.join(", ");
  }
  return { score, verdict };
}

/* ---------------------------------------------------- staff records */

export const RECORD_RESULTS = {
  registry: [
    { key: "found", label: "Found" },
    { key: "not_found", label: "Not found" },
    { key: "could_not_check", label: "Couldn't check" },
  ],
  certificate: [
    { key: "found", label: "Found" },
    { key: "expired", label: "Expired" },
    { key: "not_found", label: "Not found" },
    { key: "could_not_check", label: "Couldn't check" },
  ],
};

/** What a staff record does to a registry or certificate check. */
export function recordedCheck(check, record) {
  // The one form (Nov 24): worded and scored as the live page words a saved record.
  if (record.site != null) {
    const isCert = check.kind === "certificate";
    const profile = check.registry.form?.profile ?? {};
    const saved = siteRecord({ outcome: record.result, site: record.site, ...record.seen, note: record.note, reference: record.link, proof: record.proof }, isCert ? null : profile);
    const scores = isCert ? { found: 92, nameDiffers: 92, expired: 15, notFound: 5 } : { found: 90, nameDiffers: 60, notFound: 5 };
    const words = siteVerdict(saved, scores);
    return {
      ...check, counts: undefined, score: words.score, verdict: words.verdict, blocks: null,
      registry: { ...check.registry, ...saved, ...(isCert ? { holder: record.seen?.holder ?? "" } : {}), source: saved.site, by: "You, just now", for: null, summary: siteSummary(saved, "You, just now"), form: check.registry.form },
    };
  }
  const { result, reference, name, reason } = record;
  const source = check.registry.source;
  const outcome = check.kind === "certificate"
    ? {
      found: { score: 92, verdict: "Found on the issuer's list" },
      expired: { score: 15, verdict: "Expired on the issuer's list" },
      not_found: { score: 5, verdict: "Not on the issuer's list" },
      could_not_check: { score: null, verdict: "Couldn't check the issuer's list" },
    }[result]
    : {
      found: { score: 90, verdict: `Found on ${source}, name and number match` },
      name_differs: { score: 60, verdict: `Found on ${source}, name differs` },
      not_found: { score: 5, verdict: `Not found on ${source}` },
      could_not_check: { score: null, counts: 5, verdict: `Couldn't check ${source}` },
    }[result];
  const next = { ...check, counts: undefined, ...outcome, registry: { ...check.registry, result, reference, name, by: "You, just now", for: null } };
  return reason ? withReason(next, reason) : next;
}

/**
 * A staff reason is on record, and lifts a low check to 60 ("needs a look"),
 * as a reason lifts Low to Medium on today's page. A check with no evidence
 * yet (no score) stays unscored: a reason is not a check.
 */
export function withReason(check, text) {
  const lifted = check.score != null && check.score < 60 ? 60 : check.score;
  return { ...check, score: lifted, reason: { text, by: "You, just now" } };
}

export const GROUP_TIPS = {
  business_registration: "The licence, the official registry and the address: is this a registered company, and is the address its own? Counts for 75% of the score.",
  company_information: "Factory or trader, and whether the photos are its own. Counts for 25% of the score.",
  certification: "Whether each certificate is real and current. Not part of the score.",
};

/** The Photos check is worked out from the tiles, so the mock and a staff record agree. */
export function withPhotoCheck(group) {
  if (group.evidence?.kind !== "photos") return group;
  const derived = photoCheck(group.evidence.photos);
  return { ...group, checks: group.checks.map((check) => (check.key === "photos" ? { ...check, ...derived, reason: check.reason } : check)) };
}

/* AI suggestions inside the section they refer to. */
const AI_CERTIFICATE = /certif|gots|oeko|bsci|sedex|wrap|iso ?\d|\bgrs\b/i;
// What a reviewer checks in Company information whatever other words a finding uses (the profile's
// details, factory or trader, the photos), before the registration words below.
const AI_COMPANY = /legal name|company name|trading name|brand name|company details|core details|profile (details|fields)|details (are |left )?(blank|empty|missing|incomplete)|factory or trader|trader|manufactur|trading company|photo|walkthrough|image|video|evidence|logo|product/i;
const AI_REGISTRATION = /registration|licen[cs]e|registry|registered|incorporat|company number/i;
const AI_SECTION_KEYS = new Set(["business_registration", "company_information", "certification", "brand_evidence"]);
const AI_BRAND_EVIDENCE = /photo|walkthrough|image|video|logo|product|brand evidence|brand direction/i;
/**
 * The section window a finding belongs in. The model names it; the words decide only for a finding stored
 * without one. `keys`: the sections this page has (a brand has Brand evidence, a factory Certification).
 */
export function aiGroupKey(finding, keys = null) {
  const has = (key) => !keys || keys.has(key);
  const section = finding?.section;
  if (AI_SECTION_KEYS.has(section) && has(section)) return section;
  if (section === "brand_evidence") return "company_information";
  const text = `${finding?.topic ?? ""} ${finding?.observation ?? ""}`;
  if (AI_CERTIFICATE.test(text) && has("certification")) return "certification";
  if (keys?.has("brand_evidence") && AI_BRAND_EVIDENCE.test(text)) return "brand_evidence";
  if (AI_COMPANY.test(text)) return "company_information";
  if (AI_REGISTRATION.test(text)) return "business_registration";
  return "company_information";
}

