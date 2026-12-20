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
 * The company's one language, "en" or "zh", from its country only: Chinese in
 * CN/HK/TW/MO, else English. Every review draft, and the review email and
 * notice that carry it, is in this language alone, never two.
 */
export function draftLanguage({ countryCode = null } = {}) {
  return CHINESE_REGIONS.has(String(countryCode ?? "").trim().toUpperCase()) ? "zh" : "en";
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
