import { capSecret, issueChallenge, queryFlag, SIGNUP_SCOPE } from "./_cap.js";

/**
 * A sign-up check puzzle (Cap). The sign-up page asks for one as the form
 * opens (src/lib/cap-check.mjs) and solves it in the background.
 */
export default async function handler(request, response) {
  if (request.method !== "POST") {
    response.status(405).json({ error: "method not allowed" });
    return;
  }
  const secret = capSecret();
  if (!secret) {
    response.status(503).json({ error: "the sign-up check is not set up" });
    return;
  }
  if (queryFlag(request, "action") !== SIGNUP_SCOPE) {
    response.status(400).json({ error: "unknown action" });
    return;
  }
  try {
    const challenge = await issueChallenge({ secret, noWasm: queryFlag(request, "wasm") === "0" });
    response.setHeader("cache-control", "no-store");
    response.status(200).json(challenge);
  } catch (error) {
    console.error("cap-challenge:", error.message);
    response.status(500).json({ error: "could not create a check" });
  }
}
