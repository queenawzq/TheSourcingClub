/**
 * The message staff's approval pop-up starts with, per company type: Queena's
 * templates as written (review-email-templates.mjs), with the company's name.
 * Staff edit it per company; an empty box sends the usual approval. It reaches
 * the company as typed: the approval email's "A note from our team" box and
 * the body of the "Your profile is verified" notification. Its language is
 * draftLanguage(): one language per company, never two in one message.
 */

import { brandApprovedDraft, factoryApprovedDraft } from "./review-email-templates.mjs";

const CHINESE_REGIONS = new Set(["CN", "HK", "TW", "MO"]);

/** A vendor in a Chinese-speaking region, or with a member who chose 中文. */
export function readsChinese({ countryCode = null, locales = [] } = {}) {
  return CHINESE_REGIONS.has(String(countryCode ?? "").trim().toUpperCase())
    || locales.some((locale) => String(locale ?? "").toLowerCase().startsWith("zh"));
}

/**
 * The company's one language, "en" or "zh": every draft, note and review email
 * to it is in this language alone, never two. Chinese for a company in a
 * Chinese-speaking region, or when the members who chose a language all chose
 * 中文; otherwise English. Members who chose differently: the company's
 * language wins (Chinese in a Chinese-speaking region, else English). A member
 * with no saved choice (a null locale) does not count.
 */
export function draftLanguage({ countryCode = null, locales = [] } = {}) {
  if (CHINESE_REGIONS.has(String(countryCode ?? "").trim().toUpperCase())) return "zh";
  const chosen = (locales ?? []).map((locale) => String(locale ?? "").trim().toLowerCase()).filter(Boolean);
  return chosen.length && chosen.every((locale) => locale.startsWith("zh")) ? "zh" : "en";
}

/** The language a review email goes out in: the person's own choice, else the company's. */
export function recipientLanguage(ownLocale, company = {}) {
  const own = String(ownLocale ?? "").trim().toLowerCase();
  if (own) return own.startsWith("zh") ? "zh" : "en";
  return draftLanguage(company);
}

/** A draft in the company's one language. */
export function inDraftLanguage(build, language) {
  return build(language === "zh" ? "zh" : "en");
}

/**
 * @param entityType "Brand" | "Factory" | "Trading company" (the review page's words)
 * @param reader     { companyName, countryCode, locales }: the name for the greeting, and what decides the
 *                   language (draftLanguage)
 */
export function suggestedApprovalMessage(entityType, reader = {}) {
  const name = String(reader.companyName ?? "").trim();
  return inDraftLanguage((language) => (entityType === "Brand" ? brandApprovedDraft(name, language) : factoryApprovedDraft(name, language)), draftLanguage(reader));
}
