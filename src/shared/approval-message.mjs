/**
 * The message staff's approval pop-up starts with, per company type: Queena's
 * templates as written (review-email-templates.mjs), with the company's name.
 * Staff edit it per company; an empty box sends the usual approval. It reaches
 * the company as typed: the approval email's "A note from our team" box and
 * the body of the "Your profile is verified" notification. One language: Chinese
 * for a company likely to read it (a vendor in mainland China, Hong Kong, Taiwan or
 * Macau, or with a member who chose 中文), else English.
 */

import { brandApprovedDraft, factoryApprovedDraft } from "./review-email-templates.mjs";

const CHINESE_REGIONS = new Set(["CN", "HK", "TW", "MO"]);

/** A vendor in a Chinese-speaking region, or with a member who chose 中文. */
export function readsChinese({ countryCode = null, locales = [] } = {}) {
  return CHINESE_REGIONS.has(String(countryCode ?? "").trim().toUpperCase())
    || locales.some((locale) => String(locale ?? "").toLowerCase().startsWith("zh"));
}

/**
 * @param entityType "Brand" | "Factory" | "Trading company" (the review page's words)
 * @param reader     { companyName, countryCode, locales }: the name for the greeting, and what decides the
 *                   language: one only, Chinese for a company that reads it, else English
 */
export function suggestedApprovalMessage(entityType, reader = {}) {
  const name = String(reader.companyName ?? "").trim() || "your";
  const language = readsChinese(reader) ? "zh" : "en";
  return entityType === "Brand" ? brandApprovedDraft(name, language) : factoryApprovedDraft(name, language);
}
