/**
 * The message staff's approval pop-up starts with, per company type: Queena's
 * templates as written (review-email-templates.mjs), with the company's name.
 * Staff edit it per company; an empty box sends the usual approval. It reaches
 * the company as typed: the approval email's "A note from our team" box and
 * the body of the "Your profile is verified" notification. A vendor likely to read
 * Chinese gets the earlier hand-written Chinese after the English.
 */

import { brandApprovedDraft, factoryApprovedDraft } from "./review-email-templates.mjs";

// The earlier wording, unchanged: it does not translate Queena's English.
const FACTORY_ZH = "欢迎加入，恭喜你通过审核！目前平台上的品牌还在陆续增加，刚开始收到的询价可能不多。建议把资料补充完整，比如清晰的产品照片、认证和产能信息，这样新加入的品牌就更容易找到你。";
const TRADING_ZH = "欢迎加入，恭喜你通过审核！目前平台上的品牌还在陆续增加，刚开始收到的询价可能不多。建议把资料补充完整，比如产品范围和合作工厂的信息，这样新加入的品牌就更容易找到你。";

const CHINESE_REGIONS = new Set(["CN", "HK", "TW", "MO"]);

/** A vendor in a Chinese-speaking region, or with a member who chose 中文. */
export function readsChinese({ countryCode = null, locales = [] } = {}) {
  return CHINESE_REGIONS.has(String(countryCode ?? "").trim().toUpperCase())
    || locales.some((locale) => String(locale ?? "").toLowerCase().startsWith("zh"));
}

/**
 * @param entityType "Brand" | "Factory" | "Trading company" (the review page's words)
 * @param reader     { companyName, countryCode, locales }: the name for the greeting, and what decides
 *                   whether a vendor also gets the earlier Chinese wording after the English
 */
export function suggestedApprovalMessage(entityType, reader = {}) {
  const name = String(reader.companyName ?? "").trim() || "your";
  if (entityType === "Brand") return brandApprovedDraft(name);
  const english = factoryApprovedDraft(name);
  if (!readsChinese(reader)) return english;
  return `${english}\n\n${entityType === "Trading company" ? TRADING_ZH : FACTORY_ZH}`;
}
