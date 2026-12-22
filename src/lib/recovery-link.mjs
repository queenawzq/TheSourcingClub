/**
 * The password-reset link lands on our own page, not on the database's host.
 *
 * Supabase's own link opens `<project>.supabase.co/auth/v1/verify` in the
 * browser, which is the one request the reach fallback cannot carry (it is a
 * page load, not a fetch), and that host looks blocked in mainland China. So
 * the recovery email (supabase/templates/recovery.html) links to the page the
 * person asked from, allow-listed as before, with the token in the fragment:
 *
 *   https://…/app.html?reset=1#token_hash=…&type=recovery
 *
 * The page then verifies it with `verifyOtp`, a fetch, which goes direct or
 * through `/sb` like every other call. The fragment is never sent to a server,
 * so the token stays out of Vercel's logs and any Referer, and a mail
 * scanner that fetches the link cannot use it up: only the page's script does.
 *
 * Pure (it takes the window), so scripts/check-auth-storage.mjs can run it.
 */

/**
 * Read a recovery token from the address and take it out of the address in
 * the same step, so a refresh, a bookmark or a shared screenshot never
 * carries it. Returns the token hash ("" for a link cut short, which the
 * server then refuses in words), or null when the address has none.
 */
export function takeRecoveryToken(win) {
  return takeToken(win, "recovery")?.token ?? null;
}

/**
 * The sign-up email's button (supabase/templates/confirmation.html), the same
 * way: `#token_hash=…&type=signup&key=…&lang=zh`. Null when there is none.
 */
export function takeSignUpLink(win) {
  const link = takeToken(win, "signup", ["key", "lang"]);
  return link && { token: link.token, key: link.key || null, zh: link.lang === "zh" };
}

function takeToken(win, type, extras = []) {
  const hash = String(win.location?.hash ?? "").replace(/^#/, "");
  if (!hash) return null;
  const params = new URLSearchParams(hash);
  if (params.get("type") !== type || !params.has("token_hash")) return null;
  const link = { token: params.get("token_hash") ?? "" };
  for (const name of extras) link[name] = params.get(name);

  for (const name of ["token_hash", "type", ...extras]) params.delete(name);
  const url = new URL(win.location.href);
  const rest = params.toString();
  url.hash = rest ? `#${rest}` : "";
  try {
    win.history.replaceState(win.history.state, "", url.toString());
  } catch {
    // An address that cannot be rewritten still gets verified.
  }
  return link;
}

/**
 * Whether this browser is the one that filled in the sign-up form. Its random
 * key goes to Supabase with the sign-up and stays here. Supabase keeps the
 * FIRST sign-up's password and key for an unconfirmed address, so the keys
 * match only when the password on the account was typed in this browser.
 */
const SIGN_UP_KEY = "tscSignUpWaiting";

export function rememberSignUp(win, key) {
  const back = new URL(win.location.href);
  back.hash = "";
  try {
    win.localStorage.setItem(SIGN_UP_KEY, JSON.stringify({ key, back: back.toString() }));
  } catch { /* storage blocked: the link then asks for a new password */ }
}

/** Where that sign-up was filled in, if `key` is this browser's; else null. */
export function signUpStartedHere(win, key) {
  try {
    const kept = JSON.parse(win.localStorage.getItem(SIGN_UP_KEY) ?? "null");
    if (!key || kept?.key !== key) return null;
    const back = new URL(kept.back);
    return back.origin === win.location.origin ? back.toString() : null;
  } catch {
    return null;
  }
}

export function forgetSignUp(win) {
  try { win.localStorage.removeItem(SIGN_UP_KEY); } catch { /* nothing kept */ }
}
