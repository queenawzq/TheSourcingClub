/** The switch's refusals (admin_set_org_type) in the words staff read under Edit details. */
export function orgTypeRefusal(message) {
  const text = String(message ?? "");
  if (/requests, quotes or orders/.test(text)) return "This company has requests, quotes or orders, so its type can't be changed.";
  if (/after approval/.test(text)) return "An approved company's type can't be changed.";
  const already = /already a (brand|factory)/.exec(text);
  if (already) return `This company is already a ${already[1] === "brand" ? "Brand" : "Factory"}.`;
  return null;
}
