import { createClient } from "@supabase/supabase-js";
import { supabaseServerEnv } from "./_supabase-env.js";
// Vercel compiles api/*.js as CommonJS; import the ESM template lazily.
const loadTemplates = () => import("../src/shared/review-email-templates.mjs");

const jsonBody = (request) =>
  typeof request.body === "string" ? JSON.parse(request.body) : request.body ?? {};

const soft = (error) => ({ message: "", error });

// The duplicate check names other customers. They are not this company's
// submission, so neither the model nor the applicant's note gets them.
const DUPLICATE_DETAIL = "Shares a legal name or website domain with at least one other company on the platform.";

const SECTIONS = {
  factory: { details: "Factory details", context: "Factory context", verify: "Verification", evidence: "Factory walkthrough or Factory context" },
  trading: { details: "Company details", context: "Company context", verify: "Verification", evidence: "Company context" },
  brand: { details: "Brand basics", context: "Brand context", verify: "Trust", evidence: "Brand context" },
};
// The same section names for a Chinese draft (a translation, for Queena to check).
const SECTIONS_ZH = {
  factory: { details: "工厂详情", context: "工厂背景", verify: "验证", evidence: "工厂介绍视频或工厂背景" },
  trading: { details: "公司详情", context: "公司背景", verify: "验证", evidence: "公司背景" },
  brand: { details: "品牌基本信息", context: "品牌背景", verify: "信任", evidence: "品牌背景" },
};
// The profile fields a "Not filled in" check can name, for a Chinese draft; any other name stays as it is.
const FIELDS_ZH = {
  website: "网站", "legal name": "法定名称", MOQ: "起订量", intro: "简介", introduction: "简介", location: "所在地",
  "year founded": "成立年份", "team size": "团队规模", "lead time": "交货周期", "business email": "企业邮箱",
  "business type": "业务类型", country: "国家或地区", headquarters: "总部所在地", "order size": "订单规模",
};
const kindOf = (entityType) => (/brand/i.test(entityType) ? "brand" : /trading/i.test(entityType) ? "trading" : "factory");

const missingFields = (gap) =>
  String(gap?.detail ?? "").match(/Not filled in: ([^.]+)\./)?.[1].split(", ") ?? [];

/**
 * What a company under review can actually do about an open check. It sees only
 * its onboarding steps until staff decide (src/app/main.jsx): no Settings, so no
 * team and no invitations, and it cannot change a sign-in address. So each check
 * becomes the one thing it can do there, named by the section it does it in, or
 * null when it can do nothing. A company that reads Chinese gets the same item
 * in Chinese (`language` "zh"), so its draft is in one language.
 */
export function requestItem(gap, entityType, alsoMissing = [], language = "en") {
  const zh = language === "zh";
  const t = (en, cn) => (zh ? cn : en);
  const place = (zh ? SECTIONS_ZH : SECTIONS)[kindOf(entityType)];
  const { label, result, detail } = gap;
  // Nov 12 review page: its weak sub-checks arrive as { label: check, result: verdict, detail: group }.
  const scoreItem = scoreCheckItem(gap, place, t);
  if (scoreItem !== undefined) return scoreItem;
  switch (label) {
    case "Business registration":
      if (result === "Missing") return t(`Upload your business registration certificate (${place.verify}).`, `请上传你的商业登记证书（${place.verify}）。`);
      if (result === "Rejected") return t(`Upload a new business registration certificate: the last one was not accepted (${place.verify}).`, `请上传新的商业登记证书：上次提交的未被接受（${place.verify}）。`);
      if (/empty|0 bytes/i.test(detail)) return t(`Upload your business registration certificate again: the file we received is empty (${place.verify}).`, `请重新上传你的商业登记证书：我们收到的文件是空的（${place.verify}）。`);
      return null; // On file, waiting for staff.
    case "Company details": {
      const missing = missingFields(gap);
      // These fields span sections, and the review card marks each "Not added yet".
      return missing.length
        ? t(`Fill in your ${missing.join(", ")}: your profile marks ${missing.length > 1 ? "each one" : "it"} "Not added yet".`,
          `请填写你的${missing.map((field) => FIELDS_ZH[field] ?? field).join("、")}：你的资料中将${missing.length > 1 ? "每一项" : "该项"}标为“尚未添加”。`)
        : null;
    }
    // "Terms accepted" is not asked any more: approval does not wait for the terms.
    case "Contact domain":
      // Only the missing website is theirs to fix: member addresses are not.
      return /no website/i.test(detail) ? t(`Add your company website (${place.details}).`, `请添加你公司的网站（${place.details}）。`) : null;
    case "Duplicate company signal": {
      // Asking someone to check a field they are also told to fill in reads as a mistake.
      const toCheck = [["legal name", "legal company name", "公司法定名称"], ["website", "website", "网站"]]
        .filter(([field]) => !alsoMissing.includes(field))
        .map(([, words, cn]) => t(words, cn));
      return toCheck.length
        ? t(`Check that your ${toCheck.join(" and ")} ${toCheck.length > 1 ? "are" : "is"} correct (${place.details}).`, `请确认你的${toCheck.join("和")}是否正确（${place.details}）。`)
        : null;
    }
    case "Certification evidence": {
      const [, claimed, backed] = String(detail ?? "").match(/(\d+) claimed, (\d+) with a document/) ?? [];
      return Number(claimed) > Number(backed) ? t(`Upload the certificate for each certification you listed (${place.verify}).`, `请为你列出的每项认证上传证书（${place.verify}）。`) : null;
    }
    case "Production evidence":
    case "Brand evidence":
      return t(`Add images or a video showing your own ${label === "Brand evidence" ? "products" : "facility and products"} (${place.evidence}).`,
        `请添加展示你自己${label === "Brand evidence" ? "产品" : "工厂和产品"}的图片或视频（${place.evidence}）。`);
    default:
      return null;
  }
}

/**
 * A weak sub-check from the verification score card: the one thing the company
 * can do about it from its onboarding steps, null when it can do nothing (the
 * registry is staff's to check), or undefined when the gap is not one of these.
 */
function scoreCheckItem({ label, result, detail }, place, t) {
  const verdict = String(result ?? "");
  if (detail === "Business registration") {
    if (label === "Official registry") return null;
    // A brand's registration is optional (Nov 13): never asked for as if required.
    if (/optional/i.test(verdict)) return null;
    if (/not uploaded|no (licen[cs]e|document|file|registration)\b.*uploaded|can't be read|unreadable|sample|copy|cut short|not read/i.test(verdict)) {
      return t(`Upload a clear scan or photo of your original business registration certificate (${place.verify}).`, `请上传你的商业登记证书原件的清晰扫描件或照片（${place.verify}）。`);
    }
    return null;
  }
  if (detail === "Company information") {
    if (label === "Photos") return t(`Add photos of your own facility and products, taken by you (${place.evidence}).`, `请添加由你自己拍摄的工厂和产品照片（${place.evidence}）。`);
    if (label === "Address" && /district only|not checked|not found|home|office/i.test(verdict)) {
      return t(`Add your factory's full street address, with building number and postcode (${place.details}).`, `请填写你工厂的完整街道地址，包括门牌号和邮政编码（${place.details}）。`);
    }
    return null;
  }
  if (detail === "Certification evidence") {
    if (/expired/i.test(verdict)) return t(`Upload the current certificate for ${label}: the one we have has expired (${place.verify}).`, `请上传${label}的最新证书：我们现有的已过期（${place.verify}）。`);
    if (/not found|not on/i.test(verdict)) return t(`Upload the certificate for ${label} as issued, with its number (${place.verify}).`, `请上传${label}的原始签发证书，并注明证书编号（${place.verify}）。`);
    return null;
  }
  return undefined;
}

/**
 * The list for all the open checks. Checks overlap: a missing website is both a
 * gap in Company details and the reason Contact domain could not compare, and
 * the two read as two requests for one thing. Company details names it, so
 * Contact domain adds nothing, and is not "not asked" either: it is asked.
 */
export function requestItems(gaps, entityType, language = "en") {
  const missing = missingFields(gaps.find((gap) => gap.label === "Company details"));
  const items = [];
  const notAsked = [];
  for (const gap of gaps) {
    if (gap.label === "Contact domain" && missing.includes("website")) continue;
    // The terms are no longer asked for, and nothing is said about them either.
    if (gap.label === "Terms accepted") continue;
    const item = requestItem(gap, entityType, missing, language);
    if (item) items.push(item);
    else if (gap.label !== "Duplicate company signal") notAsked.push(gap.label);
  }
  return { items: [...new Set(items)].slice(0, 6), notAsked };
}

/**
 * The company the note is for, read as the caller. The database refuses
 * anyone who is not staff (42501) before it looks the company up, and says
 * when there is no such company (P0002), so this is the access check as well
 * as the read. A draft was written for any id at all, a made-up one included.
 */
async function companyFor(authorization, orgId) {
  const { supabaseUrl, anonKey } = supabaseServerEnv();
  if (!supabaseUrl || !anonKey) return { status: 503, error: "review help is not set up on this site" };
  if (!/^Bearer\s+\S/.test(String(authorization ?? ""))) return { status: 401, error: "sign in is required" };
  if (!orgId) return { status: 400, error: "say which company the note is for" };
  const caller = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: authorization } },
  });
  const { data, error } = await caller.rpc("admin_review_assist_input", { target_org: orgId });
  if (error && /^PGRST30/.test(error.code ?? "")) return { status: 401, error: "your sign-in has expired: sign in again" };
  if (error?.code === "42501") return { status: 403, error: "platform staff access is required" };
  if (error?.code === "P0002" || error?.code === "22P02") return { status: 404, error: "that company was not found" };
  if (error || !data) return { status: 500, error: "that company could not be read" };
  return { company: data.company ?? {}, caller };
}

/**
 * The request the company has not answered yet, from admin_review_history()
 * (newest first): the latest decision, when it asked for more information and
 * the company has not sent its profile back since. `{ request: null }` when
 * there is none; `{ failed: true }` when the history could not be read.
 */
export function openRequest(history) {
  if (!Array.isArray(history)) return { request: null };
  const latest = history.find((event) => event?.kind === "decision");
  if (latest?.data?.state !== "needs_information") return { request: null };
  const askedAt = Date.parse(latest.at);
  const answered = history.some((event) => ["submitted", "resubmitted"].includes(event?.kind) && Date.parse(event.at) > askedAt);
  return { request: answered ? null : { at: latest.at, note: String(latest.data?.note ?? "") } };
}

const CHINESE = /[\u3400-\u9fff]/;

// A note without a list is a letter. Only its asks are reused: a salutation, a
// closing, a signature or the request template's own lines would otherwise be
// sent back to the company as things to do.
const ASK = /\b(?:please|kindly|could you|can you|would you|we (?:still )?need|we(?:'d| would) (?:need|like)|we(?:'re| are) (?:still )?missing|make sure|ensure)\b|^(?:upload|re-?upload|add|send|provide|share|fill in|fill out|update|attach|confirm|check|correct|include|complete|submit|resubmit|give|tell us|let us have)\b|请|麻烦|需要|务必/i;
const NOT_ASK = [
  /^(?:dear|hi|hello|hey|good (?:morning|afternoon|evening))\b/i, // salutations
  /(?:您好|你好|早上好|下午好)[，,!！]?$/, // 王总您好，
  /\b(?:look forward|thank|thanks|regards|sincerely|cheers|best wishes|let us know if|feel free|don't hesitate|do not hesitate|hearing from you)\b/i,
  /^(?:谢谢|感谢|此致|敬礼|祝好|期待)/,
  /如有(?:任何)?(?:问题|疑问)|随时(?:与我们)?联系|随时告知|如需(?:帮助|协助)|欢迎(?:随时)?(?:联系|咨询)|有任何问题/, // 如有问题请随时联系我们
  /:\s*$|：\s*$/, // a list's own lead-in ("please make these updates in your profile:")
];
const sentencesOf = (line) => line.match(/[^.!?。！？]+(?:[.!?。！？]+|$)/g)?.map((part) => part.trim()).filter(Boolean) ?? [];
const isAsk = (sentence) => ASK.test(sentence) && !NOT_ASK.some((pattern) => pattern.test(sentence));
/** True for a line that is never a thing to do: a greeting, a pleasantry, a sign-off, a bare name. */
export const isPleasantry = (line) => {
  const text = String(line ?? "").trim();
  return !text || NOT_ASK.some((pattern) => pattern.test(text))
    || (!ASK.test(text) && /^[\p{Lu}][\p{L}.'-]*(?:\s+[\p{Lu}][\p{L}.'-]*){0,3}$/u.test(text)); // "Youssef", "John Smith", "TSC Operations"
};

/**
 * What the earlier note asked for, as list items in the draft's language: its
 * own list when it has one (every draft this route writes has), otherwise the
 * sentences that ask for something, one item per line. Greetings, closings,
 * names and the template's own sentences are left out. Only the words staff
 * sent this company are reused; nothing is made up.
 */
export function earlierItems(note, language = "en", { parseReviewNote, splitDraftGreeting }) {
  const blocks = parseReviewNote(splitDraftGreeting(note).rest);
  const lastList = blocks.at(-1)?.type === "list" ? blocks.at(-1) : null;
  const listed = blocks.filter((block) => block.type === "list")
    // A signature typed as a dash line at the end ("— youssef", "- John, TSC") is a name, not a thing to do.
    .flatMap((block) => (block === lastList && looksLikeSignature(block.items.at(-1)) ? block.items.slice(0, -1) : block.items))
    .filter((item) => !isPleasantry(item));
  const written = listed.length ? listed : blocks
    .filter((block) => block.type === "paragraph")
    .flatMap((block) => block.lines)
    .map((line) => sentencesOf(line).filter(isAsk).join(" "))
    .filter(Boolean);
  // One language per draft: only what was written in this draft's language.
  return written.filter((item) => CHINESE.test(item) === (language === "zh")).slice(0, 8);
}

// Up to four short words, nothing asked and no document or field named: "youssef", "John, TSC".
const NAMED_THING = /licen[cs]e|registration|certif|photo|image|video|website|address|MOQ|capacity|证|照|网站|地址|产能/i;
const looksLikeSignature = (item) => {
  const text = String(item ?? "").trim();
  return text.split(/[\s,]+/).filter(Boolean).length <= 4 && !ASK.test(text) && !NAMED_THING.test(text) && !/\d/.test(text);
};

// What an item is about, so a check already asked for in the earlier note's
// own words is not asked again in ours. Registration first: "registration
// certificate" is not a certification.
const REGISTRATION = /registration|licen[cs]e|登记|执照/i;
const TOPICS = [
  /certif|证书|认证/i,
  /photo|image|video|walkthrough|照片|图片|视频/i,
  /website|网站/i,
  /address|地址/i,
];
const withoutRegistration = (text) => String(text ?? "")
  .replace(/(?:business )?registration certificate|certificate of (?:commercial )?registration|登记证书/gi, "");

/** True when the earlier note already asks about what this item asks for. */
export function askedBefore(item, note) {
  if (REGISTRATION.test(item)) return REGISTRATION.test(note);
  const fields = String(item).match(/^Fill in your (.+?): /)?.[1].split(", ");
  if (fields) return fields.every((field) => new RegExp(`\\b${field.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\b`, "i").test(note));
  const topic = TOPICS.find((pattern) => pattern.test(item));
  return Boolean(topic && topic.test(withoutRegistration(note)));
}

// Countries with one time zone, where a company's day is known from its country.
// A country with several (US, Canada, Brazil, Mexico, Indonesia, Australia…) is
// not listed: the reviewer's own zone is used, the one the History tab shows.
const COUNTRY_ZONES = {
  CN: "Asia/Shanghai", HK: "Asia/Hong_Kong", MO: "Asia/Macau", TW: "Asia/Taipei", VN: "Asia/Ho_Chi_Minh",
  TH: "Asia/Bangkok", KH: "Asia/Phnom_Penh", MM: "Asia/Yangon", BD: "Asia/Dhaka", IN: "Asia/Kolkata",
  PK: "Asia/Karachi", LK: "Asia/Colombo", NP: "Asia/Kathmandu", MY: "Asia/Kuala_Lumpur", SG: "Asia/Singapore",
  PH: "Asia/Manila", KR: "Asia/Seoul", JP: "Asia/Tokyo", TR: "Europe/Istanbul", IT: "Europe/Rome",
  FR: "Europe/Paris", DE: "Europe/Berlin", NL: "Europe/Amsterdam", BE: "Europe/Brussels", GB: "Europe/London",
  IE: "Europe/Dublin", PL: "Europe/Warsaw", RO: "Europe/Bucharest", BG: "Europe/Sofia", GR: "Europe/Athens",
  MA: "Africa/Casablanca", TN: "Africa/Tunis", EG: "Africa/Cairo", ET: "Africa/Addis_Ababa", CO: "America/Bogota",
  PE: "America/Lima", GT: "America/Guatemala", HN: "America/Tegucigalpa", SV: "America/El_Salvador",
};
const validZone = (zone) => {
  try {
    return zone ? Boolean(new Intl.DateTimeFormat("en-US", { timeZone: zone })) && zone : null;
  } catch {
    return null;
  }
};

/** The zone the company reads the date in: its country's, else the reviewer's, else UTC. */
export function readerTimeZone(countryCode, reviewerZone) {
  return COUNTRY_ZONES[String(countryCode ?? "").toUpperCase()] ?? validZone(reviewerZone) ?? "UTC";
}

/** The day of the request, in words, on the reader's day: "December 14, 2026" or "2026年12月14日". */
export function askedOnWords(at, language = "en", timeZone = "UTC") {
  const when = new Date(at);
  if (Number.isNaN(when.getTime())) return "";
  return when.toLocaleDateString(language === "zh" ? "zh-CN" : "en-US", { year: "numeric", month: "long", day: "numeric", timeZone: validZone(timeZone) ?? "UTC" });
}

export default async function handler(request, response) {
  if (request.method !== "POST") {
    response.status(405).json(soft("method not allowed"));
    return;
  }
  // A body that is not JSON is the caller's mistake, not the server's.
  let body;
  try {
    body = jsonBody(request);
  } catch {
    body = null;
  }
  if (!body || typeof body !== "object") {
    response.status(400).json(soft("the request body must be a JSON object"));
    return;
  }
  const found = await companyFor(request.headers.authorization, body.orgId);
  if (!found.company) {
    response.status(found.status).json(soft(found.error));
    return;
  }
  const gaps = Array.isArray(body.gaps)
    ? body.gaps.slice(0, 10).map((gap) => ({
        label: String(gap?.label ?? "").slice(0, 160),
        result: String(gap?.result ?? "").slice(0, 80),
        detail: gap?.label === "Duplicate company signal" ? DUPLICATE_DETAIL : String(gap?.detail ?? "").slice(0, 600),
      }))
    : [];

  const entityType = String(body.entityType ?? "").slice(0, 80);
  const { draftLanguage, inDraftLanguage } = await import("../src/shared/approval-message.mjs");
  const reader = {
    countryCode: String(body.reader?.countryCode ?? "").slice(0, 2),
    locales: Array.isArray(body.reader?.locales) ? body.reader.locales.slice(0, 10).map((locale) => String(locale ?? "").slice(0, 10)) : [],
  };
  const language = draftLanguage(reader);
  const { items, notAsked } = requestItems(gaps, entityType, language);
  const leftOut = notAsked.length
    ? `Not asked: ${notAsked.join(", ")}. A company under review cannot change these from its profile.`
    : "";

  // A request the company has not answered: the draft is a reminder of it.
  const history = await found.caller.rpc("admin_review_history", { target_org: body.orgId });
  const asked = history.error ? null : openRequest(history.data).request;
  const historyNotice = history.error ? "The earlier request could not be read, so this draft lists the open checks only." : "";
  const zone = readerTimeZone(reader.countryCode, String(body.reader?.timeZone ?? "").slice(0, 64));
  const notice = [historyNotice, leftOut].filter(Boolean).join(" ") || null;

  const { needMoreInformationDraft, followUpDraft } = await loadTemplates();
  const name = String(found.company.name ?? "").trim();

  if (asked) {
    const { parseReviewNote } = await import("../src/shared/review-note.mjs");
    const { splitDraftGreeting } = await loadTemplates();
    // What was asked, then what is open since that the earlier note does not already ask about.
    const listFor = (lang) => [...new Set([
      ...earlierItems(asked.note, lang, { parseReviewNote, splitDraftGreeting }),
      ...items.filter((item) => !askedBefore(item, asked.note)),
    ])].slice(0, 8);
    // A note with nothing to list and nothing open since still gets its reminder.
    const message = inDraftLanguage((lang) => followUpDraft(name, askedOnWords(asked.at, lang, zone), listFor(lang), lang), language);
    response.status(200).json({ message, error: null, model: null, source: "follow_up", notice });
    return;
  }

  if (!items.length) {
    const why = notAsked.length
      ? `Nothing to ask the company for. The open checks (${notAsked.join(", ")}) are for staff to complete.`
      : "Nothing to ask the company for: no check is open.";
    // Not an error: the dialog shows it as a note, and it stays true with no draft.
    const unread = history.error ? "The earlier request could not be read." : "";
    response.status(200).json({ message: "", error: null, model: null, source: "none", notice: `${[unread, why].filter(Boolean).join(" ")} Write the message yourself if you need anything else.` });
    return;
  }

  // Queena's template as written: the company's name and the open items are all that is filled in.
  const message = inDraftLanguage((lang) => needMoreInformationDraft(name, items, lang), language);
  response.status(200).json({ message, error: null, model: null, source: "template", notice });
}
