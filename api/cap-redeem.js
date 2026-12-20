import { capSecret, redeem, supabaseCapStore } from "./_cap.js";

/**
 * Checks a solved sign-up puzzle (Cap) and, if it is right, gives the page a
 * one-time token for its sign-up. The token's hash is kept in
 * public.signup_checks, where Auth's "Before user created" hook spends it.
 */
export default async function handler(request, response) {
  if (request.method !== "POST") {
    response.status(405).json({ error: "method not allowed" });
    return;
  }
  const secret = capSecret();
  const store = supabaseCapStore();
  if (!secret || !store) {
    response.status(503).json({ success: false, error: "the sign-up check is not set up" });
    return;
  }
  let body;
  try {
    body = typeof request.body === "string" ? JSON.parse(request.body) : request.body ?? {};
  } catch {
    response.status(400).json({ success: false, error: "invalid body" });
    return;
  }
  try {
    const result = await redeem({ secret, body, store });
    response.setHeader("cache-control", "no-store");
    if (!result.success) {
      // Why, only in our logs: the answer would tell a bot which detector
      // fired. The browser is logged so a real one refused shows up there.
      console.warn("cap-redeem refused:", result.reason, "|", String(request.headers?.["user-agent"] ?? "").slice(0, 300));
      response.status(403).json({ success: false });
      return;
    }
    response.status(200).json(result);
    // Spent and expired rows go now and then; the hook ignores them anyway.
    if (Math.random() < 0.1) await store.sweep().catch(() => {});
  } catch (error) {
    console.error("cap-redeem:", error.message);
    response.status(500).json({ success: false, error: "could not check the answer" });
  }
}
