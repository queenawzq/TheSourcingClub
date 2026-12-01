/**
 * The message staff's approval pop-up starts with, per company type: Queena's
 * templates as written (review-email-templates.mjs), with the company's name.
 * Staff edit it per company; an empty box sends the usual approval. It reaches
 * the company as typed: the approval email's "A note from our team" box and
 * the body of the "Your profile is verified" notification. Its language is
 * draftLanguage(): one language when the members and the company agree, else
 * English followed by Chinese.
 */

import { brandApprovedDraft, factoryApprovedDraft } from "./review-email-templates.mjs";

const CHINESE_REGIONS = new Set(["CN", "HK", "TW", "MO"]);

/** A vendor in a Chinese-speaking region, or with a member who chose 中文. */
export function readsChinese({ countryCode = null, locales = [] } = {}) {
  return CHINESE_REGIONS.has(String(countryCode ?? "").trim().toUpperCase())
    || locales.some((locale) => String(locale ?? "").toLowerCase().startsWith("zh"));
}

/**
 * The language of a draft: "en", "zh", or "both" (English followed by Chinese).
 * Each member reads the email in the language they chose (no choice is
 * English), and the company's own language is Chinese in a Chinese-speaking
 * region. All of them the same: that one. Otherwise both, so every member can
 * read the note inside an email in their own language.
 */
export function draftLanguage({ countryCode = null, locales = [] } = {}) {
  const company = CHINESE_REGIONS.has(String(countryCode ?? "").trim().toUpperCase()) ? "zh" : "en";
  const members = (locales ?? []).map((locale) => (String(locale ?? "").toLowerCase().startsWith("zh") ? "zh" : "en"));
  const all = new Set([company, ...members]);
  return all.size === 1 ? company : "both";
}

/** A draft in the chosen language: "both" is the English draft, then the Chinese one. */
export function inDraftLanguage(build, language) {
  return language === "both" ? `${build("en")}\n\n${build("zh")}` : build(language);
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
